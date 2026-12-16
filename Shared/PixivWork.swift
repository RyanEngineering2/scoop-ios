import Foundation

/// Looks up a pixiv work from its link, using the same public address pixiv's own website uses.
/// Without the person's sign-in (see SignIn.swift) it only sees works anyone can see.
enum PixivWork {
    enum LookupError: LocalizedError {
        case unavailable
        /// Even with the person's sign-in.
        case stillUnavailable
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "pixiv only shows this work to people who are signed in: it may be R-18 or for signed-in "
                    + "users only. Or it was deleted."
            case .stillUnavailable:
                "pixiv won't show this work, even with your sign-in. For an R-18 work, turn on showing "
                    + "R-18 works in pixiv's settings (Viewing restrictions). If your sign-in has run out, "
                    + "sign in again. The work may also be private or deleted."
            case .server(let code):
                "pixiv didn't answer properly (error \(code)). Try again in a moment."
            }
        }
    }

    /// The work's number if this is a link to one, e.g. https://www.pixiv.net/en/artworks/123#2
    /// or the older https://www.pixiv.net/member_illust.php?mode=medium&illust_id=123
    static func id(in url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              ["pixiv.net", "www.pixiv.net", "touch.pixiv.net"].contains(host) else { return nil }
        let parts = url.pathComponents
        let inPath = parts.firstIndex { $0 == "artworks" || $0 == "i" }.flatMap { parts.dropFirst($0 + 1).first }
        let inQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "illust_id" }?.value
        guard let id = inPath ?? inQuery, !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    /// - Parameter cookies: the person's pixiv sign-in, if they signed in to pixiv in Scoop.
    static func lookUp(id: String, cookies: [HTTPCookie] = []) async throws -> FoundPictures {
        let address = URL(string: "https://www.pixiv.net/ajax/illust/\(id)/pages")!
        var request = URLRequest(url: address, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        // Only the sign-in given here, never cookies left over from elsewhere.
        request.httpShouldHandleCookies = false
        let sent = cookies.filter { $0.validFor(address) }
        if !sent.isEmpty {
            request.setValue(HTTPCookie.requestHeaderFields(with: sent)["Cookie"], forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // When pixiv refuses a work, it answers in the usual form but with no pages.
        // Anything else that isn't a 200 is a fault, or something in between blocking the way.
        guard status == 200 || (status < 500 && isAnswer(data)) else { throw LookupError.server(status) }
        do {
            return try pictures(from: data, id: id)
        } catch LookupError.unavailable where !sent.isEmpty {
            throw LookupError.stillUnavailable
        }
    }

    static func pictures(from data: Data, id: String) throws -> FoundPictures {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw LookupError.unavailable }
        // Works it won't show are listed without addresses.
        let pictures = answer.body.compactMap { $0.picture }
        guard !pictures.isEmpty else { throw LookupError.unavailable }

        // pixiv keeps an animation ("ugoira") as separate frames, and only lists the first one here.
        let isAnimation = pictures[0].id.lastPathComponent.contains("_ugoira")
        return FoundPictures(
            title: "pixiv work \(id)",
            // The pictures are only handed out to requests that name this site as where they come from.
            page: URL(string: "https://www.pixiv.net/artworks/\(id)")!,
            pictures: pictures,
            note: isAnimation ? "This work is an animation. Scoop can only save its first frame." : nil,
            isOnePost: !isAnimation
        )
    }

    // MARK: - The parts of pixiv's answer that matter here

    private struct Answer: Decodable {
        var body: [Page]
    }

    private static func isAnswer(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Answer.self, from: data)) != nil
    }

    private struct Page: Decodable {
        struct Addresses: Decodable {
            var small: URL?
            var regular: URL?
            var original: URL?
        }

        var urls: Addresses
        var width: Int?
        var height: Int?

        /// "original" is the upload itself; "regular" is at most 1200 pixels.
        var picture: Picture? {
            let candidates = [urls.original, urls.regular].compactMap { $0 }
            guard let last = candidates.last else { return nil }
            return Picture(
                candidates: candidates,
                thumbnail: urls.small ?? last,
                pixelWidth: width,
                pixelHeight: height
            )
        }
    }
}

extension HTTPCookie {
    /// Whether a browser would send this cookie with a request to this address.
    func validFor(_ address: URL) -> Bool {
        guard let host = address.host?.lowercased() else { return false }
        let domain = self.domain.lowercased()
        // ".pixiv.net" covers pixiv.net and every name under it; "www.pixiv.net" only itself.
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        let matches = host == bare || (domain.hasPrefix(".") && host.hasSuffix(domain))
        let isFresh = expiresDate.map { $0 > Date() } ?? true
        return matches && isFresh && address.path.hasPrefix(path) && (!isSecure || address.scheme == "https")
    }
}
