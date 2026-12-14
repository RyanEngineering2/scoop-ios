import Foundation

/// Looks up a pixiv work from its link, using the same public address pixiv's own website uses.
/// No sign-in, so it only sees works anyone can see.
enum PixivWork {
    enum LookupError: LocalizedError {
        case unavailable
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "pixiv won't show this work without signing in (it may be age-restricted, private or deleted). "
                    + "If you can see it in Safari, hold a picture there instead."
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

    static func lookUp(id: String) async throws -> FoundPictures {
        var request = URLRequest(
            url: URL(string: "https://www.pixiv.net/ajax/illust/\(id)/pages")!, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // When pixiv refuses a work, it answers in the usual form but with no pages.
        // Anything else that isn't a 200 is a fault, or something in between blocking the way.
        guard status == 200 || (status < 500 && isAnswer(data)) else { throw LookupError.server(status) }
        return try pictures(from: data, id: id)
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
