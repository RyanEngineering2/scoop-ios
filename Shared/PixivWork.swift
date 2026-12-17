import Foundation

/// Looks up a pixiv work from its link, using the same public address pixiv's own website uses.
/// Without the person's sign-in (see SignIn.swift) it only sees works anyone can see.
enum PixivWork {
    enum LookupError: LocalizedError {
        case unavailable
        /// Even with the person's sign-in.
        case stillUnavailable
        case server(Int)
        case noArtist

        var errorDescription: String? {
            switch self {
            case .noArtist:
                "pixiv has no artist at this link, or doesn't show them."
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
    /// - Parameter withArtist: also ask who made it, for the folder in Files. A profile already knows.
    static func lookUp(id: String, cookies: [HTTPCookie] = [], withArtist: Bool = true) async throws -> FoundPictures {
        async let artist: String? = withArtist ? artistName(ofWork: id, cookies: cookies) : nil
        let (data, status) = try await ask("https://www.pixiv.net/ajax/illust/\(id)/pages", cookies: cookies)
        // When pixiv refuses a work, it answers in the usual form but with no pages.
        // Anything else that isn't a 200 is a fault, or something in between blocking the way.
        guard status == 200 || (status < 500 && isAnswer(data)) else { throw LookupError.server(status) }
        var found: FoundPictures
        do {
            found = try pictures(from: data, id: id)
        } catch LookupError.unavailable where !cookies.isEmpty {
            throw LookupError.stillUnavailable
        }
        if let name = await artist { found.account = folderName(for: name) }
        // An animation: its frames, to make a GIF of. Without them, its first frame.
        if found.pictures.first?.id.lastPathComponent.contains("_ugoira") == true,
           let meta = try? await ask("https://www.pixiv.net/ajax/illust/\(id)/ugoira_meta", cookies: cookies),
           let frames = Self.animation(fromUgoiraMeta: meta.0) {
            var picture = found.pictures[0]
            picture.animation = frames
            picture.fileName = id
            found.pictures = [picture]
            found.note = nil
            found.isOnePost = true
        }
        return found
    }

    /// Reads ajax/illust/ID/ugoira_meta: a zip of the frames at full size ("originalSrc") or at most
    /// 600 pixels ("src"), and each frame's file and how long it shows, in order.
    static func animation(fromUgoiraMeta data: Data) -> Animation? {
        guard let meta = try? JSONDecoder().decode(UgoiraMeta.self, from: data),
              let zip = meta.body.originalSrc ?? meta.body.src, !meta.body.frames.isEmpty else { return nil }
        return Animation(source: .frames(
            zip: zip, files: meta.body.frames.map(\.file), delays: meta.body.frames.map(\.delay)))
    }

    /// The folder Files saves an artist's works into.
    static func folderName(for artist: String) -> String { "\(artist) (pixiv)" }

    /// Asks pixiv's website for something, the way the website itself does.
    private static func ask(_ address: String, cookies: [HTTPCookie]) async throws -> (Data, Int) {
        let address = URL(string: address)!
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
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func artistName(ofWork id: String, cookies: [HTTPCookie]) async -> String? {
        guard let (data, _) = try? await ask("https://www.pixiv.net/ajax/illust/\(id)", cookies: cookies) else { return nil }
        return body(of: data)?["userName"] as? String
    }

    // MARK: - An artist's profile

    /// The artist's number if this is a link to their profile, e.g. https://www.pixiv.net/en/users/123,
    /// https://www.pixiv.net/users/123/illustrations or the older member.php?id=123.
    static func artistID(in url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              ["pixiv.net", "www.pixiv.net", "touch.pixiv.net"].contains(host) else { return nil }
        let parts = url.pathComponents
        var id = parts.firstIndex(of: "users").flatMap { parts.dropFirst($0 + 1).first }
        if ["member.php", "member_illust.php"].contains(parts.last ?? "") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            // member_illust.php with an illust_id is a work, not a profile.
            if !items.contains(where: { $0.name == "illust_id" }) { id = items.first { $0.name == "id" }?.value }
        }
        guard let id, !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    /// Every illustration and manga of an artist, newest first, and their name.
    static func works(ofArtist id: String, cookies: [HTTPCookie]) async throws -> (ids: [String], name: String?) {
        async let name = artistName(id: id, cookies: cookies)
        let (data, status) = try await ask("https://www.pixiv.net/ajax/user/\(id)/profile/all", cookies: cookies)
        guard status == 200 || (status < 500 && isAnswerOrRefusal(data)) else { throw LookupError.server(status) }
        let ids = try workIDs(fromProfile: data)
        return (ids, await name)
    }

    private static func artistName(id: String, cookies: [HTTPCookie]) async -> String? {
        guard let (data, _) = try? await ask("https://www.pixiv.net/ajax/user/\(id)", cookies: cookies) else { return nil }
        return body(of: data)?["name"] as? String
    }

    /// Reads ajax/user/ID/profile/all. Works are listed by number, as an object, or as an empty
    /// list when there are none.
    static func workIDs(fromProfile data: Data) throws -> [String] {
        guard let body = body(of: data) else { throw LookupError.noArtist }
        let ids = ["illusts", "manga"].flatMap { (body[$0] as? [String: Any])?.keys.map { $0 } ?? [] }
        return Set(ids)
            .filter { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 > $1 }
    }

    /// The "body" of one of pixiv's answers, unless it's an error.
    private static func body(of data: Data) -> [String: Any]? {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              answer["error"] as? Bool != true else { return nil }
        return answer["body"] as? [String: Any]
    }

    /// pixiv's own answer, which says whether it's an error, and not something in between.
    private static func isAnswerOrRefusal(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] is Bool
    }

    static func pictures(from data: Data, id: String) throws -> FoundPictures {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw LookupError.unavailable }
        // Works it won't show are listed without addresses. In Files, each page is named the way
        // pixiv names it: 123_p0, 123_p1…
        let pictures = answer.body.enumerated().compactMap { index, page -> Picture? in
            var picture = page.picture
            picture?.fileName = "\(id)_p\(index)"
            return picture
        }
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

    private struct UgoiraMeta: Decodable {
        struct Body: Decodable {
            struct Frame: Decodable {
                var file: String
                var delay: Int
            }

            var src: URL?
            var originalSrc: URL?
            var frames: [Frame]
        }

        var body: Body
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
