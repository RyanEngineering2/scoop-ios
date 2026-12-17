import Foundation
import JavaScriptCore

/// Looks up an X (Twitter) post from its link, using the same public address X's own
/// embedded posts use. No sign-in, so it only sees posts anyone can see.
///
/// Signed in, XPage.swift opens the post on X's own website instead, and `pictures(fromWebsite:)`
/// reads what that got.
enum XPost {
    enum LookupError: LocalizedError {
        case unavailable
        case videoUnavailable
        case noPictures
        /// Even with the person's sign-in.
        case stillUnavailable
        case signInExpired
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "X only shows this post to people who are signed in: it may be marked sensitive or come "
                    + "from a private account. Or it was deleted."
            case .videoUnavailable:
                "X doesn't hand out this post's video."
            case .noPictures:
                "This post has no pictures or videos."
            case .stillUnavailable:
                "X won't show this post, even with your sign-in. If it's marked sensitive, turn on "
                    + "Display media that may contain sensitive content in X's settings (Privacy and safety "
                    + "› Content you see). It may also be from a private account you don't follow, or deleted."
            case .signInExpired:
                "Your X sign-in in Scoop has run out. Sign in again."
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
        return try found(
            media: post.mediaDetails ?? [],
            quoted: post.quoted_tweet?.mediaDetails ?? [],
            user: post.user,
            id: id(in: page),
            page: page
        )
    }

    /// Reads a post the way X's own website gets it (see xpage.js), which is laid out differently.
    static func pictures(fromWebsite data: Data, id: String, page: URL) throws -> FoundPictures {
        guard let post = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              post["__typename"] as? String == "Tweet", post["rest_id"] as? String == id
        else { throw LookupError.unavailable }
        return try found(
            media: websiteMedia(of: post),
            quoted: websiteQuote(in: post).map(websiteMedia) ?? [],
            user: websiteUser(of: post),
            id: id,
            page: page
        )
    }

    /// One post from someone's profile, as X's website got it: its own pictures and videos, not
    /// those of a post it quotes. Nil if it isn't a post or has none.
    static func ownPictures(fromWebsite post: [String: Any]) -> (id: String, account: String?, pictures: [Picture])? {
        guard post["__typename"] as? String == "Tweet", let id = post["rest_id"] as? String else { return nil }
        let pictures = Self.own(websiteMedia(of: post), id: id)
        guard !pictures.isEmpty else { return nil }
        return (id, websiteUser(of: post).map { "@\($0.screen_name)" }, pictures)
    }

    private static func found(media: [Media], quoted: [Media], user: User?, id: String?, page: URL) throws -> FoundPictures {
        let own = Self.own(media, id: id)
        // What's in the post it quotes is offered too, but only ticked when that's all there is.
        let theirs = quoted.compactMap { $0.picture(selected: own.isEmpty) }
        let left = media.count - own.count

        let all = own + theirs
        guard !all.isEmpty else { throw left > 0 ? LookupError.videoUnavailable : LookupError.noPictures }
        return FoundPictures(
            title: user.map { "\($0.name) (@\($0.screen_name))" } ?? "X post",
            page: page,
            pictures: all,
            note: left > 0 ? "X doesn't hand out one of this post's videos." : nil,
            isOnePost: true,
            leftOut: left,
            account: user.map { "@\($0.screen_name)" }
        )
    }

    /// The post's own pictures and videos, named after the post in Files: 123_1, 123_2…
    private static func own(_ media: [Media], id: String?) -> [Picture] {
        media.enumerated().compactMap { index, item in
            var picture = item.picture(selected: true)
            picture?.fileName = id.map { "\($0)_\(index + 1)" }
            return picture
        }
    }

    /// The account's name if this is a link to someone's profile, e.g. https://x.com/NASA or
    /// https://x.com/NASA/media, and not to a post or one of X's own pages.
    static func profileHandle(in url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              ["x.com", "twitter.com"].contains(where: { host == $0 || host == "www." + $0 || host == "mobile." + $0 })
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let handle = parts.first, parts.count <= 2 else { return nil }
        if parts.count == 2, !profileTabs.contains(parts[1].lowercased()) { return nil }
        let isName = handle.count <= 15 && handle.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        guard isName, !xPages.contains(handle.lowercased()) else { return nil }
        return handle
    }

    private static let profileTabs: Set = ["media", "with_replies", "highlights", "articles", "reposts", "photo", "header_photo"]
    /// X's own pages, which look like profiles.
    private static let xPages: Set = [
        "home", "explore", "i", "search", "settings", "notifications", "messages", "compose", "hashtag", "login",
        "logout", "signup", "tos", "privacy", "intent", "share", "jobs", "download", "about", "account", "lists",
        "bookmarks", "communities", "premium", "jf", "grok", "topics", "following", "followers", "who_to_follow",
    ]

    // MARK: - X's website

    /// December 2026: the post's own "media_entities2". Before that: "legacy.extended_entities.media".
    /// Each entry is laid out as on the embed address.
    private static func websiteMedia(of post: [String: Any]) -> [Media] {
        let legacy = post["legacy"] as? [String: Any]
        let extended = legacy?["extended_entities"] as? [String: Any]
        // Whichever has something: a post can bring an empty "media_entities2".
        let entries = [post["media_entities2"] as? [Any], extended?["media"] as? [Any]]
            .compactMap { $0 }.first { !$0.isEmpty } ?? []
        return entries.compactMap { entry in
            guard JSONSerialization.isValidJSONObject(entry),
                  let data = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
            return try? JSONDecoder().decode(Media.self, from: data)
        }
    }

    /// "quoted_tweet_results" (December 2026) or "quoted_status_result" (before), each holding a post.
    private static func websiteQuote(in post: [String: Any]) -> [String: Any]? {
        for (key, value) in post where key.hasPrefix("quoted") {
            guard var quoted = (value as? [String: Any])?["result"] as? [String: Any] else { continue }
            if quoted["__typename"] as? String == "TweetWithVisibilityResults" {
                quoted = quoted["tweet"] as? [String: Any] ?? [:]
            }
            if !quoted.isEmpty { return quoted }
        }
        return nil
    }

    /// The name is in the user's "core" now, and was in its "legacy" before.
    private static func websiteUser(of post: [String: Any]) -> User? {
        let core = post["core"] as? [String: Any]
        let user = (core?["user_results"] as? [String: Any])?["result"] as? [String: Any]
        for part in ["core", "legacy"] {
            let names = user?[part] as? [String: Any]
            if let name = names?["name"] as? String, let handle = names?["screen_name"] as? String {
                return User(name: name, screen_name: handle)
            }
        }
        return nil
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
            /// Left out by the profile grid.
            var variants: [File]?
        }

        /// "photo", "video" or "animated_gif". The grid on a profile's Media tab leaves it out.
        var type: String?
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
                let versions = versions(of: video_info)
                // What X calls a GIF is a short, silent video, kept at video.twimg.com/tweet_video/.
                if type == "animated_gif" || versions.contains(where: { $0.url.path.hasPrefix("/tweet_video/") }),
                   let best = versions.first {
                    var picture = Picture(
                        candidates: [best.url],
                        thumbnail: sized("small"),
                        pixelWidth: best.width ?? original_info?.width,
                        pixelHeight: best.height ?? original_info?.height,
                        startsSelected: selected
                    )
                    picture.animation = Animation(source: .video(best.url))
                    return picture
                }
                // Nil if X left the files out, as the profile grid does: a still isn't the video.
                return Picture(
                    versions: versions,
                    seconds: video_info.duration_millis.map { $0 / 1000 },
                    thumbnail: sized("small"),
                    startsSelected: selected
                )
            }
            guard type == nil || type == "photo" else { return nil }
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
            let files = (info.variants ?? [])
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
