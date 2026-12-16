import SwiftUI

/// Finds the pictures and videos at a link, keeps track of which are ticked, and saves them.
@MainActor
final class PickerModel: ObservableObject {
    enum Phase: Equatable {
        case finding
        case failed(String)
        case choosing
        case saving(done: Int, total: Int)
        case finished(saved: Int)
    }

    enum SaveState: Equatable {
        case saving
        /// The real size of the file that went into Photos.
        case saved(width: Int, height: Int)
        case failed(String)
    }

    @Published private(set) var phase = Phase.finding
    @Published private(set) var found: FoundPictures?
    @Published private(set) var states: [Picture.ID: SaveState] = [:]
    @Published private(set) var selected: Set<Picture.ID> = []
    /// Set when Photos access is off, which no amount of retrying fixes.
    @Published private(set) var problem: String?
    /// With a failure: the site whose sign-in might show what didn't load.
    @Published private(set) var signInSite: Site?
    /// The sites this part of Scoop is signed in to (see SignIn.swift).
    @Published private(set) var signedIn = Set(Site.allCases.filter(SignIns.isSignedIn))

    /// Save a post's ticked pictures as soon as they're found, without waiting for a tap on Save.
    @Published var savesStraightAway = UserDefaults.standard.bool(forKey: "savesStraightAway") {
        didSet { UserDefaults.standard.set(savesStraightAway, forKey: "savesStraightAway") }
    }

    /// Videos are saved at the best quality up to this one, e.g. 720. Nil means the best there is.
    @Published private(set) var videoQuality: Int? = UserDefaults.standard.object(forKey: "videoQuality") as? Int
    /// How large each version of each video is, as far as the site says.
    @Published private(set) var fileSizes: [URL: Int] = [:]
    /// How much of each video has arrived, from 0 to 1.
    @Published private(set) var progress: [Picture.ID: Double] = [:]

    /// Only the share button offers that. Its settings are its own: the app can't see or change them.
    private let offersStraightAway: Bool
    private var task: Task<Void, Never>?
    /// What was looked for last, to look again after signing in.
    private var lastFind: (url: URL, onPage: FoundPictures?)?
    private var downloads: [Int: Task<PictureSaver.Download, Error>] = [:]

    init(offersStraightAway: Bool = false) {
        self.offersStraightAway = offersStraightAway
    }

    var canSaveStraightAway: Bool { offersStraightAway && found?.isOnePost == true }
    var pictures: [Picture] { found?.pictures ?? [] }
    var chosen: [Picture] { pictures.filter { selected.contains($0.id) } }
    var failedCount: Int {
        states.values.filter { if case .failed = $0 { true } else { false } }.count
    }
    var isSaving: Bool { if case .saving = phase { true } else { false } }

    func find(_ url: URL, onPage: FoundPictures? = nil) {
        task?.cancel()
        lastFind = (url, onPage)
        signInSite = nil
        phase = .finding
        task = Task {
            do {
                let found = try await PictureFinder.find(url, onPage: onPage)
                guard !Task.isCancelled else { return }
                self.found = found
                selected = Set(found.pictures.filter(\.startsSelected).map(\.id))
                phase = .choosing
                if canSaveStraightAway && savesStraightAway { save() }
                await findFileSizes()
            } catch {
                guard !Task.isCancelled else { return }
                signInSite = Self.siteToSignIn(after: error)
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func fail(_ message: String) {
        phase = .failed(message)
    }

    // MARK: - Signing in

    /// The failures that a sign-in, or another account, might get past.
    private static func siteToSignIn(after error: Error) -> Site? {
        switch error {
        case XPost.LookupError.unavailable, XPost.LookupError.videoUnavailable,
             XPost.LookupError.stillUnavailable, XPost.LookupError.signInExpired:
            .x
        case PixivWork.LookupError.unavailable, PixivWork.LookupError.stillUnavailable:
            .pixiv
        default:
            nil
        }
    }

    /// After the sign-in sheet closed with a sign-in: look again.
    func didSignIn(to site: Site) {
        signedIn.insert(site)
        if let lastFind { find(lastFind.url, onPage: lastFind.onPage) }
    }

    func signOut(of site: Site) {
        SignIns.signOut(of: site)
        signedIn.remove(site)
    }

    func toggle(_ picture: Picture) {
        guard !isSaving else { return }
        if selected.remove(picture.id) == nil { selected.insert(picture.id) }
        phase = .choosing
    }

    func selectAll(_ all: Bool) {
        guard !isSaving else { return }
        selected = all ? Set(pictures.map(\.id)) : []
        phase = .choosing
    }

    // MARK: - Video quality

    /// The qualities the ticked videos come in, best first. Empty when there's nothing to choose.
    var qualities: [Int] {
        let all = Set(chosen.compactMap(\.video).flatMap { $0.versions.compactMap(\.quality) })
        return all.count > 1 ? all.sorted(by: >) : []
    }

    /// What the menu lists: nil for the best, then each smaller one.
    var qualityChoices: [Int?] {
        [nil] + qualities.dropFirst().map { Optional($0) }
    }

    /// The one of `qualities` in use. Nil for the best, so that it's also the best for the next video.
    var chosenQuality: Int? {
        guard let videoQuality, let best = qualities.first, videoQuality < best else { return nil }
        return qualities.first { $0 <= videoQuality } ?? qualities.last
    }

    func choose(quality: Int?) {
        guard !isSaving, quality != videoQuality else { return }
        videoQuality = quality
        UserDefaults.standard.set(quality, forKey: "videoQuality")
        // A video that was saved at another quality can be saved again at this one.
        for picture in pictures where picture.video != nil { states[picture.id] = nil }
        phase = .choosing
    }

    /// The version of a video that would be saved now.
    func version(of video: Video) -> Video.Version {
        video.version(upTo: videoQuality)
    }

    /// The size of all ticked videos together at a quality, or nil if a site didn't say.
    func fileSize(at quality: Int?) -> Int? {
        let sizes = chosen.compactMap(\.video).map { fileSizes[$0.version(upTo: quality).url] }
        return sizes.contains(nil) ? nil : sizes.compactMap { $0 }.reduce(0, +)
    }

    private func findFileSizes() async {
        let page = found?.page
        let addresses = pictures.compactMap(\.video).flatMap { $0.versions.map(\.url) }.prefix(24)
        await withTaskGroup(of: (URL, Int?).self) { group in
            for address in addresses {
                group.addTask { (address, await PictureSaver.size(of: address, page: page)) }
            }
            for await (address, size) in group { fileSizes[address] = size }
        }
    }

    // MARK: - Saving

    /// Saves what's ticked, in order, so the pictures sit together in Photos the way they were posted.
    func save() {
        guard !isSaving, let page = found?.page else { return }
        let queue = chosen.filter { picture in
            if case .saved = states[picture.id] { false } else { true }
        }
        guard !queue.isEmpty else { return }
        problem = nil
        phase = .saving(done: 0, total: queue.count)

        task = Task {
            do {
                try await PictureSaver.askForPhotos()
            } catch {
                problem = error.localizedDescription
                phase = .choosing
                return
            }

            // Download up to three at a time, but add them to Photos one by one in order.
            defer { cancelDownloads() }
            var saved = 0
            for index in queue.indices {
                for next in index..<min(index + 3, queue.count) where downloads[next] == nil {
                    states[queue[next].id] = .saving
                    downloads[next] = download(queue[next], page: page)
                }
                let id = queue[index].id
                do {
                    let download = try await downloads[index]!.value
                    try Task.checkCancellation()
                    try await PictureSaver.addToPhotos(download)
                    states[id] = .saved(width: download.width, height: download.height)
                    saved += 1
                } catch {
                    states[id] = .failed(error.localizedDescription)
                }
                downloads[index] = nil
                progress[id] = nil
                if Task.isCancelled { return }
                phase = .saving(done: index + 1, total: queue.count)
            }
            phase = .finished(saved: saved)
        }
    }

    private func download(_ picture: Picture, page: URL) -> Task<PictureSaver.Download, Error> {
        guard let video = picture.video else {
            return Task { try await PictureSaver.download(picture.candidates, page: page) }
        }
        let id = picture.id
        let addresses = video.addresses(upTo: videoQuality)
        progress[id] = 0
        return Task {
            try await PictureSaver.download(addresses, page: page, isVideo: true) { [weak self] fraction in
                Task { @MainActor [weak self] in self?.report(fraction, for: id) }
            }
        }
    }

    /// Progress comes in many times a second; only whole percents are worth redrawing for.
    private func report(_ fraction: Double, for id: Picture.ID) {
        guard let shown = progress[id], Int(shown * 100) != Int(fraction * 100) else { return }
        progress[id] = fraction
    }

    private func cancelDownloads() {
        downloads.values.forEach { $0.cancel() }
        downloads = [:]
    }

    func cancel() {
        task?.cancel()
        cancelDownloads()
    }
}
