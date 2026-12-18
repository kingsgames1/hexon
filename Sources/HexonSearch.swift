// Hexon Search — Hexon's own search page. Results come from the Brave Search API,
// fetched by Hexon itself and shown on a black, script-free page at hexon://search.
import Cocoa
import WebKit
import Security

// MARK: - API key in the macOS Keychain

enum Keychain {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.hexon.browser.brave-search",
        kSecAttrAccount as String: "api-key",
    ]

    static func readKey() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    @discardableResult
    static func saveKey(_ key: String) -> Bool {
        deleteKey()
        var q = base
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func deleteKey() { SecItemDelete(base as CFDictionary) }
}

// MARK: - Brave Search API

struct BraveResponse: Decodable {
    struct Query: Decodable { let original: String?; let altered: String?; let more_results_available: Bool? }
    struct Meta: Decodable { let hostname: String?; let favicon: String?; let path: String? }
    struct Result: Decodable { let title: String; let url: String; let description: String?; let age: String?; let meta_url: Meta? }
    struct Web: Decodable { let results: [Result] }
    let query: Query?
    let web: Web?
}

enum HexonSearch {
    static let perPage = 20
    static let maxPage = 10
    /// No cookies, no disk cache: every search request starts clean.
    static let session = URLSession(configuration: .ephemeral)

    static func fetch(query: String, page: Int, key: String,
                      done: @escaping @Sendable (Result<BraveResponse, SearchError>) -> Void) {
        var c = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        c.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: String(perPage)),
            URLQueryItem(name: "offset", value: String(page - 1)),
            URLQueryItem(name: "safesearch", value: "moderate"),
            URLQueryItem(name: "result_filter", value: "web"),
        ]
        var r = URLRequest(url: c.url!, timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        session.dataTask(with: r) { data, response, error in
            if let error { done(.failure(.network(error.localizedDescription))); return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                guard let data, let decoded = try? JSONDecoder().decode(BraveResponse.self, from: data) else {
                    done(.failure(.other("Brave sent back something Hexon couldn't read."))); return
                }
                done(.success(decoded))
            case 401, 403, 422: done(.failure(.badKey))
            case 429: done(.failure(.rateLimited))
            default: done(.failure(.other("Brave Search answered with error \(status).")))
            }
        }.resume()
    }

    enum SearchError: Error { case badKey, rateLimited, network(String), other(String) }
}

// MARK: - hexon:// pages

final class HexonSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = HexonSchemeHandler()
    private var live = Set<ObjectIdentifier>()   // tasks WebKit hasn't cancelled

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        live.insert(id)
        guard let url = task.request.url, url.host == "search" else {
            respond(task, SearchPages.message(title: "Page not found", body: "Hexon doesn't have a page at this address."))
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = (items.first { $0.name == "q" }?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let page = min(max(Int(items.first { $0.name == "page" }?.value ?? "") ?? 1, 1), HexonSearch.maxPage)

        if query.isEmpty { respond(task, SearchPages.home()); return }
        guard let key = Keychain.readKey() else { respond(task, SearchPages.setup(query: query)); return }

        HexonSearch.fetch(query: query, page: page, key: key) { result in
            DispatchQueue.main.async {
                guard self.live.contains(id) else { return }
                switch result {
                case .success(let r): self.respond(task, SearchPages.results(query: query, page: page, response: r))
                case .failure(let e): self.respond(task, SearchPages.error(e, query: query))
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        live.remove(ObjectIdentifier(task))
    }

    private func respond(_ task: WKURLSchemeTask, _ html: String) {
        let id = ObjectIdentifier(task)
        guard live.contains(id), let url = task.request.url else { return }
        live.remove(id)
        let data = Data(html.utf8)
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count,
                                    textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }
}

// MARK: - Page HTML

enum SearchPages {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Brave marks matched words with <strong>; keep only that, escape everything else.
    static func snippet(_ s: String) -> String {
        var t = s
        for (entity, char) in [("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: entity, with: char)
        }
        return esc(t).replacingOccurrences(of: "&lt;strong&gt;", with: "<strong>")
            .replacingOccurrences(of: "&lt;/strong&gt;", with: "</strong>")
    }

    static func searchLink(_ q: String, page: Int = 1) -> String {
        var c = URLComponents(string: "hexon://search")!
        c.queryItems = [URLQueryItem(name: "q", value: q)] + (page > 1 ? [URLQueryItem(name: "page", value: String(page))] : [])
        return esc(c.string ?? "hexon://search")
    }

    static let logo = ##"<svg viewBox="0 0 100 100"><polygon points="50,4 90,27 90,73 50,96 10,73 10,27" fill="none" stroke="#fff" stroke-width="6" stroke-linejoin="round"/><polygon points="50,32 66,41 66,59 50,68 34,59 34,41" fill="#fff"/></svg>"##

    static func shell(title: String, query: String = "", centered: Bool = false, body: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https://imgs.search.brave.com; style-src 'unsafe-inline'; form-action hexon:">
        <title>\(esc(title))</title><style>
        html,body{margin:0;background:#000;color:#e6e6e6;font-family:-apple-system,BlinkMacSystemFont,sans-serif}
        a{color:inherit;text-decoration:none}
        header{display:flex;align-items:center;gap:22px;padding:22px 40px;border-bottom:1px solid #141414;position:sticky;top:0;background:rgba(0,0,0,.92);backdrop-filter:blur(12px)}
        .brand{display:flex;align-items:center;gap:10px;font-weight:300;letter-spacing:.22em;font-size:15px;white-space:nowrap}
        .brand svg{width:24px;height:24px}
        form{flex:1;max-width:640px}
        input{width:100%;box-sizing:border-box;padding:11px 20px;font-size:15px;border-radius:999px;border:1px solid #222;background:#0a0a0a;color:#fff;outline:none}
        input:focus{border-color:#444}
        main{max-width:680px;padding:12px 40px 60px 86px}
        .note{color:#777;font-size:13px;margin:14px 0 4px}
        .note a{color:#bbb;text-decoration:underline}
        .r{padding:16px 0}
        .site{display:flex;align-items:center;gap:8px;font-size:12.5px;color:#8a8a8a;margin-bottom:5px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
        .site img{width:16px;height:16px;border-radius:4px;background:#1a1a1a}
        .site .path{color:#555}
        .t{display:block;font-size:18px;color:#f2f2f2;line-height:1.3}
        .t:hover{text-decoration:underline}
        .t:visited{color:#9a9a9a}
        .r p{margin:6px 0 0;color:#9a9a9a;font-size:14px;line-height:1.5}
        .r p strong{color:#e6e6e6;font-weight:600}
        .age{color:#666}
        .pager{display:flex;gap:12px;margin-top:28px}
        .pager a{border:1px solid #222;border-radius:999px;padding:9px 20px;font-size:14px;color:#ccc}
        .pager a:hover{background:#111}
        footer{color:#333;font-size:11px;letter-spacing:.2em;padding:0 40px 30px 86px}
        .center{min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;padding:0 30px;box-sizing:border-box}
        .center .big{display:flex;align-items:center;gap:18px;margin-bottom:30px}
        .center .big svg{width:48px;height:48px}
        .center .big span{font-weight:200;font-size:44px;letter-spacing:.2em}
        .center form{width:min(560px,80vw);flex:none}
        .card{max-width:520px;text-align:left;color:#aaa;line-height:1.6;font-size:15px}
        .card h1{color:#eee;font-weight:300;font-size:28px;text-align:center;margin:0 0 18px}
        .card ol{padding-left:20px}.card li{margin:8px 0}
        .card a{color:#fff;text-decoration:underline}
        .btn{display:inline-block;margin-top:18px;background:#fff;color:#000!important;text-decoration:none!important;border-radius:999px;padding:10px 24px;font-weight:600}
        </style></head><body>
        \(centered ? "" : """
        <header><a class="brand" href="hexon://search">\(logo)HEXON</a>
        <form action="hexon://search" method="get"><input name="q" value="\(esc(query))" placeholder="Search with Hexon" autocomplete="off" spellcheck="false"></form></header>
        """)
        \(body)
        </body></html>
        """
    }

    static func home() -> String {
        shell(title: "Hexon Search", centered: true, body: """
        <div class="center"><div class="big">\(logo)<span>HEXON</span></div>
        <form action="hexon://search" method="get"><input name="q" placeholder="Search with Hexon" autofocus autocomplete="off" spellcheck="false"></form></div>
        """)
    }

    static func results(query: String, page: Int, response r: BraveResponse) -> String {
        let results = r.web?.results ?? []
        var body = "<main>"
        if let altered = r.query?.altered, !altered.isEmpty, altered != query {
            body += #"<p class="note">Showing results for <a href="\#(searchLink(altered))">\#(esc(altered))</a></p>"#
        }
        if results.isEmpty {
            body += #"<p class="note">No results for “\#(esc(query))”.</p>"#
        }
        for item in results {
            guard let u = URL(string: item.url), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { continue }
            let host = item.meta_url?.hostname ?? u.host ?? ""
            let path = item.meta_url?.path ?? ""
            let favicon = item.meta_url?.favicon.flatMap { $0.hasPrefix("https://imgs.search.brave.com/") ? $0 : nil }
            body += """
            <div class="r"><div class="site">\(favicon.map { #"<img src="\#(esc($0))" alt="">"# } ?? "")\(esc(host)) <span class="path">\(esc(path))</span></div>
            <a class="t" href="\(esc(item.url))">\(snippet(item.title))</a>
            <p>\(item.age.map { #"<span class="age">\#(esc($0)) — </span>"# } ?? "")\(snippet(item.description ?? ""))</p></div>
            """
        }
        var pager = ""
        if page > 1 { pager += #"<a href="\#(searchLink(query, page: page - 1))">← Previous</a>"# }
        if (r.query?.more_results_available ?? (results.count >= HexonSearch.perPage)) && page < HexonSearch.maxPage {
            pager += #"<a href="\#(searchLink(query, page: page + 1))">Next →</a>"#
        }
        if !pager.isEmpty { body += #"<div class="pager">\#(pager)</div>"# }
        body += "</main><footer>HEXON SEARCH · RESULTS BY BRAVE SEARCH · NO TRACKING</footer>"
        return shell(title: "\(query) — Hexon Search", query: query, body: body)
    }

    static func setup(query: String) -> String {
        shell(title: "Set up Hexon Search", query: query, body: """
        <div class="center"><div class="card"><h1>Set up Hexon Search</h1>
        <p>Hexon Search gets its results from the Brave Search API. It needs a free API key, one time only.</p>
        <ol>
        <li>Go to <a href="https://brave.com/search/api/">brave.com/search/api</a>, sign up, and pick the <b>Free</b> plan.</li>
        <li>In Brave's dashboard, open <b>API Keys</b> and copy your key.</li>
        <li>Click the button below and paste it in.</li>
        </ol>
        <p>Your key is kept in your Mac's Keychain and is only ever sent to Brave.</p>
        <p style="text-align:center"><a class="btn" href="hexon://settings/api-key">Add API Key</a></p>
        </div></div>
        """)
    }

    static func message(title: String, body: String, query: String = "", button: (String, String)? = nil) -> String {
        shell(title: title, query: query, body: """
        <div class="center"><div class="card"><h1>\(esc(title))</h1><p style="text-align:center">\(body)</p>
        \(button.map { #"<p style="text-align:center"><a class="btn" href="\#($0.1)">\#(esc($0.0))</a></p>"# } ?? "")
        </div></div>
        """)
    }

    static func error(_ e: HexonSearch.SearchError, query: String) -> String {
        switch e {
        case .badKey:
            return message(title: "API key not accepted",
                           body: "Brave didn't accept the saved key. Check that you copied the whole key from Brave's dashboard.",
                           query: query, button: ("Change API Key", "hexon://settings/api-key"))
        case .rateLimited:
            return message(title: "Slow down a little",
                           body: "You've hit the Brave Search API limit for your plan. Wait a moment, or check your usage in Brave's dashboard.",
                           query: query, button: ("Try Again", searchLink(query)))
        case .network(let m):
            return message(title: "Can't reach Hexon Search", body: esc(m), query: query,
                           button: ("Try Again", searchLink(query)))
        case .other(let m):
            return message(title: "Something went wrong", body: esc(m), query: query,
                           button: ("Try Again", searchLink(query)))
        }
    }
}
