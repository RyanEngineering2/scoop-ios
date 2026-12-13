import SwiftUI

/// Finds the pictures at a link, keeps track of which are ticked, and saves them.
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

    /// Save an X post's ticked pictures as soon as they're found, without waiting for a tap on Save.
    @Published var savesStraightAway = UserDefaults.standard.bool(forKey: "savesStraightAway") {
        didSet { UserDefaults.standard.set(savesStraightAway, forKey: "savesStraightAway") }
    }

    /// Only the share button offers that. Its settings are its own: the app can't see or change them.
    private let offersStraightAway: Bool
    private var task: Task<Void, Never>?

    init(offersStraightAway: Bool = false) {
        self.offersStraightAway = offersStraightAway
    }

    var canSaveStraightAway: Bool { offersStraightAway && found?.isXPost == true }
    var pictures: [Picture] { found?.pictures ?? [] }
    var chosen: [Picture] { pictures.filter { selected.contains($0.id) } }
    var failedCount: Int {
        states.values.filter { if case .failed = $0 { true } else { false } }.count
    }
    var isSaving: Bool { if case .saving = phase { true } else { false } }

    func find(_ url: URL, onPage: FoundPictures? = nil) {
        task?.cancel()
        phase = .finding
        task = Task {
            do {
                let found = try await PictureFinder.find(url, onPage: onPage)
                guard !Task.isCancelled else { return }
                self.found = found
                selected = Set(found.pictures.filter(\.startsSelected).map(\.id))
                phase = .choosing
                if canSaveStraightAway && savesStraightAway { save() }
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func fail(_ message: String) {
        phase = .failed(message)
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
            var downloads: [Int: Task<PictureSaver.Download, Error>] = [:]
            defer { downloads.values.forEach { $0.cancel() } }
            var saved = 0
            for index in queue.indices {
                for next in index..<min(index + 3, queue.count) where downloads[next] == nil {
                    let candidates = queue[next].candidates
                    states[queue[next].id] = .saving
                    downloads[next] = Task { try await PictureSaver.download(candidates, page: page) }
                }
                let id = queue[index].id
                do {
                    let download = try await downloads[index]!.value
                    try await PictureSaver.addToPhotos(download)
                    states[id] = .saved(width: download.width, height: download.height)
                    saved += 1
                } catch {
                    states[id] = .failed(error.localizedDescription)
                }
                downloads[index] = nil
                if Task.isCancelled { return }
                phase = .saving(done: index + 1, total: queue.count)
            }
            phase = .finished(saved: saved)
        }
    }

    func cancel() {
        task?.cancel()
    }
}
