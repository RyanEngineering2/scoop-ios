import Foundation

/// One picture that can be saved.
struct Picture: Identifiable, Hashable {
    /// Where to get it, best version first. Later ones are only used if earlier ones fail.
    var candidates: [URL]
    /// A small version for the grid.
    var thumbnail: URL
    /// Size of the original, when the site says.
    var pixelWidth: Int?
    var pixelHeight: Int?
    var altText = ""
    /// Ticked when the grid opens.
    var startsSelected = true

    var id: URL { candidates[0] }
}

/// What was found at a link.
struct FoundPictures {
    var title: String
    var page: URL
    var pictures: [Picture]
    /// Something worth telling the person, e.g. that a video was left out.
    var note: String?
    /// These are exactly one post's pictures, not everything on a page, so it's safe to save them unasked.
    var isOnePost = false
}

extension Picture {
    /// Reads one entry of what collect.js returns.
    init?(collected: [String: Any]) {
        let candidates = (collected["candidates"] as? [String] ?? []).compactMap(URL.init(string:))
        guard let last = candidates.last else { return nil }
        self.candidates = candidates
        thumbnail = (collected["thumb"] as? String).flatMap(URL.init(string:)) ?? last
        altText = collected["alt"] as? String ?? ""
    }
}

extension FoundPictures {
    /// Reads the whole of what collect.js returns.
    init?(collected: [String: Any]) {
        guard let page = (collected["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.page = page
        title = collected["title"] as? String ?? ""
        pictures = (collected["pictures"] as? [[String: Any]] ?? []).compactMap(Picture.init(collected:))
    }
}
