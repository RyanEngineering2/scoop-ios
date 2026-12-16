import Security
import SwiftUI
import WebKit

/// The sites Scoop can sign in to, so that look-ups see what the person may see there.
///
/// iOS keeps each app's sign-ins to itself, so Scoop can't use the X or pixiv app's: the person signs
/// in once more, on the site's own page in Scoop. The password goes only to that page. Scoop keeps
/// the cookies the site then sets, in the iPhone's keychain, and sends them only to that site.
/// The app and the share button each have their own, as iOS keeps their storage apart too.
enum Site: String, CaseIterable, Identifiable {
    case x, pixiv

    var id: String { rawValue }
    var name: String { self == .x ? "X" : "pixiv" }

    /// The site's own sign-in page.
    var signInPage: URL {
        switch self {
        case .x: URL(string: "https://x.com/login")!
        // Where pixiv's own "Log in" link leads, for phones.
        case .pixiv: URL(string: "https://accounts.pixiv.net/login?return_to=https%3A%2F%2Fwww.pixiv.net%2F&source=touch&view_type=page")!
        }
    }

    /// The site a post's link is on, if Scoop can sign in there.
    init?(link: URL) {
        if XPost.id(in: link) != nil {
            self = .x
        } else if PixivWork.id(in: link) != nil {
            self = .pixiv
        } else {
            return nil
        }
    }

    /// Whether a cookie belongs to this site, which is the only place it's sent.
    func owns(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let sites = self == .x ? ["x.com", "twitter.com"] : ["pixiv.net"]
        return sites.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    /// Whether these cookies are a sign-in, not just a visit.
    func isSignIn(_ cookies: [HTTPCookie]) -> Bool {
        switch self {
        case .x:
            cookies.contains { $0.name == "auth_token" && !$0.value.isEmpty }
        case .pixiv:
            // A signed-in session starts with the account's number: "12345678_…".
            cookies.contains { $0.name == "PHPSESSID" && $0.value.range(of: #"^\d+_"#, options: .regularExpression) != nil }
        }
    }
}

/// The sign-ins Scoop keeps, in the keychain.
enum SignIns {
    private static let service = "Scoop sign-ins"

    /// The site's cookies, if the person signed in to it in this part of Scoop.
    static func cookies(for site: Site) -> [HTTPCookie] {
        var query = base(site)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data,
              let stored = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return [] }
        let cookies = stored.compactMap(\.cookie).filter { $0.expiresDate.map { $0 > Date() } ?? true }
        return site.isSignIn(cookies) ? cookies : []
    }

    static func isSignedIn(to site: Site) -> Bool {
        !cookies(for: site).isEmpty
    }

    static func keep(_ cookies: [HTTPCookie], for site: Site) {
        guard let data = try? JSONEncoder().encode(cookies.filter(site.owns).map(StoredCookie.init)) else { return }
        signOut(of: site)
        var item = base(site)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func signOut(of site: Site) {
        SecItemDelete(base(site) as CFDictionary)
    }

    private static func base(_ site: Site) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: site.rawValue,
        ]
    }

    private struct StoredCookie: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expires: Date?
        var isSecure: Bool
        var isHTTPOnly: Bool

        init(_ cookie: HTTPCookie) {
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path
            expires = cookie.expiresDate
            isSecure = cookie.isSecure
            isHTTPOnly = cookie.isHTTPOnly
        }

        var cookie: HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if let expires { properties[.expires] = expires }
            if isSecure { properties[.secure] = "TRUE" }
            if isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: properties)
        }
    }
}

extension WKWebViewConfiguration {
    /// Says Safari, as some sites turn away browsers they don't know.
    @MainActor func soundsLikeSafari() {
        let version = UIDevice.current.systemVersion.split(separator: ".").first ?? "26"
        applicationNameForUserAgent = "Version/\(version).0 Mobile/15E148 Safari/604.1"
    }
}

// MARK: - Signing in

/// The site's own sign-in page in a sheet. Closes by itself once the site has signed the person in.
struct SignInView: View {
    var site: Site
    /// True if the person is now signed in.
    var done: (Bool) -> Void

    var body: some View {
        NavigationStack {
            SignInPage(site: site) { done(true) }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign In to \(site.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { done(false) }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Text("Your password goes only to \(site.name). Scoop keeps the sign-in on this iPhone and "
                        + "uses it only to look up posts there. Signing in with Google may not work here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(.bar)
                }
        }
    }
}

private struct SignInPage: UIViewRepresentable {
    var site: Site
    var signedIn: () -> Void

    func makeCoordinator() -> SignInBrowser { SignInBrowser(site: site, signedIn: signedIn) }
    func makeUIView(context: Context) -> UIView { context.coordinator.view }
    func updateUIView(_ view: UIView, context: Context) {}

    static func dismantleUIView(_ view: UIView, coordinator: SignInBrowser) {
        coordinator.stop()
    }
}

/// Starts from nothing every time, so another account can be used, and keeps what the site set
/// only once it's a sign-in.
@MainActor
final class SignInBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    let view = UIView()
    private let site: Site
    private let signedIn: () -> Void
    private let webView: WKWebView
    /// Pages the site opened in a new window, such as "Continue with Apple".
    private var popUps: [WKWebView] = []
    private var isDone = false

    init(site: Site, signedIn: @escaping () -> Void) {
        self.site = site
        self.signedIn = signedIn
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.soundsLikeSafari()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.accessibilityIdentifier = "sign-in-page"
        view.addSubview(webView)
        configuration.websiteDataStore.httpCookieStore.add(self)
        webView.load(URLRequest(url: site.signInPage))
    }

    func stop() {
        isDone = true
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        webView.stopLoading()
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.check() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        check()
    }

    private func check() {
        guard !isDone else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task {
            guard site.isSignIn(await store.allCookies().filter(site.owns)), !isDone else { return }
            isDone = true
            // The site sets the rest of its cookies on the way back from the sign-in.
            try? await Task.sleep(for: .seconds(1.5))
            SignIns.keep(await store.allCookies(), for: site)
            signedIn()
        }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let popUp = WKWebView(frame: view.bounds, configuration: configuration)
        popUp.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        popUp.navigationDelegate = self
        popUp.uiDelegate = self
        view.addSubview(popUp)
        popUps.append(popUp)
        return popUp
    }

    func webViewDidClose(_ webView: WKWebView) {
        webView.removeFromSuperview()
        popUps.removeAll { $0 === webView }
    }
}
