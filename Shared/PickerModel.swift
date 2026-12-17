import SwiftUI
import WebKit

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

    /// Where Save puts things. The app and the share button each remember their own choice.
    @Published var destination = Destination(rawValue: UserDefaults.standard.string(forKey: "destination") ?? "") ?? .photos {
        didSet {
            UserDefaults.standard.set(destination.rawValue, forKey: "destination")
            // What went to Photos can go to Files as well, and the other way round.
            guard !isSaving, destination != oldValue else { return }
            states = [:]
            if case .finished = phase { phase = .choosing }
        }
    }
    /// The folder in Files, once one was picked.
    @Published private(set) var folderName = FilesFolder.name
    /// Shows the folder picker.
    @Published var isPickingFolder = false
    /// A folder for each account in Files, or everything straight into the folder picked.
    @Published var foldersPerAccount = FilesFolder.perAccount {
        didSet { FilesFolder.perAccount = foldersPerAccount }
    }

    /// Set for a link to someone's profile, whose posts come a batch at a time.
    @Published private(set) var profile: ProfileReader?
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    /// Why the last batch didn't come.
    @Published private(set) var moreProblem: String?
    /// The site whose sign-in would show more of the profile.
    @Published private(set) var signInForMore: Site?

    /// Only the share button offers that. Its settings are its own: the app can't see or change them.
    private let offersStraightAway: Bool
    private var task: Task<Void, Never>?
    /// What was looked for last, to look again after signing in.
    private var lastFind: (url: URL, onPage: FoundPictures?)?
    private var downloads: [Int: Task<PictureSaver.Download, Error>] = [:]
    private var moreTask: Task<Void, Never>?
    /// Save as soon as the folder picker is done.
    private var savesAfterPicking = false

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

    /// The page X's profiles are read in, which has to sit in a window to keep loading.
    var hiddenPage: WKWebView? { profile?.hiddenPage }

    func find(_ url: URL, onPage: FoundPictures? = nil) {
        task?.cancel()
        stopProfile()
        lastFind = (url, onPage)
        signInSite = nil
        phase = .finding
        task = Task {
            do {
                var found: FoundPictures
                if let reader = Profiles.reader(for: url) {
                    found = try await firstBatch(of: reader, onPage: onPage)
                } else {
                    found = try await PictureFinder.find(url, onPage: onPage)
                }
                guard !Task.isCancelled else { return }
                found.pictures = Self.unique(found.pictures)
                self.found = found
                selected = Set(found.pictures.filter(\.startsSelected).map(\.id))
                afterBatch()
                phase = .choosing
                if canSaveStraightAway && savesStraightAway { save() }
                await findFileSizes()
            } catch {
                guard !Task.isCancelled else { return }
                stopProfile()
                signInSite = Self.siteToSignIn(after: error)
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Profiles

    private func firstBatch(of reader: ProfileReader, onPage: FoundPictures?) async throws -> FoundPictures {
        // Set first, so that the grid puts X's page in a window while it loads.
        profile = reader
        do {
            let pictures = try await reader.next()
            return FoundPictures(
                title: reader.account, page: reader.page, pictures: pictures, note: reader.note, account: reader.account)
        } catch {
            // Safari may be signed in and showing the profile.
            guard let onPage, !onPage.pictures.isEmpty else { throw error }
            stopProfile()
            return onPage
        }
    }

    /// The next batch of the profile's posts.
    func loadMore() {
        guard let profile, canLoadMore, !isLoadingMore, !isSaving else { return }
        isLoadingMore = true
        moreProblem = nil
        moreTask = Task {
            do {
                let more = try await profile.next()
                guard !Task.isCancelled else { return }
                let known = Set(pictures.map(\.id))
                let new = Self.unique(more).filter { !known.contains($0.id) }
                found?.pictures += new
                selected.formUnion(new.filter(\.startsSelected).map(\.id))
                if case .finished = phase { phase = .choosing }
            } catch {
                guard !Task.isCancelled else { return }
                moreProblem = error.localizedDescription
                if Self.siteToSignIn(after: error) == .x { signInForMore = .x }
            }
            isLoadingMore = false
            afterBatch()
            await findFileSizes()
        }
    }

    private func afterBatch() {
        guard let profile else { return }
        canLoadMore = profile.hasMore
        found?.note = profile.note
        found?.account = profile.account
        signInForMore = signInForMore ?? profile.wantsSignIn.flatMap { signedIn.contains($0) ? nil : $0 }
    }

    private func stopProfile() {
        moreTask?.cancel()
        profile?.stop()
        profile = nil
        isLoadingMore = false
        canLoadMore = false
        moreProblem = nil
        signInForMore = nil
    }

    /// Once each, in order: the same picture can be in two posts.
    private static func unique(_ pictures: [Picture]) -> [Picture] {
        var seen = Set<Picture.ID>()
        return pictures.filter { seen.insert($0.id).inserted }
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
        case Profiles.ProfileError.nothing(_, let site):
            site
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
        let addresses = pictures.compactMap(\.video).flatMap { $0.versions.map(\.url) }
            .filter { fileSizes[$0] == nil }.prefix(24)
        await withTaskGroup(of: (URL, Int?).self) { group in
            for address in addresses {
                group.addTask { (address, await PictureSaver.size(of: address, page: page)) }
            }
            for await (address, size) in group { fileSizes[address] = size }
        }
    }

    // MARK: - Files

    /// After the folder picker: remember the folder, and save if that's what it was opened for.
    func useFolder(_ folder: URL) {
        do {
            try FilesFolder.keep(folder)
            folderName = FilesFolder.name
            problem = nil
            if savesAfterPicking {
                savesAfterPicking = false
                save()
            }
        } catch {
            savesAfterPicking = false
            problem = "Scoop can't use that folder. \(error.localizedDescription)"
        }
    }

    func changeFolder() {
        savesAfterPicking = false
        isPickingFolder = true
    }

    func folderPickerClosed() {
        savesAfterPicking = false
    }

    /// The folder for pages that aren't anyone's post: the site's name.
    private static func siteFolder(for page: URL) -> String? {
        guard var host = page.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    // MARK: - Saving

    /// Saves what's ticked, in order, so the pictures sit together in Photos the way they were posted.
    func save() {
        guard !isSaving, let page = found?.page else { return }
        if destination == .files && !FilesFolder.isChosen {
            savesAfterPicking = true
            if let folder = FilesFolder.pickedInTests { useFolder(folder) } else { isPickingFolder = true }
            return
        }
        let queue = chosen.filter { picture in
            if case .saved = states[picture.id] { false } else { true }
        }
        guard !queue.isEmpty else { return }
        problem = nil
        phase = .saving(done: 0, total: queue.count)
        let destination = self.destination
        let account = foldersPerAccount ? found?.account ?? Self.siteFolder(for: page) : nil

        task = Task {
            var folder: OpenFolder?
            do {
                switch destination {
                case .photos: try await PictureSaver.askForPhotos()
                case .files: folder = try FilesFolder.open()
                }
            } catch {
                problem = error.localizedDescription
                if case FilesFolder.FolderError.gone = error {
                    FilesFolder.forget()
                    folderName = nil
                }
                phase = .choosing
                return
            }

            // Download up to three at a time, but add them one by one in order.
            defer {
                folder?.close()
                cancelDownloads()
            }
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
                    if let folder {
                        let name = queue[index].fileName
                        // Copying a long video takes a moment: not on the main thread.
                        _ = try await Task.detached { try folder.add(download, account: account, name: name) }.value
                    } else {
                        try await PictureSaver.addToPhotos(download)
                    }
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
        if let animation = picture.animation {
            let id = picture.id
            progress[id] = 0
            return Task {
                try await PictureSaver.gif(animation, page: page) { [weak self] fraction in
                    Task { @MainActor [weak self] in self?.report(fraction, for: id) }
                }
            }
        }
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
        stopProfile()
    }
}
