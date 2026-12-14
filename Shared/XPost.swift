import Foundation
import JavaScriptCore

/// Looks up an X (Twitter) post from its link, using the same public address X's own
/// embedded posts use. No sign-in, so it only sees posts anyone can see.
enum XPost {
    enum LookupError: LocalizedError {
        case unavailable
        case videoUnavailable
        case noPictures
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "X won't show this post without signing in (it may be private, age-restricted or deleted). "
                    + "If you can see it in Safari, hold a picture there instead."
            case .videoUnavailable:
                "X doesn't hand out this post's video."
            case .noPictures:
                "This post has no pictures or videos."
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
        // What's in the post it quotes is offered too, but only ticked when that's all there is.
        let quoted = (post.quoted_tweet?.mediaDetails ?? []).compactMap { $0.picture(selected: own.isEmpty) }
        let left = media.count - own.count

        let all = own + quoted
        guard !all.isEmpty else { throw left > 0 ? LookupError.videoUnavailable : LookupError.noPictures }
        return FoundPictures(
            title: post.user.map { "\($0.name) (@\($0.screen_name))" } ?? "X post",
            page: page,
            pictures: all,
            note: left > 0 ? "X doesn't hand out one of this post's videos." : nil,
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

        struct VideoInfo: Decodable {
            struct File: Decodable {
                var url: URL
                var content_type: String
                var bitrate: Int?
            }

            var duration_millis: Double?
            var variants: [File]
        }

        var type: String
        /// The picture itself, or a still from the video.
        var media_url_https: URL
        var original_info: Size?
        /// Set for videos and for what X calls GIFs, which are short videos too.
        var video_info: VideoInfo?

        /// X keeps several sizes of each picture and picks one by name; "orig" is the upload itself.
        func picture(selected: Bool) -> Picture? {
            let format = media_url_https.pathExtension.isEmpty ? "jpg" : media_url_https.pathExtension
            let base = media_url_https.deletingPathExtension().absoluteString
            func sized(_ name: String) -> URL { URL(string: "\(base)?format=\(format)&name=\(name)")! }

            if let video_info {
                return Picture(
                    versions: versions(of: video_info),
                    seconds: video_info.duration_millis.map { $0 / 1000 },
                    thumbnail: sized("small"),
                    startsSelected: selected
                )
            }
            guard type == "photo" else { return nil }
            return Picture(
                candidates: [sized("orig"), sized("4096x4096"), sized("large")],
                thumbnail: sized("small"),
                pixelWidth: original_info?.width,
                pixelHeight: original_info?.height,
                startsSelected: selected
            )
        }

        /// The MP4 files, one for each quality. (The rest is for streaming.)
        private func versions(of info: VideoInfo) -> [Video.Version] {
            let files = info.variants
                .filter { $0.content_type == "video/mp4" }
                .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
            var versions: [Video.Version] = []
            for file in files {
                let size = Self.size(in: file.url) ?? original_info
                let version = Video.Version(url: file.url, width: size?.width, height: size?.height)
                if !versions.contains(where: { $0.quality == version.quality }) { versions.append(version) }
            }
            return versions
        }

        /// X puts the size in the address: https://video.twimg.com/…/vid/avc1/1280x720/name.mp4
        private static func size(in url: URL) -> Size? {
            for part in url.pathComponents {
                let sides = part.split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
                if sides.count == 2, let width = sides[0], let height = sides[1] {
                    return Size(width: width, height: height)
                }
            }
            return nil
        }
    }
}
