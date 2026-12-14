import Foundation
import JavaScriptCore

/// Looks up an X (Twitter) post from its link, using the same public address X's own
/// embedded posts use. No sign-in, so it only sees posts anyone can see.
enum XPost {
    enum LookupError: LocalizedError {
        case unavailable
        case onlyVideo
        case noPictures
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "X won't show this post without signing in (it may be private, age-restricted or deleted). "
                    + "If you can see it in Safari, hold a picture there instead."
            case .onlyVideo:
                "This post only has video, and Scoop saves pictures."
            case .noPictures:
                "This post has no pictures."
            case .server(let code):
                "X didn't answer properly (error \(code)). Try again in a moment."
            }
        }
    }

    /// The post's number if this is a link to a post, e.g. https://x.com/name/status/123/photo/1
    static func id(in url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let isX = ["x.com", "twitter.com"].contains { host == $0 || host.hasSuffix("." + $0) }
        guard isX else { return nil }
        let parts = url.pathComponents
        guard let status = parts.firstIndex(where: { $0 == "status" || $0 == "statuses" }),
              status + 1 < parts.count else { return nil }
        let id = parts[status + 1].prefix { $0.isASCII && $0.isNumber }
        return id.isEmpty ? nil : String(id)
    }

    static func lookUp(id: String, page: URL) async throws -> FoundPictures {
        var address = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result")!
        address.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "token", value: token(for: id)),
        ]
        var request = URLRequest(url: address.url!, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw LookupError.unavailable }
        guard status == 200 else { throw LookupError.server(status) }
        return try pictures(from: data, page: page)
    }

    static func pictures(from data: Data, page: URL) throws -> FoundPictures {
        guard let post = try? JSONDecoder().decode(Post.self, from: data), post.__typename == "Tweet" else {
            throw LookupError.unavailable
        }
        let media = post.mediaDetails ?? []
        let own = media.compactMap { $0.picture(selected: true) }
        // Pictures in the post it quotes are offered too. They're only ticked when they're all there is.
        let quoted = (post.quoted_tweet?.mediaDetails ?? []).compactMap { $0.picture(selected: own.isEmpty) }
        let videos = media.filter { $0.type != "photo" }.count

        let all = own + quoted
        guard !all.isEmpty else { throw videos > 0 ? LookupError.onlyVideo : LookupError.noPictures }
        return FoundPictures(
            title: post.user.map { "\($0.name) (@\($0.screen_name))" } ?? "X post",
            page: page,
            pictures: all,
            note: videos > 0 ? "This post also has video, which Scoop doesn't save." : nil,
            isOnePost: true
        )
    }

    /// The number X's embed script sends along with the ID.
    static func token(for id: String) -> String {
        let script = "((Number('\(id)') / 1e15) * Math.PI).toString(36).replace(/(0+|\\.)/g, '')"
        return JSContext()?.evaluateScript(script)?.toString() ?? "a"
    }

    // MARK: - The parts of X's answer that matter here

    private struct Post: Decodable {
        var __typename: String
        var user: User?
        var mediaDetails: [Media]?
        var quoted_tweet: Quoted?
    }

    private struct Quoted: Decodable {
        var mediaDetails: [Media]?
    }

    private struct User: Decodable {
        var name: String
        var screen_name: String
    }

    private struct Media: Decodable {
        struct Size: Decodable {
            var width: Int
            var height: Int
        }

        var type: String
        var media_url_https: URL
        var original_info: Size?

        /// X keeps several sizes of each picture and picks one by name; "orig" is the upload itself.
        func picture(selected: Bool) -> Picture? {
            guard type == "photo" else { return nil }
            let format = media_url_https.pathExtension.isEmpty ? "jpg" : media_url_https.pathExtension
            let base = media_url_https.deletingPathExtension().absoluteString
            func sized(_ name: String) -> URL { URL(string: "\(base)?format=\(format)&name=\(name)")! }
            return Picture(
                candidates: [sized("orig"), sized("4096x4096"), sized("large")],
                thumbnail: sized("small"),
                pixelWidth: original_info?.width,
                pixelHeight: original_info?.height,
                startsSelected: selected
            )
        }
    }
}
