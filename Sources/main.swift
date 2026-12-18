// Hexon — a black browser for macOS.
import Cocoa
import WebKit

// MARK: - Palette

enum HX {
    static let bg        = NSColor.black
    static let raised    = NSColor(white: 0.09, alpha: 1)
    static let selected  = NSColor(white: 0.14, alpha: 1)
    static let hover     = NSColor(white: 0.06, alpha: 1)
    static let line      = NSColor(white: 0.10, alpha: 1)
    static let text      = NSColor(white: 0.93, alpha: 1)
    static let dim       = NSColor(white: 0.50, alpha: 1)
    static let warn      = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.25, alpha: 1)
}

// MARK: - Built-in pages

@MainActor
func startPageHTML(isPrivate: Bool) -> String {
    let e = Privacy.engine
    let foot = isPrivate ? "PRIVATE WINDOW · NOTHING IS SAVED"
                         : (Privacy.blockTrackers ? "SHIELD ON · TRACKERS BLOCKED" : "BLACK BY DEFAULT")
    return startPageTemplate
        .replacingOccurrences(of: "%TITLE%", with: isPrivate ? "Private Tab" : "New Tab")
        .replacingOccurrences(of: "%ACTION%", with: e.action)
        .replacingOccurrences(of: "%PARAM%", with: e.param)
        .replacingOccurrences(of: "%PLACEHOLDER%", with: isPrivate ? "Search privately with Hexon" : "Search with Hexon")
        .replacingOccurrences(of: "%FOOT%", with: foot)
}

let startPageTemplate = #"""
<!doctype html><html><head><meta charset="utf-8"><title>%TITLE%</title>
<style>
html,body{margin:0;height:100%;background:#000;color:#eee;font-family:-apple-system,BlinkMacSystemFont,sans-serif;-webkit-user-select:none}
body{display:flex;flex-direction:column;align-items:center;justify-content:center}
.logo{display:flex;align-items:center;gap:22px;margin-bottom:40px}
.logo svg{width:58px;height:58px}
.logo h1{font-weight:200;font-size:60px;letter-spacing:.22em;margin:0 -.22em 0 0}
form{width:min(580px,80vw)}
input{width:100%;box-sizing:border-box;padding:16px 24px;font-size:17px;border-radius:999px;border:1px solid #1e1e1e;background:#080808;color:#fff;outline:none;transition:border-color .2s,background .2s}
input:focus{border-color:#444;background:#0c0c0c}
input::placeholder{color:#4a4a4a}
.foot{position:fixed;bottom:20px;color:#262626;font-size:11px;letter-spacing:.3em}
</style></head><body>
<div class="logo">
<svg viewBox="0 0 100 100"><polygon points="50,4 90,27 90,73 50,96 10,73 10,27" fill="none" stroke="#fff" stroke-width="5" stroke-linejoin="round"/><polygon points="50,32 66,41 66,59 50,68 34,59 34,41" fill="#fff"/></svg>
<h1>HEXON</h1></div>
<form action="%ACTION%" method="get"><input name="%PARAM%" placeholder="%PLACEHOLDER%" autofocus autocomplete="off" spellcheck="false"></form>
<div class="foot">%FOOT%</div>
<script>
document.querySelector('form').addEventListener('submit', e => {
  const v = e.target.querySelector('input').value.trim();
  if (!v) { e.preventDefault(); return; }
  if (/^[a-z][a-z0-9+.-]*:\/\//i.test(v)) { e.preventDefault(); location.href = v; }
  else if (!/\s/.test(v) && (/^localhost(:\d+)?(\/|$)/i.test(v) || /\.[a-z]{2,}(:\d+)?(\/|$)/i.test(v))) {
    e.preventDefault(); location.href = (v.startsWith('localhost') ? 'http://' : 'https://') + v;
  }
});
</script>
</body></html>
"""#

func errorPageHTML(_ message: String, _ url: String) -> String {
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    return """
    <!doctype html><html><head><meta charset="utf-8"><title>Can't open page</title>
    <style>html,body{margin:0;height:100%;background:#000;color:#ddd;font-family:-apple-system,sans-serif}
    body{display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;padding:0 40px}
    h1{font-weight:300;font-size:28px;margin:0 0 14px}p{color:#666;margin:4px 0;max-width:560px;word-break:break-all}
    button{margin-top:28px;background:#111;color:#eee;border:1px solid #2a2a2a;border-radius:999px;padding:10px 26px;font-size:14px;cursor:pointer}
    button:hover{background:#1a1a1a}</style></head><body>
    <h1>Hexon can't open this page</h1><p>\(esc(message))</p><p>\(esc(url))</p>
    <button onclick="location.reload()">Try again</button></body></html>
    """
}

@MainActor
func resolveInput(_ raw: String) -> URL? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if s.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil
        || s.hasPrefix("about:") || s.hasPrefix("file:") {
        return URL(string: s)
    }
    if !s.contains(" ") {
        if s.range(of: "^localhost(:\\d+)?(/|$)", options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: "^\\d{1,3}(\\.\\d{1,3}){3}(:\\d+)?(/|$)", options: .regularExpression) != nil {
            return URL(string: "http://" + s)
        }
        if s.range(of: "\\.[a-zA-Z]{2,}(:\\d+)?(/|$|\\?|#)", options: .regularExpression) != nil {
            return URL(string: "https://" + s)
        }
    }
    return Privacy.engine.url(for: s)
}

// MARK: - Tab model

@MainActor
final class Tab: NSObject {
    let webView: WKWebView
    let isPrivate: Bool
    var onChange: (@MainActor () -> Void)?
    private var observers: [NSKeyValueObservation] = []

    init(configuration: WKWebViewConfiguration, isPrivate: Bool) {
        self.isPrivate = isPrivate
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")   // no white flash
        webView.underPageBackgroundColor = .black
        let fire: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        observers = [
            webView.observe(\.title) { _, _ in fire() },
            webView.observe(\.url) { _, _ in fire() },
            webView.observe(\.estimatedProgress) { _, _ in fire() },
            webView.observe(\.isLoading) { _, _ in fire() },
            webView.observe(\.canGoBack) { _, _ in fire() },
            webView.observe(\.canGoForward) { _, _ in fire() },
        ]
    }

    var isStartPage: Bool {
        guard let u = webView.url else { return true }
        return u.absoluteString == "about:blank"
    }

    var displayTitle: String {
        if let t = webView.title, !t.isEmpty { return t }
        if isStartPage { return isPrivate ? "Private Tab" : "New Tab" }
        return webView.url?.host ?? "Loading…"
    }

    func showStartPage() { webView.loadHTMLString(startPageHTML(isPrivate: isPrivate), baseURL: nil) }

    func tearDown() {
        observers.forEach { $0.invalidate() }
        observers.removeAll()
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

// MARK: - Views

final class DragBar: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

final class TabView: NSView {
    let label = NSTextField(labelWithString: "New Tab")
    let closeButton = NSButton()
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var isSelected = false { didSet { refresh() } }
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        closeButton.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        closeButton.isBordered = false
        closeButton.contentTintColor = HX.dim
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }
    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
    @objc private func closeTapped() { onClose?() }

    private func refresh() {
        layer?.backgroundColor = (isSelected ? HX.selected : hovering ? HX.hover : .clear).cgColor
        label.textColor = isSelected ? HX.text : HX.dim
        closeButton.alphaValue = (isSelected || hovering) ? 1 : 0
    }
}

final class AddressField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { self.currentEditor()?.selectAll(nil) } }
        return ok
    }
}

// MARK: - Browser window

final class BrowserWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate,
                                     WKUIDelegate, WKDownloadDelegate, NSTextFieldDelegate {
    var onClose: (() -> Void)?
    private(set) var tabs: [Tab] = []
    private var tabViews: [TabView] = []
    private(set) var current: Tab?

    private let tabStrip = NSStackView()
    private let webHost = NSView()
    private let addressField = AddressField()
    private let addressBox = NSView()
    private let lockIcon = NSImageView()
    private let progressBar = NSView()
    private var progressWidth: NSLayoutConstraint!
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var reloadButton: NSButton!
    private var downloads: [ObjectIdentifier: URL] = [:]
    private let shieldButton = NSButton()
    private var upgradedFrom: [ObjectIdentifier: URL] = [:]   // tab → the http:// URL we upgraded
    private var protectionObserver: NSObjectProtocol?

    let isPrivate: Bool
    /// Private windows keep cookies and cache in memory only; they vanish when the window closes.
    private let dataStore: WKWebsiteDataStore

    func makeConfiguration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore
        c.userContentController = Privacy.contentController
        c.setURLSchemeHandler(HexonSchemeHandler.shared, forURLScheme: "hexon")
        c.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true     // phishing & malware warnings
        c.preferences.javaScriptCanOpenWindowsAutomatically = false // no pop-ups without a click
        c.mediaTypesRequiringUserActionForPlayback = []
        return c
    }

    init(initialURL: URL? = nil, isPrivate: Bool = false) {
        self.isPrivate = isPrivate
        self.dataStore = isPrivate ? .nonPersistent() : .default()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.backgroundColor = HX.bg
        win.appearance = NSAppearance(named: .darkAqua)
        win.minSize = NSSize(width: 560, height: 380)
        win.title = "Hexon"
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        super.init(window: win)
        win.delegate = self
        buildUI()
        protectionObserver = NotificationCenter.default.addObserver(forName: Privacy.changed, object: nil,
                                                                    queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.protectionChanged() }
        }
        newTab(url: initialURL)
    }

    private func protectionChanged() {
        for t in tabs where t.isStartPage { t.showStartPage() }
        if let c = current, !c.isStartPage { c.webView.reload() }
        updateChrome(animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: UI

    private func iconButton(_ symbol: String, _ action: Selector, _ tip: String) -> NSButton {
        let b = NSButton()
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        b.isBordered = false
        b.contentTintColor = HX.text
        b.target = self
        b.action = action
        b.toolTip = tip
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 30),
                                     b.heightAnchor.constraint(equalToConstant: 28)])
        return b
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = HX.bg.cgColor

        let topBar = DragBar()
        let navBar = DragBar()
        let separator = NSView()
        for v in [topBar, navBar, separator, webHost] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        separator.wantsLayer = true
        separator.layer?.backgroundColor = HX.line.cgColor
        webHost.wantsLayer = true
        webHost.layer?.backgroundColor = HX.bg.cgColor

        // Tabs row
        tabStrip.orientation = .horizontal
        tabStrip.spacing = 4
        tabStrip.distribution = .fillEqually
        tabStrip.translatesAutoresizingMaskIntoConstraints = false
        tabStrip.setHuggingPriority(.defaultHigh, for: .horizontal)
        topBar.addSubview(tabStrip)
        let addTab = iconButton("plus", #selector(newTabAction(_:)), "New Tab  ⌘T")
        addTab.contentTintColor = HX.dim
        topBar.addSubview(addTab)

        // Nav row
        backButton = iconButton("chevron.left", #selector(goBackAction(_:)), "Back  ⌘[")
        forwardButton = iconButton("chevron.right", #selector(goForwardAction(_:)), "Forward  ⌘]")
        reloadButton = iconButton("arrow.clockwise", #selector(reloadAction(_:)), "Reload  ⌘R")
        let homeButton = iconButton("hexagon", #selector(homeAction(_:)), "Home")
        for b in [backButton!, forwardButton!, reloadButton!, homeButton] { navBar.addSubview(b) }

        addressBox.wantsLayer = true
        addressBox.layer?.backgroundColor = HX.raised.cgColor
        addressBox.layer?.cornerRadius = 10
        addressBox.layer?.cornerCurve = .continuous
        addressBox.translatesAutoresizingMaskIntoConstraints = false
        navBar.addSubview(addressBox)

        lockIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        lockIcon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        lockIcon.contentTintColor = HX.dim
        lockIcon.translatesAutoresizingMaskIntoConstraints = false
        addressBox.addSubview(lockIcon)

        addressField.isBordered = false
        addressField.drawsBackground = false
        addressField.focusRingType = .none
        addressField.font = .systemFont(ofSize: 13)
        addressField.textColor = HX.text
        addressField.usesSingleLineMode = true
        addressField.cell?.isScrollable = true
        addressField.cell?.wraps = false
        addressField.placeholderAttributedString = NSAttributedString(
            string: "Search with Hexon or type a URL",
            attributes: [.foregroundColor: NSColor(white: 0.38, alpha: 1), .font: NSFont.systemFont(ofSize: 13)])
        addressField.target = self
        addressField.action = #selector(addressEntered)
        addressField.delegate = self
        addressField.translatesAutoresizingMaskIntoConstraints = false
        addressBox.addSubview(addressField)
        if isPrivate {
            addressField.placeholderAttributedString = NSAttributedString(
                string: "Search privately with Hexon or type a URL",
                attributes: [.foregroundColor: NSColor(white: 0.38, alpha: 1), .font: NSFont.systemFont(ofSize: 13)])
        }

        shieldButton.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        shieldButton.isBordered = false
        shieldButton.target = self
        shieldButton.action = #selector(showShieldMenu(_:))
        shieldButton.translatesAutoresizingMaskIntoConstraints = false
        addressBox.addSubview(shieldButton)

        // Private badge, top right
        let badge = NSStackView()
        badge.orientation = .horizontal
        badge.spacing = 5
        badge.translatesAutoresizingMaskIntoConstraints = false
        if isPrivate {
            let icon = NSImageView(image: NSImage(systemSymbolName: "eye.slash.fill", accessibilityDescription: nil)!)
            icon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            icon.contentTintColor = HX.text
            let text = NSTextField(labelWithString: "PRIVATE")
            text.font = .systemFont(ofSize: 10, weight: .bold)
            text.textColor = HX.text
            badge.addArrangedSubview(icon)
            badge.addArrangedSubview(text)
            badge.toolTip = "Private window: no history, cookies or site data are kept after you close it."
        }
        topBar.addSubview(badge)

        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = NSColor.white.cgColor
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.alphaValue = 0
        content.addSubview(progressBar)
        progressWidth = progressBar.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: content.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 40),

            tabStrip.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 84),
            tabStrip.centerYAnchor.constraint(equalTo: topBar.centerYAnchor, constant: 1),
            addTab.leadingAnchor.constraint(equalTo: tabStrip.trailingAnchor, constant: 4),
            addTab.centerYAnchor.constraint(equalTo: tabStrip.centerYAnchor),
            addTab.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -10),
            badge.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            badge.centerYAnchor.constraint(equalTo: tabStrip.centerYAnchor),

            navBar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            navBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            navBar.heightAnchor.constraint(equalToConstant: 44),

            backButton.leadingAnchor.constraint(equalTo: navBar.leadingAnchor, constant: 10),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 2),
            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 2),
            homeButton.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 2),
            backButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            forwardButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            reloadButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            homeButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),

            addressBox.leadingAnchor.constraint(equalTo: homeButton.trailingAnchor, constant: 8),
            addressBox.trailingAnchor.constraint(equalTo: navBar.trailingAnchor, constant: -12),
            addressBox.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            addressBox.heightAnchor.constraint(equalToConstant: 32),
            lockIcon.leadingAnchor.constraint(equalTo: addressBox.leadingAnchor, constant: 12),
            lockIcon.centerYAnchor.constraint(equalTo: addressBox.centerYAnchor),
            lockIcon.widthAnchor.constraint(equalToConstant: 14),
            addressField.leadingAnchor.constraint(equalTo: lockIcon.trailingAnchor, constant: 8),
            addressField.trailingAnchor.constraint(equalTo: shieldButton.leadingAnchor, constant: -6),
            addressField.centerYAnchor.constraint(equalTo: addressBox.centerYAnchor),
            shieldButton.trailingAnchor.constraint(equalTo: addressBox.trailingAnchor, constant: -8),
            shieldButton.centerYAnchor.constraint(equalTo: addressBox.centerYAnchor),
            shieldButton.widthAnchor.constraint(equalToConstant: 24),
            shieldButton.heightAnchor.constraint(equalToConstant: 24),

            progressBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progressBar.bottomAnchor.constraint(equalTo: separator.bottomAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
            progressWidth,

            separator.topAnchor.constraint(equalTo: navBar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            webHost.topAnchor.constraint(equalTo: separator.bottomAnchor),
            webHost.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webHost.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webHost.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    // MARK: Tabs

    @discardableResult
    func newTab(url: URL?, configuration: WKWebViewConfiguration? = nil, select: Bool = true) -> Tab {
        let tab = Tab(configuration: configuration ?? makeConfiguration(), isPrivate: isPrivate)
        tab.webView.navigationDelegate = self
        tab.webView.uiDelegate = self

        let tv = TabView()
        tv.onSelect = { [weak self, weak tab] in if let tab { self?.select(tab) } }
        tv.onClose = { [weak self, weak tab] in if let tab { self?.close(tab) } }
        tab.onChange = { [weak self, weak tab] in if let tab { self?.tabChanged(tab) } }

        let index = current.flatMap { c in tabs.firstIndex { $0 === c } }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: index)
        tabViews.insert(tv, at: index)
        tabStrip.insertArrangedSubview(tv, at: index)
        let w = tv.widthAnchor.constraint(equalToConstant: 210)
        w.priority = .init(500)
        NSLayoutConstraint.activate([w, tv.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)])

        if let url { tab.webView.load(URLRequest(url: url)) }
        else if configuration == nil { tab.showStartPage() }

        if select { self.select(tab) }
        tabChanged(tab)
        if select && url == nil && configuration == nil { focusAddress(nil) }
        return tab
    }

    func select(_ tab: Tab) {
        if current === tab, tab.webView.superview != nil { return }
        current?.webView.removeFromSuperview()
        current = tab
        let wv = tab.webView
        wv.translatesAutoresizingMaskIntoConstraints = false
        webHost.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: webHost.topAnchor),
            wv.bottomAnchor.constraint(equalTo: webHost.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: webHost.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: webHost.trailingAnchor),
        ])
        for (t, v) in zip(tabs, tabViews) { v.isSelected = t === tab }
        window?.makeFirstResponder(wv)
        updateChrome(animated: false)
    }

    func close(_ tab: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.tearDown()
        tabs.remove(at: i)
        let v = tabViews.remove(at: i)
        tabStrip.removeArrangedSubview(v)
        v.removeFromSuperview()
        if tabs.isEmpty { current = nil; window?.close(); return }
        if current === tab { current = nil; select(tabs[min(i, tabs.count - 1)]) }
    }

    private func tabChanged(_ tab: Tab) {
        if let i = tabs.firstIndex(where: { $0 === tab }) {
            tabViews[i].label.stringValue = tab.displayTitle
            tabViews[i].toolTip = tab.displayTitle
        }
        if tab === current { updateChrome(animated: true) }
    }

    private func updateChrome(animated: Bool) {
        guard let t = current else { return }
        let wv = t.webView
        backButton.isEnabled = wv.canGoBack
        forwardButton.isEnabled = wv.canGoForward
        reloadButton.image = NSImage(systemSymbolName: wv.isLoading ? "xmark" : "arrow.clockwise",
                                     accessibilityDescription: wv.isLoading ? "Stop" : "Reload")
        window?.title = "\(t.displayTitle) — Hexon"

        let scheme = wv.url?.scheme
        if t.isStartPage || scheme == nil || scheme == "hexon" {
            lockIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            lockIcon.contentTintColor = HX.dim; lockIcon.toolTip = nil
        } else if scheme == "https" && wv.hasOnlySecureContent {
            lockIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Secure")
            lockIcon.contentTintColor = HX.dim; lockIcon.toolTip = "Secure connection"
        } else if scheme == "http" || scheme == "https" {
            lockIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Not secure")
            lockIcon.contentTintColor = HX.warn
            lockIcon.toolTip = "Not secure: others on your network could see or change this page"
        } else {
            lockIcon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            lockIcon.contentTintColor = HX.dim; lockIcon.toolTip = nil
        }

        let shieldOn = Privacy.isShieldOn(for: pageURL(t))
        shieldButton.image = NSImage(systemSymbolName: shieldOn ? "checkmark.shield.fill" : "shield.slash",
                                     accessibilityDescription: shieldOn ? "Shield on" : "Shield off")
        shieldButton.contentTintColor = shieldOn ? HX.text : HX.warn
        shieldButton.toolTip = shieldOn ? "Hexon Shield is on: trackers and ads blocked" : "Hexon Shield is off for this site"
        if addressField.currentEditor() == nil {
            if t.isStartPage {
                addressField.stringValue = ""
            } else if let u = wv.url, u.scheme == "hexon", u.host == "search" {
                // On Hexon Search, show what you searched for rather than the internal address.
                addressField.stringValue = URLComponents(url: u, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "q" }?.value ?? ""
            } else {
                addressField.stringValue = wv.url?.absoluteString ?? ""
            }
        }

        let total = window?.contentView?.bounds.width ?? 0
        if wv.isLoading && !t.isStartPage {
            progressBar.alphaValue = 1
            let target = total * max(0.08, wv.estimatedProgress)
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    progressWidth.animator().constant = target
                }
            } else { progressWidth.constant = target }
        } else if progressBar.alphaValue > 0 {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                progressWidth.animator().constant = total
                progressBar.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.progressWidth.constant = 0 }
            })
        }
    }

    // MARK: Actions (also reached from the menu bar via the responder chain)

    @objc func newTabAction(_ sender: Any?) { newTab(url: nil) }
    @objc func closeTabAction(_ sender: Any?) { if let c = current { close(c) } }
    @objc func focusAddress(_ sender: Any?) { window?.makeFirstResponder(addressField) }
    @objc func goBackAction(_ sender: Any?) { current?.webView.goBack() }
    @objc func goForwardAction(_ sender: Any?) { current?.webView.goForward() }
    @objc func reloadAction(_ sender: Any?) {
        guard let wv = current?.webView else { return }
        if wv.isLoading { wv.stopLoading() } else { wv.reload() }
    }
    @objc func hardReloadAction(_ sender: Any?) { current?.webView.reloadFromOrigin() }
    @objc func homeAction(_ sender: Any?) { current?.showStartPage() }
    @objc func zoomInAction(_ sender: Any?) { if let w = current?.webView { w.pageZoom = min(3, w.pageZoom + 0.1) } }
    @objc func zoomOutAction(_ sender: Any?) { if let w = current?.webView { w.pageZoom = max(0.3, w.pageZoom - 0.1) } }
    @objc func actualSizeAction(_ sender: Any?) { current?.webView.pageZoom = 1 }
    @objc func nextTabAction(_ sender: Any?) { cycleTab(1) }
    @objc func previousTabAction(_ sender: Any?) { cycleTab(-1) }
    @objc func selectTabNumber(_ sender: NSMenuItem) {
        guard !tabs.isEmpty else { return }
        let n = sender.tag
        select(n >= 9 ? tabs[tabs.count - 1] : tabs[min(n - 1, tabs.count - 1)])
    }
    private func cycleTab(_ d: Int) {
        guard let c = current, let i = tabs.firstIndex(where: { $0 === c }), tabs.count > 1 else { return }
        select(tabs[(i + d + tabs.count) % tabs.count])
    }

    @objc private func addressEntered() {
        guard let url = resolveInput(addressField.stringValue), let wv = current?.webView else { return }
        wv.load(URLRequest(url: url))
        window?.makeFirstResponder(wv)
    }

    func open(_ url: URL) { newTab(url: url) }

    // MARK: Shield menu

    @objc private func showShieldMenu(_ sender: NSButton) {
        let url = current.flatMap(pageURL)
        let site = Privacy.site(url)
        let on = Privacy.isShieldOn(for: url)
        let menu = NSMenu()
        func info(_ title: String, _ yes: Bool) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.image = NSImage(systemSymbolName: yes ? "checkmark.circle.fill" : "xmark.circle", accessibilityDescription: nil)
            i.isEnabled = false
            menu.addItem(i)
        }
        let header = NSMenuItem(title: on ? "Hexon Shield is ON" + (site.map { " for \($0)" } ?? "")
                                          : "Hexon Shield is OFF" + (site.map { " for \($0)" } ?? ""),
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        info("Ads & trackers blocked", on)
        info("YouTube ads removed", on)
        info("Third-party cookies blocked", on)
        info("Tracking codes removed from links", true)
        info("HTTPS-Only Mode", Privacy.httpsOnly)
        info("Phishing & malware warnings", true)
        info("Global Privacy Control sent", true)
        if isPrivate { info("Private window: nothing is saved", true) }
        menu.addItem(.separator())
        let status = NSMenuItem(title: FilterLists.statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if let site, Privacy.blockTrackers {
            menu.addItem(.separator())
            let toggle = NSMenuItem(title: on ? "Turn Off Shield for \(site)" : "Turn On Shield for \(site)",
                                    action: #selector(toggleSiteShield(_:)), keyEquivalent: "")
            toggle.target = self
            menu.addItem(toggle)
        } else if !Privacy.blockTrackers {
            menu.addItem(.separator())
            let i = NSMenuItem(title: "Turn On Tracker Blocking", action: #selector(enableBlocking), keyEquivalent: "")
            i.target = self
            menu.addItem(i)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    /// The page's web address, or nil for Hexon's own pages.
    private func pageURL(_ t: Tab) -> URL? {
        guard !t.isStartPage, let u = t.webView.url, u.scheme != "hexon" else { return nil }
        return u
    }

    @objc private func toggleSiteShield(_ sender: Any?) {
        guard let url = current?.webView.url else { return }
        Privacy.setShield(!Privacy.isShieldOn(for: url), for: url)
    }
    @objc private func enableBlocking() { Privacy.blockTrackers = true }

    // MARK: HTTPS-Only

    private func offerInsecureHTTP(_ url: URL, in webView: WKWebView) {
        guard let w = window, let host = url.host else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "\(host) doesn't support a secure connection"
        a.informativeText = "Hexon tried to open this site over HTTPS and failed. If you continue, anything you see or type on this page (like passwords) can be read or changed by others on your network."
        a.addButton(withTitle: "Go Back")
        a.addButton(withTitle: "Continue to HTTP Site")
        a.beginSheetModal(for: w) { [weak self, weak webView] r in
            guard let self, let webView else { return }
            if r == .alertSecondButtonReturn {
                Privacy.httpAllowedHosts.insert(host.lowercased())
                webView.load(URLRequest(url: url))
            } else if webView.backForwardList.currentItem == nil,
                      let t = self.tabs.first(where: { $0.webView === webView }) {
                t.showStartPage()   // nothing to stay on: fresh tab
            }   // otherwise the failed load never replaced the page you were on
            self.updateChrome(animated: false)
        }
    }

    // Esc in the address bar restores the current URL.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            addressField.abortEditing()
            updateChrome(animated: false)
            if let wv = current?.webView { window?.makeFirstResponder(wv) }
            return true
        }
        return false
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let o = protectionObserver { NotificationCenter.default.removeObserver(o) }
        tabs.forEach { $0.tearDown() }
        tabs.removeAll()
        onClose?()
    }

    func windowDidResize(_ notification: Notification) {
        if progressBar.alphaValue == 0 { progressWidth.constant = 0 }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "file", "data", "blob", "javascript", "hexon"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel); return
        }
        if let url = action.request.url, url.scheme?.lowercased() == "hexon" {
            // Hexon's own pages only load as a whole tab, never inside another site's frame.
            guard action.targetFrame?.isMainFrame ?? false else { decisionHandler(.cancel); return }
            if url.host == "settings" {
                decisionHandler(.cancel)
                (NSApp.delegate as? AppDelegate)?.showAPIKeyDialog(nil)
                return
            }
            decisionHandler(.allow); return
        }
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command), let url = action.request.url {
            newTab(url: url, select: action.modifierFlags.contains(.shift))
            decisionHandler(.cancel); return
        }
        if action.targetFrame?.isMainFrame == true, let url = action.request.url {
            // HTTPS-Only: quietly upgrade http:// to https://
            if url.scheme?.lowercased() == "http", Privacy.httpsOnly, let host = url.host?.lowercased(),
               !Privacy.isLocal(host), !Privacy.httpAllowedHosts.contains(host),
               var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                c.scheme = "https"
                if c.port == 80 { c.port = nil }
                if let secure = c.url {
                    upgradedFrom[ObjectIdentifier(webView)] = url
                    decisionHandler(.cancel)
                    webView.load(URLRequest(url: secure))
                    return
                }
            }
            // Strip tracking codes (utm_*, fbclid, gclid…) from links
            if action.request.httpMethod?.uppercased() ?? "GET" == "GET", let clean = Privacy.stripTracking(url) {
                decisionHandler(.cancel)
                var r = action.request
                r.url = clean
                webView.load(r)
                return
            }
        }
        decisionHandler(action.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        decisionHandler(response.canShowMIMEType && !attachment ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let original = upgradedFrom.removeValue(forKey: ObjectIdentifier(webView)),
           (error as NSError).code != NSURLErrorCancelled {
            offerInsecureHTTP(original, in: webView)   // the https:// version didn't work
            return
        }
        showError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        upgradedFrom.removeValue(forKey: ObjectIdentifier(webView))
    }

    // Camera / microphone: always ask, default to "Don't Allow".
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let what: String
        switch type {
        case .camera: what = "camera"
        case .microphone: what = "microphone"
        case .cameraAndMicrophone: what = "camera and microphone"
        @unknown default: what = "camera or microphone"
        }
        guard let w = window else { decisionHandler(.deny); return }
        let a = NSAlert()
        a.messageText = "Allow \(origin.host) to use your \(what)?"
        a.informativeText = "Only allow this for sites you trust."
        a.addButton(withTitle: "Don't Allow")
        a.addButton(withTitle: "Allow")
        a.beginSheetModal(for: w) { decisionHandler($0 == .alertSecondButtonReturn ? .grant : .deny) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showError(error, in: webView)
    }
    private func showError(_ error: Error, in webView: WKWebView) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && (e.code == 102 || e.code == 204) { return }  // download / plugin handled
        let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? webView.url?.absoluteString ?? ""
        webView.loadHTMLString(errorPageHTML(e.localizedDescription, failing), baseURL: URL(string: failing))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        newTab(url: nil, configuration: configuration).webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let t = tabs.first(where: { $0.webView === webView }) { close(t) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = frame.request.url?.host ?? "Hexon"; a.informativeText = message
        a.addButton(withTitle: "OK")
        guard let w = window else { completionHandler(); return }
        a.beginSheetModal(for: w) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = frame.request.url?.host ?? "Hexon"; a.informativeText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        guard let w = window else { completionHandler(false); return }
        a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = frame.request.url?.host ?? "Hexon"; a.informativeText = prompt
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = defaultText ?? ""
        a.accessoryView = f
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        guard let w = window else { completionHandler(nil); return }
        a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn ? f.stringValue : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        guard let w = window else { completionHandler(nil); return }
        p.beginSheetModal(for: w) { completionHandler($0 == .OK ? p.urls : nil) }
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = (suggestedFilename as NSString).deletingPathExtension
        let ext = (suggestedFilename as NSString).pathExtension
        var dest = dir.appendingPathComponent(suggestedFilename)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        // Never download silently: ask first.
        guard let w = window else { completionHandler(nil); return }
        let a = NSAlert()
        a.messageText = "Download “\(suggestedFilename)”?"
        let from = download.originalRequest?.url?.host ?? "this site"
        a.informativeText = "From \(from). It will be saved to Downloads, and macOS will check it before it can be opened."
        a.addButton(withTitle: "Download")
        a.addButton(withTitle: "Cancel")
        let key = ObjectIdentifier(download)
        a.beginSheetModal(for: w) { [weak self] r in
            if r == .alertFirstButtonReturn {
                self?.downloads[key] = dest
                completionHandler(dest)
            } else {
                completionHandler(nil)
            }
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let dest = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"),
                                                         object: dest.path)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads.removeValue(forKey: ObjectIdentifier(download))
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var controllers: [BrowserWindowController] = []
    private var pendingURLs: [URL] = []
    private var launched = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Privacy.registerDefaults()
        buildMenu()
        // Build the tracker block list before the first page loads, so nothing slips through.
        Privacy.recompile { [weak self] in
            guard let self, !self.launched else { return }
            self.launched = true
            let w = self.newWindow(url: self.pendingURLs.first)
            self.pendingURLs.dropFirst().forEach { w.open($0) }
            self.pendingURLs.removeAll()
            NSApp.activate(ignoringOtherApps: true)
            FilterLists.updateIfStale()
            Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
                MainActor.assumeIsolated { FilterLists.updateIfStale() }
            }
        }
    }

    @discardableResult
    func newWindow(url: URL? = nil, isPrivate: Bool = false) -> BrowserWindowController {
        let c = BrowserWindowController(initialURL: url, isPrivate: isPrivate)
        c.onClose = { [weak self, weak c] in self?.controllers.removeAll { $0 === c } }
        controllers.append(c)
        if let key = NSApp.keyWindow, controllers.count > 1 {
            c.window?.setFrame(key.frame.offsetBy(dx: 26, dy: -26), display: false)
        } else {
            c.window?.center()
        }
        c.showWindow(nil)
        return c
    }

    @objc func newWindowAction(_ sender: Any?) { newWindow() }
    @objc func newPrivateWindowAction(_ sender: Any?) { newWindow(isPrivate: true) }

    // MARK: Privacy menu

    @objc func toggleBlocking(_ sender: Any?) { Privacy.blockTrackers.toggle() }
    @objc func toggleHTTPSOnly(_ sender: Any?) { Privacy.httpsOnly.toggle() }
    @objc func toggleClearOnQuit(_ sender: Any?) { Privacy.clearOnQuit.toggle() }
    @objc func chooseEngine(_ sender: NSMenuItem) { Privacy.engine = Privacy.engines[sender.tag] }
    @objc func resetSiteShields(_ sender: Any?) { Privacy.shieldOffSites = [] }

    @objc func updateFilterLists(_ sender: Any?) {
        FilterLists.updateIfStale(force: true) { ok in
            let a = NSAlert()
            a.messageText = ok ? "Ad-block lists are up to date" : "Couldn't download the ad-block lists"
            a.informativeText = ok ? "Hexon will finish applying them in a few seconds."
                                   : "Check your internet connection and try again. The lists you already have keep working."
            a.runModal()
        }
    }

    @objc func showAPIKeyDialog(_ sender: Any?) {
        let hasKey = Keychain.readKey() != nil
        let a = NSAlert()
        a.messageText = "Hexon Search API Key"
        a.informativeText = "Hexon Search gets its results from the Brave Search API. Paste your key below. It's stored in your Mac's Keychain and only ever sent to Brave.\n\nNo key yet? Click “Get a Free Key”, sign up, choose the Free plan, then copy the key from “API Keys”."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = hasKey ? "Key saved. Paste a new one to replace it" : "Paste your API key"
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Get a Free Key")
        if hasKey { a.addButton(withTitle: "Remove Key") }
        a.window.initialFirstResponder = field
        switch a.runModal() {
        case .alertFirstButtonReturn:
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            if Keychain.saveKey(key) { Privacy.notifyChanged() }
            else {
                let err = NSAlert(); err.messageText = "Couldn't save the key to the Keychain"; err.runModal()
            }
        case .alertThirdButtonReturn:
            openInFrontWindow(URL(string: "https://brave.com/search/api/")!)
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
            Keychain.deleteKey()
            Privacy.notifyChanged()
        default: break
        }
    }

    private func openInFrontWindow(_ url: URL) {
        let target = (NSApp.keyWindow?.windowController as? BrowserWindowController) ?? controllers.last
        if let target { target.open(url); target.window?.makeKeyAndOrderFront(nil) } else { newWindow(url: url) }
    }

    @objc func clearBrowsingData(_ sender: Any?) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Clear all cookies, cache and website data?"
        a.informativeText = "You'll be signed out of websites. This can't be undone."
        a.addButton(withTitle: "Clear")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Privacy.clearAllData {
            let done = NSAlert()
            done.messageText = "Browsing data cleared"
            done.runModal()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleBlocking(_:)): item.state = Privacy.blockTrackers ? .on : .off
        case #selector(toggleHTTPSOnly(_:)): item.state = Privacy.httpsOnly ? .on : .off
        case #selector(toggleClearOnQuit(_:)): item.state = Privacy.clearOnQuit ? .on : .off
        case #selector(chooseEngine(_:)): item.state = Privacy.engines[item.tag].name == Privacy.engine.name ? .on : .off
        case #selector(resetSiteShields(_:)): return !Privacy.shieldOffSites.isEmpty
        default: break
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Privacy.clearOnQuit else { return .terminateNow }
        Privacy.clearAllData { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingURLs += urls; return }
        let target = (NSApp.keyWindow?.windowController as? BrowserWindowController) ?? controllers.last
        if let target { urls.forEach { target.open($0) }; target.window?.makeKeyAndOrderFront(nil) }
        else { let w = newWindow(url: urls.first); urls.dropFirst().forEach { w.open($0) } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func buildMenu() {
        let main = NSMenu()
        func item(_ title: String, _ action: String?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action.map(NSSelectorFromString), keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            i.target = target
            return i
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
            return m
        }

        _ = menu("Hexon", [
            item("About Hexon", "orderFrontStandardAboutPanel:"),
            .separator(),
            item("Hide Hexon", "hide:", "h"),
            item("Hide Others", "hideOtherApplications:", "h", [.command, .option]),
            item("Show All", "unhideAllApplications:"),
            .separator(),
            item("Quit Hexon", "terminate:", "q"),
        ])
        _ = menu("File", [
            item("New Tab", "newTabAction:", "t"),
            item("New Window", "newWindowAction:", "n", target: self),
            item("New Private Window", "newPrivateWindowAction:", "n", [.command, .shift], target: self),
            item("Open Location…", "focusAddress:", "l"),
            .separator(),
            item("Close Tab", "closeTabAction:", "w"),
            item("Close Window", "performClose:", "w", [.command, .shift]),
        ])
        _ = menu("Edit", [
            item("Undo", "undo:", "z"),
            item("Redo", "redo:", "z", [.command, .shift]),
            .separator(),
            item("Cut", "cut:", "x"),
            item("Copy", "copy:", "c"),
            item("Paste", "paste:", "v"),
            item("Select All", "selectAll:", "a"),
        ])
        _ = menu("View", [
            item("Reload Page", "reloadAction:", "r"),
            item("Reload Ignoring Cache", "hardReloadAction:", "r", [.command, .shift]),
            .separator(),
            item("Actual Size", "actualSizeAction:", "0"),
            item("Zoom In", "zoomInAction:", "="),
            item("Zoom Out", "zoomOutAction:", "-"),
            .separator(),
            item("Enter Full Screen", "toggleFullScreen:", "f", [.command, .control]),
        ])
        _ = menu("History", [
            item("Back", "goBackAction:", "["),
            item("Forward", "goForwardAction:", "]"),
            item("Home", "homeAction:", "h", [.command, .shift]),
        ])
        let engineMenu = NSMenu(title: "Search Engine")
        for (i, e) in Privacy.engines.enumerated() {
            engineMenu.addItem(item(e.name, "chooseEngine:", tag: i, target: self))
        }
        let engineItem = NSMenuItem(title: "Search Engine", action: nil, keyEquivalent: "")
        engineItem.submenu = engineMenu
        _ = menu("Privacy", [
            item("Block Ads & Trackers", "toggleBlocking:", target: self),
            item("Update Ad-Block Lists Now", "updateFilterLists:", target: self),
            item("HTTPS-Only Mode", "toggleHTTPSOnly:", target: self),
            item("Clear Cookies & Data When Quitting", "toggleClearOnQuit:", target: self),
            .separator(),
            engineItem,
            item("Hexon Search API Key…", "showAPIKeyDialog:", target: self),
            .separator(),
            item("Turn Shield Back On for All Sites", "resetSiteShields:", target: self),
            item("Clear Browsing Data…", "clearBrowsingData:", "\u{8}", [.command, .shift], target: self),
        ])
        var windowItems: [NSMenuItem] = [
            item("Minimize", "performMiniaturize:", "m"),
            item("Zoom", "performZoom:"),
            .separator(),
            item("Show Next Tab", "nextTabAction:", "}"),
            item("Show Previous Tab", "previousTabAction:", "{"),
        ]
        let ctrlTab = item("Next Tab", "nextTabAction:", "\t", .control)
        let ctrlShiftTab = item("Previous Tab", "previousTabAction:", "\t", [.control, .shift])
        for h in [ctrlTab, ctrlShiftTab] { h.isHidden = true; h.allowsKeyEquivalentWhenHidden = true }
        windowItems += [ctrlTab, ctrlShiftTab, .separator()]
        for n in 1...9 {
            windowItems.append(item(n == 9 ? "Last Tab" : "Tab \(n)", "selectTabNumber:", "\(n)", tag: n))
        }
        let windowMenu = menu("Window", windowItems)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
