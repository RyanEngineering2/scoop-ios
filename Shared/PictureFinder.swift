import Foundation
import UniformTypeIdentifiers
import WebKit

/// Turns a shared or pasted link into a list of pictures.
enum PictureFinder {
    enum FindError: LocalizedError {
        case noPictures
        case noVideoFile
        case notALink
        case pageFailed(String)

        var errorDescription: String? {
            switch self {
            case .noPictures: "No pictures or videos were found on this page."
            case .noVideoFile:
                "This page's video can't be saved: the site doesn't offer a file that iPhones can keep."
            case .notALink: "That isn't a web link."
            case .pageFailed(let reason): "The page didn't load. \(reason)"
            }
        }
    }

    /// - Parameter onPage: what collect.js already found, when the page was shared from Safari.
    static func find(_ url: URL, onPage: FoundPictures? = nil) async throws -> FoundPictures {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw FindError.notALink
        }

        do {
            if let id = XPost.id(in: url) { return try await findXPost(id, page: url) }
            if let id = PixivWork.id(in: url) {
                return try await PixivWork.lookUp(id: id, cookies: SignIns.cookies(for: .pixiv))
            }
        } catch {
            // Safari may be signed in and showing a post the lookup can't see.
            if let onPage, !onPage.pictures.isEmpty { return onPage }
            throw error
        }

        if let onPage, !onPage.pictures.isEmpty { return onPage }

        // A link straight to a file.
        if let type = UTType(filenameExtension: url.pathExtension) {
            var file: Picture?
            if type.conforms(to: .image), type != .svg {
                file = Picture(candidates: [url], thumbnail: url)
            } else if type.conforms(to: .movie) {
                file = Picture(versions: [Video.Version(url: url)], seconds: nil, thumbnail: nil)
            }
            if let file { return FoundPictures(title: url.lastPathComponent, page: url, pictures: [file]) }
        }

        let found = try await PageScanner().scan(url)
        guard !found.pictures.isEmpty else {
            throw found.note == nil ? FindError.noPictures : FindError.noVideoFile
        }
        return found
    }

    /// X's embed address first, which is quick. If that doesn't have it all and the person signed in
    /// to X in Scoop, X's own website, which shows what they may see there.
    private static func findXPost(_ id: String, page: URL) async throws -> FoundPictures {
        let cookies = SignIns.cookies(for: .x)
        // For the simulator tests, which have no X account: straight to the website, unsigned.
        let isTest = UserDefaults.standard.bool(forKey: "ScoopReadsXWebsite")
        let readsWebsite = !cookies.isEmpty || isTest
        var quick: FoundPictures?
        if !isTest {
            do {
                quick = try await XPost.lookUp(id: id, page: page)
            } catch XPost.LookupError.unavailable where readsWebsite {
                // The website may show it.
            } catch XPost.LookupError.videoUnavailable where readsWebsite {
                // The same.
            }
        }
        if let quick, quick.leftOut == 0 || !readsWebsite { return quick }

        do {
            let seen = try await XPage.lookUp(id: id, page: page, cookies: cookies)
            if let quick, quick.pictures.count >= seen.pictures.count { return quick }
            return seen
        } catch {
            if let quick { return quick }
            if case XPost.LookupError.unavailable = error, !cookies.isEmpty { throw XPost.LookupError.stillUnavailable }
            throw error
        }
    }

    /// The first web link in some text, for apps that share "Look at this https://…".
    static func firstLink(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.matches(in: text, range: range)
            .compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }
}

/// Loads a page in a web view nobody sees and runs collect.js on it, so pages that build
/// themselves with scripts work too.
@MainActor
private final class PageScanner: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var failure: Error?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    func scan(_ url: URL) async throws -> FoundPictures {
        guard let script = Bundle.main.url(forResource: "collect", withExtension: "js"),
              let source = try? String(contentsOf: script, encoding: .utf8)
        else { throw PictureFinder.FindError.pageFailed("collect.js is missing from the app.") }

        defer { webView.stopLoading() }
        webView.load(URLRequest(url: url, timeoutInterval: 20))

        // Check again and again until the number of pictures settles, for up to about 15 seconds.
        // Scrolling down a little each time wakes up pictures that only load when they're near.
        var best = FoundPictures(title: "", page: url, pictures: [])
        var unchanged = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(750))
            if let failure { throw PictureFinder.FindError.pageFailed(failure.localizedDescription) }
            let body = source + "\nwindow.scrollBy(0, window.innerHeight);\nreturn ScoopFinder.collect();"
            let result = try? await webView.callAsyncJavaScript(
                body, arguments: [:], in: nil, contentWorld: .defaultClient)
            guard let collected = result as? [String: Any],
                  let found = FoundPictures(collected: collected) else { continue }
            if found.pictures.count > best.pictures.count {
                best = found
                unchanged = 0
            } else if !webView.isLoading {
                best.note = best.note ?? found.note
                unchanged += 1
                if unchanged >= (best.pictures.isEmpty ? 5 : 2) { break }
            }
        }
        return best
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        failure = error
    }
}
