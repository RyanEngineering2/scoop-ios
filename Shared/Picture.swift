import Foundation

/// One picture or video that can be saved.
struct Picture: Identifiable, Hashable {
    /// Where to get it, best version first. Later ones are only used if earlier ones fail.
    var candidates: [URL]
    /// A small picture for the grid. Some videos don't have one.
    var thumbnail: URL?
    /// Size of the original, when the site says.
    var pixelWidth: Int?
    var pixelHeight: Int?
    var altText = ""
    /// Ticked when the grid opens.
    var startsSelected = true
    /// Only set for a video.
    var video: Video?
    /// Set for something that moves and is saved as a GIF: X's GIFs and pixiv's animations.
    /// The candidates are then what Safari saves instead, as it doesn't make GIFs.
    var animation: Animation?
    /// What to call the file in Files, without its ending, e.g. "1065692031626829824_1" for a post's
    /// first picture. Nil keeps the name in the site's address.
    var fileName: String?

    var id: URL { candidates[0] }
}

/// What there is to choose from for a video.
struct Video: Hashable {
    struct Version: Hashable {
        var url: URL
        var width: Int?
        var height: Int?

        /// What people call the quality: 720 for both 1280 × 720 and 720 × 1280.
        var quality: Int? {
            guard let width, let height else { return height }
            return min(width, height)
        }
    }

    /// Never empty, best first.
    var versions: [Version]
    var seconds: Double?

    /// The best version no larger than this quality, or else the smallest. Nil asks for the best of all.
    func version(upTo quality: Int?) -> Version {
        guard let quality else { return versions[0] }
        return versions.first { ($0.quality ?? 0) <= quality } ?? versions[versions.count - 1]
    }

    /// Where to get that version, followed by the others in case it fails: smaller ones first.
    func addresses(upTo quality: Int?) -> [URL] {
        let index = versions.firstIndex(of: version(upTo: quality)) ?? 0
        return versions[index...].map(\.url) + versions[..<index].reversed().map(\.url)
    }
}

extension Picture {
    /// A video, or nil if there's no file to save.
    init?(
        versions: [Video.Version], seconds: Double?, thumbnail: URL?, altText: String = "", startsSelected: Bool = true
    ) {
        let best = versions.sorted { ($0.quality ?? 0) > ($1.quality ?? 0) }
        guard let first = best.first else { return nil }
        self.init(
            candidates: best.map(\.url),
            thumbnail: thumbnail,
            pixelWidth: first.width,
            pixelHeight: first.height,
            altText: altText,
            startsSelected: startsSelected,
            video: Video(versions: best, seconds: seconds)
        )
    }
}

/// What was found at a link.
struct FoundPictures {
    var title: String
    var page: URL
    var pictures: [Picture]
    /// Something worth telling the person, e.g. that a video can't be saved.
    var note: String?
    /// These are exactly one post's pictures, not everything on a page, so it's safe to save them unasked.
    var isOnePost = false
    /// How many of the post's own pictures and videos the site didn't hand out.
    var leftOut = 0
    /// Who posted it, as the folder Files saves into is called: "@NASA", "花月 (pixiv)".
    var account: String?
}

extension Picture {
    /// Reads one entry of what collect.js returns.
    init?(collected: [String: Any]) {
        let thumbnail = (collected["thumb"] as? String).flatMap(URL.init(string:))
        let altText = collected["alt"] as? String ?? ""
        if let versions = collected["versions"] as? [[String: Any]] {
            self.init(
                versions: versions.compactMap(Video.Version.init(collected:)),
                seconds: (collected["seconds"] as? NSNumber)?.doubleValue,
                thumbnail: thumbnail,
                altText: altText
            )
            return
        }
        let candidates = (collected["candidates"] as? [String] ?? []).compactMap(URL.init(string:))
        guard let last = candidates.last else { return nil }
        self.init(candidates: candidates, thumbnail: thumbnail ?? last, altText: altText)
    }
}

extension Video.Version {
    init?(collected: [String: Any]) {
        guard let url = (collected["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.init(
            url: url,
            width: (collected["width"] as? NSNumber)?.intValue,
            height: (collected["height"] as? NSNumber)?.intValue
        )
    }
}

extension FoundPictures {
    /// Reads the whole of what collect.js returns.
    init?(collected: [String: Any]) {
        guard let page = (collected["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.page = page
        title = collected["title"] as? String ?? ""
        pictures = (collected["pictures"] as? [[String: Any]] ?? []).compactMap(Picture.init(collected:))
        if let count = (collected["videosLeftOut"] as? NSNumber)?.intValue, count > 0 {
            let videos = count == 1 ? "A video" : "\(count) videos"
            note = "\(videos) on this page can't be saved: the site doesn't offer a file that iPhones can keep."
        }
    }
}
