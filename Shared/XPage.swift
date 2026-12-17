import WebKit

/// Opens an X post on X's own website, in a web view nobody sees, with the person's X sign-in, and
/// reads the post as the website got it (see xpage.js). Slower than the embed address that
/// XPost.swift uses, but it sees what the person may see: posts marked sensitive, and posts from
/// private accounts they follow.
@MainActor
final class XPage: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var failure: Error?

    /// - Parameter cookies: the person's X sign-in. Without one, X only shows what anyone may see.
    static func lookUp(id: String, page: URL, cookies: [HTTPCookie]) async throws -> FoundPictures {
        let reader = XPage()
        defer { reader.webView.stopLoading() }
        return try await reader.read(id: id, page: page, cookies: cookies)
    }

    override init() {
        webView = Self.makeWebView()
        super.init()
        webView.navigationDelegate = self
    }

    /// A web view for X's website, with its own empty store and xpage.js in every page.
    static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.soundsLikeSafari()
        if let file = Bundle.main.url(forResource: "xpage", withExtension: "js"),
           let source = try? String(contentsOf: file, encoding: .utf8) {
            // In the page's own world, where X's website asks for its answers.
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        return WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    }

    private func read(id: String, page: URL, cookies: [HTTPCookie]) async throws -> FoundPictures {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in cookies { await store.setCookie(cookie) }
        webView.load(URLRequest(url: URL(string: "https://x.com/i/status/\(id)")!, timeoutInterval: 20))

        // X's server usually puts the post in the page itself; otherwise the website asks for it
        // shortly after. Give up 10 seconds after the page has settled, or after 30 in all.
        var settled = 0
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(500))
            if let failure { throw failure }
            let post = try? await webView.callAsyncJavaScript(
                "return window.scoopXPage ? window.scoopXPage.get(id) : null",
                arguments: ["id": id], in: nil, contentWorld: .page) as? String
            if let post { return try XPost.pictures(fromWebsite: Data(post.utf8), id: id, page: page) }

            // X sends people who aren't signed in to its sign-in page.
            let path = webView.url?.path.lowercased() ?? ""
            if !cookies.isEmpty, ["/login", "/i/flow/login", "/i/jf/onboarding"].contains(where: { path.hasPrefix($0) }) {
                throw XPost.LookupError.signInExpired
            }
            settled = webView.isLoading ? 0 : settled + 1
            if settled >= 20 { break }
        }
        throw XPost.LookupError.unavailable
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        failure = error
    }
}
