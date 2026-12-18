// Hexon Shield — privacy and safety settings, tracker blocking, link cleaning.
import Cocoa
import WebKit

struct SearchEngine {
    let name: String
    let action: String   // form action
    let param: String    // query parameter name

    func url(for query: String) -> URL? {
        var c = URLComponents(string: action)
        c?.queryItems = [URLQueryItem(name: param, value: query)]
        return c?.url
    }
}

@MainActor
enum Privacy {
    static let changed = Notification.Name("HexonProtectionChanged")
    static func notifyChanged() { NotificationCenter.default.post(name: changed, object: nil) }

    static let engines: [SearchEngine] = [
        SearchEngine(name: "Hexon Search", action: "hexon://search", param: "q"),
        SearchEngine(name: "DuckDuckGo", action: "https://duckduckgo.com/", param: "q"),
        SearchEngine(name: "Brave Search", action: "https://search.brave.com/search", param: "q"),
        SearchEngine(name: "Startpage", action: "https://www.startpage.com/sp/search", param: "query"),
        SearchEngine(name: "Google", action: "https://www.google.com/search", param: "q"),
    ]

    // MARK: Settings (saved between launches)

    private static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: ["blockTrackers": true, "httpsOnly": true, "clearOnQuit": false,
                              "searchEngine": "Brave Search", "shieldOffSites": [String]()])
        // Default to the Brave Search website (no account or API key needed).
        // Hexon Search stays available in Privacy → Search Engine for anyone with a key.
        if !d.bool(forKey: "braveWebDefault") {
            d.set("Brave Search", forKey: "searchEngine")
            d.set(true, forKey: "braveWebDefault")
        }
    }
    static var blockTrackers: Bool {
        get { d.bool(forKey: "blockTrackers") }
        set { d.set(newValue, forKey: "blockTrackers"); recompile() }
    }
    static var httpsOnly: Bool {
        get { d.bool(forKey: "httpsOnly") }
        set { d.set(newValue, forKey: "httpsOnly"); NotificationCenter.default.post(name: changed, object: nil) }
    }
    static var clearOnQuit: Bool {
        get { d.bool(forKey: "clearOnQuit") }
        set { d.set(newValue, forKey: "clearOnQuit") }
    }
    static var engine: SearchEngine {
        get { engines.first { $0.name == d.string(forKey: "searchEngine") } ?? engines[0] }
        set { d.set(newValue.name, forKey: "searchEngine"); NotificationCenter.default.post(name: changed, object: nil) }
    }
    /// Sites where the user switched the shield off.
    static var shieldOffSites: [String] {
        get { d.stringArray(forKey: "shieldOffSites") ?? [] }
        set { d.set(Array(Set(newValue)).sorted(), forKey: "shieldOffSites"); recompile() }
    }

    /// Hosts the user chose to visit over plain HTTP this session.
    static var httpAllowedHosts: Set<String> = []

    static func site(_ url: URL?) -> String? {
        guard let h = url?.host?.lowercased(), !h.isEmpty else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
    static func isShieldOn(for url: URL?) -> Bool {
        guard blockTrackers else { return false }
        guard let s = site(url) else { return true }
        return !shieldOffSites.contains { s == $0 || s.hasSuffix("." + $0) }
    }
    static func setShield(_ on: Bool, for url: URL?) {
        guard let s = site(url) else { return }
        var list = shieldOffSites.filter { $0 != s }
        if !on { list.append(s) }
        shieldOffSites = list
    }

    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h.hasSuffix(".test")
            || h.hasPrefix("127.") || h.hasPrefix("10.") || h.hasPrefix("192.168.") || h == "[::1]"
            || h.range(of: "^172\\.(1[6-9]|2[0-9]|3[01])\\.", options: .regularExpression) != nil
    }

    // MARK: Content blocking

    /// One controller shared by every tab, so a settings change reaches all of them at once.
    static let contentController: WKUserContentController = {
        let c = WKUserContentController()
        refreshScripts(c)
        return c
    }()
    private static var ruleList: WKContentRuleList?
    /// The big downloaded lists (EasyList etc.), once they're compiled.
    private static var filterLists: [WKContentRuleList] = []

    static func setFilterLists(_ lists: [WKContentRuleList]) {
        filterLists = lists
        refreshController()
    }

    private static func refreshController() {
        contentController.removeAllContentRuleLists()
        if let ruleList { contentController.add(ruleList) }
        if blockTrackers { filterLists.forEach(contentController.add) }
    }

    /// Page scripts: Global Privacy Control everywhere, plus the YouTube ad remover when the shield is on.
    static func refreshScripts(_ c: WKUserContentController? = nil) {
        let c = c ?? contentController
        c.removeAllUserScripts()
        c.addUserScript(WKUserScript(source: """
            try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', { get: () => true, configurable: true }); } catch (e) {}
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if blockTrackers {
            let off = (try? JSONSerialization.data(withJSONObject: shieldOffSites))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            c.addUserScript(WKUserScript(source: youTubeAdRemover.replacingOccurrences(of: "%OFF%", with: off),
                                         injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
    }

    /// YouTube serves its ads from its own servers, so block lists can't stop them.
    /// This removes the ad instructions from the data YouTube sends, hides ad slots,
    /// and instantly skips any video ad that still gets through.
    static let youTubeAdRemover = ##"""
    (() => {
      const host = location.hostname;
      if (!/(^|\.)(youtube\.com|youtube-nocookie\.com)$/.test(host)) return;
      const OFF = %OFF%;
      if (OFF.some(d => host === d || host.endsWith('.' + d))) return;

      const KEYS = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams', 'adBreakParams'];
      const strip = o => {
        if (!o || typeof o !== 'object') return o;
        for (const k of KEYS) if (k in o) { try { delete o[k]; } catch (e) {} }
        if (o.playerResponse) strip(o.playerResponse);
        if (Array.isArray(o)) o.forEach(x => x && x.playerResponse && strip(x.playerResponse));
        return o;
      };
      const parse = JSON.parse;
      JSON.parse = function () { return strip(parse.apply(this, arguments)); };
      const rjson = Response.prototype.json;
      Response.prototype.json = function () { return rjson.apply(this, arguments).then(strip); };
      let ipr;
      try {
        Object.defineProperty(window, 'ytInitialPlayerResponse', {
          configurable: true, get: () => ipr, set: v => { ipr = strip(v); }
        });
      } catch (e) {}

      const css = `#masthead-ad, #player-ads, ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer,
        ytd-promoted-sparkles-web-renderer, ytd-promoted-video-renderer, ytd-display-ad-renderer,
        ytd-banner-promo-renderer, ytd-statement-banner-renderer, ytd-companion-slot-renderer,
        ytd-action-companion-ad-renderer, ytd-player-legacy-desktop-watch-ads-renderer, ytd-merch-shelf-renderer,
        ytd-rich-item-renderer:has(ytd-ad-slot-renderer), ytd-rich-section-renderer:has(ytd-statement-banner-renderer),
        ytd-engagement-panel-section-list-renderer[target-id="engagement-panel-ads"],
        .ytp-ad-module, .ytp-ad-overlay-container, .ytp-ad-image-overlay, .ytp-ad-text-overlay,
        ytm-promoted-sparkles-web-renderer, ad-slot-renderer { display: none !important; }`;
      const addStyle = () => {
        const s = document.createElement('style');
        s.textContent = css;
        (document.head || document.documentElement).appendChild(s);
      };
      if (document.documentElement) addStyle(); else document.addEventListener('DOMContentLoaded', addStyle);

      // Anything that still slips through: skip it instantly, and put the sound back after.
      let mutedByHexon = false;
      setInterval(() => {
        const skip = document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, .ytp-ad-skip-button-slot button');
        if (skip) skip.click();
        const player = document.querySelector('.html5-video-player');
        const video = player && player.querySelector('video');
        if (!video) return;
        if (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting')) {
          if (!video.muted) { video.muted = true; mutedByHexon = true; }
          if (isFinite(video.duration) && video.duration > 0) video.currentTime = video.duration;
        } else if (mutedByHexon) {
          video.muted = false;
          mutedByHexon = false;
        }
      }, 250);
    })();
    """##

    static let trackerDomains = [
        // Ad networks
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "pagead2.googlesyndication.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "criteo.com",
        "criteo.net", "taboola.com", "outbrain.com", "rubiconproject.com", "pubmatic.com", "openx.net",
        "casalemedia.com", "indexww.com", "moatads.com", "mathtag.com", "bidswitch.net", "sharethrough.com",
        "yieldmo.com", "teads.tv", "media.net", "adform.net", "smartadserver.com", "3lift.com",
        "contextweb.com", "spotxchange.com", "advertising.com", "adroll.com", "revcontent.com", "mgid.com",
        "popads.net", "popcash.net", "exoclick.com", "juicyads.com", "trafficjunky.net", "propellerads.com",
        "zedo.com", "adcolony.com", "applovin.com", "inmobi.com", "unityads.unity3d.com", "serving-sys.com",
        "lijit.com", "sovrn.com", "gumgum.com", "33across.com", "districtm.io", "emxdgt.com", "onetag-sys.com",
        // Analytics, tracking pixels, session recording
        "google-analytics.com", "googletagmanager.com", "googletagservices.com", "analytics.google.com",
        "connect.facebook.net", "pixel.facebook.com", "ads-twitter.com", "analytics.twitter.com",
        "static.ads-twitter.com", "bat.bing.com", "clarity.ms", "px.ads.linkedin.com", "snap.licdn.com",
        "ads.linkedin.com", "analytics.tiktok.com", "tr.snapchat.com", "sc-static.net", "ct.pinterest.com",
        "analytics.pinterest.com", "scorecardresearch.com", "quantserve.com", "quantcount.com", "hotjar.com",
        "hotjar.io", "mixpanel.com", "cdn.segment.com", "api.segment.io", "amplitude.com", "fullstory.com",
        "mouseflow.com", "crazyegg.com", "luckyorange.com", "inspectlet.com", "chartbeat.com", "chartbeat.net",
        "krxd.net", "bluekai.com", "demdex.net", "omtrdc.net", "everesttech.net", "statcounter.com",
        "histats.com", "mc.yandex.ru", "top-fwz1.mail.ru", "appsflyer.com", "adjust.com", "branch.io",
        "kochava.com", "newrelic.com", "nr-data.net", "heapanalytics.com", "kissmetrics.com", "woopra.com",
        "clicky.com", "parsely.com", "comscore.com", "nielsen.com", "imrworldwide.com", "exelator.com",
        "rlcdn.com", "agkn.com", "tapad.com", "liadm.com", "id5-sync.com", "adsymptotic.com", "zeotap.com",
        "eyeota.net", "lotame.com", "crwdcntrl.net", "permutive.com", "permutive.app", "onesignal.com",
        "pushcrew.com", "smartlook.com", "mxpnl.com", "bounceexchange.com", "wunderkind.co",
    ]

    private static func rulesJSON() -> String? {
        guard blockTrackers else { return nil }
        var rules: [[String: Any]] = trackerDomains.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            return ["trigger": ["url-filter": "^https?://([^/]+\\.)?\(escaped)[:/]", "load-type": ["third-party"]],
                    "action": ["type": "block"]]
        }
        // No cookies for anything loaded from a different site than the one you're on.
        rules.append(["trigger": ["url-filter": ".*", "load-type": ["third-party"]],
                      "action": ["type": "block-cookies"]])
        // Hide the empty boxes ads leave behind.
        rules.append(["trigger": ["url-filter": ".*"],
                      "action": ["type": "css-display-none",
                                 "selector": "ins.adsbygoogle, .adsbygoogle, [id^='google_ads_iframe'], [id^='div-gpt-ad'], iframe[src*='doubleclick.net'], .ad-slot, .ad-banner, .advertisement"]])
        let off = shieldOffSites
        if !off.isEmpty {
            rules.append(["trigger": ["url-filter": ".*", "if-domain": off.map { "*" + $0 }],
                          "action": ["type": "ignore-previous-rules"]])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Builds the block list and applies it to every tab.
    static func recompile(then done: (@MainActor () -> Void)? = nil) {
        func finish(_ list: WKContentRuleList?) {
            ruleList = list
            refreshController()
            refreshScripts()
            NotificationCenter.default.post(name: changed, object: nil)
            done?()
            FilterLists.rebuild()   // the big lists follow; they're reused from cache when unchanged
        }
        guard let json = rulesJSON() else { finish(nil); return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "HexonShield",
                                                                encodedContentRuleList: json) { list, error in
            Task { @MainActor in
                if let error { NSLog("Hexon Shield: block list failed to compile: \(error)") }
                finish(list)
            }
        }
    }

    // MARK: Link cleaning

    static let trackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "gclsrc", "msclkid", "yclid", "twclid", "ttclid",
        "igshid", "mc_eid", "mc_cid", "_hsenc", "_hsmi", "mkt_tok", "li_fat_id", "oly_enc_id", "oly_anon_id",
        "vero_id", "vero_conv", "rb_clickid", "s_cid", "_openstat", "wickedid", "epik", "srsltid", "__s",
    ]

    /// The same URL without tracking parameters, or nil if there were none.
    static func stripTracking(_ url: URL) -> URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = c.percentEncodedQueryItems, !items.isEmpty else { return nil }
        let kept = items.filter {
            let n = $0.name.lowercased()
            return !trackingParams.contains(n) && !n.hasPrefix("utm_")
        }
        guard kept.count != items.count else { return nil }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.url
    }

    // MARK: Data

    static func clearAllData(_ done: @escaping @MainActor () -> Void) {
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) {
            Task { @MainActor in done() }
        }
    }
}
