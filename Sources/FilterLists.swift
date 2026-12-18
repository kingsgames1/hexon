// Full ad-block filter lists (EasyList, EasyPrivacy, Peter Lowe's list), turned into
// WebKit content-blocking rules. Lists refresh automatically every few days.
import Cocoa
import WebKit
import CryptoKit

@MainActor
enum FilterLists {
    enum Kind: Sendable { case adblock, hosts }
    struct Source: Sendable { let id: String; let name: String; let url: URL; let kind: Kind }

    static let sources: [Source] = [
        Source(id: "easylist", name: "EasyList (ads)",
               url: URL(string: "https://easylist.to/easylist/easylist.txt")!, kind: .adblock),
        Source(id: "easyprivacy", name: "EasyPrivacy (trackers)",
               url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!, kind: .adblock),
        Source(id: "peterlowe", name: "Peter Lowe's ad servers",
               url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext")!,
               kind: .hosts),
    ]

    static let networkID = "HexonFiltersNetwork"
    static let cosmeticID = "HexonFiltersCosmetic"
    static let staleAfter: TimeInterval = 4 * 24 * 3600
    private static let d = UserDefaults.standard
    private static let session = URLSession(configuration: .ephemeral)

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Hexon/Filters", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func file(_ s: Source) -> URL { folder.appendingPathComponent(s.id + ".txt") }

    static func modified(_ s: Source) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(s).path))?[.modificationDate] as? Date
    }

    // MARK: Status (shown in the Shield menu)

    static var ruleCount: Int { d.integer(forKey: "filterRuleCount") }
    static var lastUpdated: Date? { sources.compactMap(modified).max() }
    static var statusText: String {
        guard ruleCount > 0, let when = lastUpdated else { return "Ad-block lists: downloading…" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "\(ruleCount.formatted()) ad & tracker rules · updated \(f.localizedString(for: when, relativeTo: Date()))"
    }

    // MARK: Downloading

    private static var updating = false

    /// Downloads any list older than a few days (or all of them with force), then rebuilds the rules.
    static func updateIfStale(force: Bool = false, done: (@MainActor (Bool) -> Void)? = nil) {
        guard !updating else { done?(false); return }
        let stale = sources.filter { s in
            force || (modified(s).map { Date().timeIntervalSince($0) > staleAfter } ?? true)
        }
        guard !stale.isEmpty else { done?(true); return }
        updating = true
        Task { @MainActor in
            var changed = false, ok = true
            for s in stale {
                switch await download(s) {
                case .changed: changed = true
                case .same: break
                case .failed: ok = false
                }
            }
            updating = false
            if changed { rebuild() }
            done?(ok)
        }
    }

    private enum DownloadResult { case changed, same, failed }

    private static func download(_ s: Source) async -> DownloadResult {
        guard let (data, response) = try? await session.data(from: s.url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count > 1000,
              let text = String(data: data, encoding: .utf8) else { return .failed }
        if s.kind == .adblock && !text.hasPrefix("[Adblock") && !text.contains("! Title") { return .failed }
        let dest = file(s)
        if let old = try? Data(contentsOf: dest), old == data {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            return .same
        }
        do { try data.write(to: dest, options: .atomic); return .changed } catch { return .failed }
    }

    // MARK: Building rules

    private static var rebuilding = false
    private static var rebuildAgain = false

    /// Turns the downloaded lists into content-blocking rules and applies them to every tab.
    static func rebuild() {
        if rebuilding { rebuildAgain = true; return }
        rebuilding = true
        Task { @MainActor in
            await performRebuild()
            rebuilding = false
            if rebuildAgain { rebuildAgain = false; rebuild() }
        }
    }

    private static func performRebuild() async {
        guard Privacy.blockTrackers else { Privacy.setFilterLists([]); return }
        let texts: [(Kind, String)] = sources.compactMap { s in
            (try? String(contentsOf: file(s), encoding: .utf8)).map { (s.kind, $0) }
        }
        guard !texts.isEmpty else { return }
        let off = Privacy.shieldOffSites
        let version = versionString(texts, off)
        let store = WKContentRuleListStore.default()!

        // Already compiled for exactly these lists and settings? Reuse it (fast launch).
        if d.string(forKey: "filtersVersion") == version,
           let net = await lookUp(store, networkID),
           let cos = await lookUp(store, cosmeticID) {
            Privacy.setFilterLists([net, cos])
            return
        }

        let parsed = await Task.detached(priority: .utility) { FilterParser.parse(texts) }.value
        let selectors = Array(parsed.generic.union(parsed.byDomain.values.joined()))
        let valid = await SelectorValidator().validate(selectors)
        let built = await Task.detached(priority: .utility) { FilterParser.build(parsed, validSelectors: valid, shieldOff: off) }.value

        var lists: [WKContentRuleList] = []
        var count = 0
        do {
            if let net = try await store.compileContentRuleList(forIdentifier: networkID, encodedContentRuleList: built.network) {
                lists.append(net); count += built.networkCount
            }
        } catch { NSLog("Hexon: network filter list failed to compile: \(error)") }
        do {
            if let cos = try await store.compileContentRuleList(forIdentifier: cosmeticID, encodedContentRuleList: built.cosmetic) {
                lists.append(cos); count += built.cosmeticCount
            }
        } catch { NSLog("Hexon: cosmetic filter list failed to compile: \(error)") }

        Privacy.setFilterLists(lists)
        d.set(count, forKey: "filterRuleCount")
        if lists.count == 2 { d.set(version, forKey: "filtersVersion") }
    }

    private static func lookUp(_ store: WKContentRuleListStore, _ id: String) async -> WKContentRuleList? {
        await withCheckedContinuation { c in
            store.lookUpContentRuleList(forIdentifier: id) { list, _ in c.resume(returning: list) }
        }
    }

    private static func versionString(_ texts: [(Kind, String)], _ off: [String]) -> String {
        var h = SHA256()
        for (_, t) in texts { h.update(data: Data(t.utf8)) }
        h.update(data: Data(off.joined(separator: ",").utf8))
        h.update(data: Data("rules-v1".utf8))
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Parsing filter syntax

struct ParsedFilters: Sendable {
    var block: Set<String> = []          // block from any site
    var block3p: Set<String> = []        // block only when loaded by a different site
    var generic: Set<String> = []        // hide on every site
    var byDomain: [String: Set<String>] = [:]   // hide on specific sites
}

struct BuiltRules: Sendable {
    let network: String, networkCount: Int
    let cosmetic: String, cosmeticCount: Int
}

enum FilterParser {
    static let allowedOptions: Set<String> = [
        "third-party", "3p", "script", "image", "subdocument", "xmlhttprequest", "stylesheet",
        "media", "object", "ping", "font", "other", "websocket",
    ]
    static let unsupported = ["-abp-", ":has-text", ":contains", ":xpath", ":matches-", ":upward", ":remove",
                              ":style", ":watch-attr", ":min-text-length", ":others", ":nth-ancestor", "+js", "{", "}"]

    static func isDomain<S: StringProtocol>(_ s: S) -> Bool {
        guard s.contains("."), !s.hasPrefix("."), !s.hasSuffix("."), !s.hasPrefix("-") else { return false }
        return s.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "." || $0 == "-" }
    }

    static func parse(_ texts: [(FilterLists.Kind, String)]) -> ParsedFilters {
        var p = ParsedFilters()
        for (kind, text) in texts {
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if kind == .hosts {
                    if line.hasPrefix("#") { continue }
                    let host = (line.split(separator: " ").last.map(String.init) ?? line).lowercased()
                    if isDomain(host) { p.block.insert(host) }
                    continue
                }
                if line.hasPrefix("!") || line.hasPrefix("[") || line.hasPrefix("@@") { continue }

                if line.hasPrefix("||") {   // ||ads.example.com^  or  ||ads.example.com^$third-party
                    let body = line.dropFirst(2)
                    guard let caret = body.firstIndex(of: "^") else { continue }
                    let domain = body[..<caret].lowercased()
                    guard isDomain(domain) else { continue }
                    let rest = body[body.index(after: caret)...]
                    if rest.isEmpty {
                        p.block.insert(domain)
                    } else if rest.hasPrefix("$") {
                        let opts = rest.dropFirst().split(separator: ",").map { $0.lowercased() }
                        guard opts.allSatisfy({ allowedOptions.contains($0) }) else { continue }
                        if opts.contains("third-party") || opts.contains("3p") { p.block3p.insert(domain) }
                        else { p.block.insert(domain) }
                    }
                    continue
                }

                if let r = line.range(of: "##") {   // ##.ad-banner   or   example.com##.sponsored
                    let domains = line[..<r.lowerBound]
                    let selector = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                    guard !selector.isEmpty, !unsupported.contains(where: { selector.contains($0) }) else { continue }
                    if domains.isEmpty { p.generic.insert(selector); continue }
                    let list = domains.split(separator: ",")
                    if list.contains(where: { $0.hasPrefix("~") }) { continue }
                    for dom in list {
                        let dd = dom.lowercased()
                        if isDomain(dd) { p.byDomain[dd, default: []].insert(selector) }
                    }
                }
            }
        }
        p.block3p.subtract(p.block)
        return p
    }

    static func domainRegex(_ d: String) -> String {
        "^https?://([^/]+\\.)?" + d.replacingOccurrences(of: ".", with: "\\.") + "[:/]"
    }

    static func json(_ rules: [[String: Any]]) -> String {
        (try? JSONSerialization.data(withJSONObject: rules)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func allowRule(_ off: [String]) -> [String: Any]? {
        off.isEmpty ? nil : ["trigger": ["url-filter": ".*", "if-domain": off.map { "*" + $0 }],
                             "action": ["type": "ignore-previous-rules"]]
    }

    static func build(_ p: ParsedFilters, validSelectors: Set<String>, shieldOff off: [String]) -> BuiltRules {
        // Network: stop ad and tracker servers from loading at all.
        var net: [[String: Any]] = []
        for d in p.block.sorted() {
            net.append(["trigger": ["url-filter": domainRegex(d)], "action": ["type": "block"]])
        }
        for d in p.block3p.sorted() {
            net.append(["trigger": ["url-filter": domainRegex(d), "load-type": ["third-party"]], "action": ["type": "block"]])
        }
        let netCount = net.count
        if let a = allowRule(off) { net.append(a) }

        // Cosmetic: hide the boxes and banners ads live in.
        var cos: [[String: Any]] = []
        let generic = p.generic.filter(validSelectors.contains).sorted()
        stride(from: 0, to: generic.count, by: 60).forEach { i in
            let chunk = generic[i..<min(i + 60, generic.count)]
            cos.append(["trigger": ["url-filter": ".*"],
                        "action": ["type": "css-display-none", "selector": chunk.joined(separator: ", ")]])
        }
        for (domain, sels) in p.byDomain.sorted(by: { $0.key < $1.key }) {
            let ok = sels.filter(validSelectors.contains).sorted()
            guard !ok.isEmpty else { continue }
            cos.append(["trigger": ["url-filter": ".*", "if-domain": ["*" + domain]],
                        "action": ["type": "css-display-none", "selector": ok.joined(separator: ", ")]])
        }
        let cosCount = generic.count + p.byDomain.values.reduce(0) { $0 + $1.filter(validSelectors.contains).count }
        if let a = allowRule(off) { cos.append(a) }
        if cos.isEmpty { cos.append(["trigger": ["url-filter": "^hexon-never-matches:"], "action": ["type": "css-display-none", "selector": "#hexon-none"]]) }

        return BuiltRules(network: json(net), networkCount: netCount, cosmetic: json(cos), cosmeticCount: cosCount)
    }
}

// MARK: - Selector check
// One bad CSS selector makes WebKit reject a whole rule list, so every selector is tried in a real page first.

@MainActor
final class SelectorValidator: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, Never>?

    func validate(_ selectors: [String]) async -> Set<String> {
        guard !selectors.isEmpty else { return [] }
        let wv = WKWebView(frame: .zero)
        webView = wv
        wv.navigationDelegate = self
        await withCheckedContinuation { c in
            loaded = c
            wv.loadHTMLString("<!doctype html><html><head></head><body></body></html>", baseURL: nil)
        }
        let result = try? await wv.callAsyncJavaScript(
            "return sels.filter(s => { try { document.querySelector(s); return true; } catch (e) { return false; } });",
            arguments: ["sels": selectors], in: nil, contentWorld: .defaultClient)
        webView = nil
        return Set((result as? [String]) ?? [])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }
}
