import Foundation

/// Where saving goes: Photos, or a folder in Files.
enum Destination: String {
    case photos
    case files
}

/// The folder in Files that the person picked once. Scoop keeps a bookmark to it, the iOS way of
/// remembering a folder it was given, and puts each account's files in a folder of their own there.
///
/// The app and the share button each remember their own folder: they can't see each other's settings.
enum FilesFolder {
    enum FolderError: LocalizedError {
        case gone

        var errorDescription: String? {
            "Scoop can't reach the folder it saved to before. Pick a folder again."
        }
    }

    private static let key = "filesFolder"

    /// For the simulator tests: the app's own Documents, which the Files app shows as On My iPhone › Scoop.
    private static var usesDocuments: Bool { UserDefaults.standard.bool(forKey: "ScoopFilesInDocuments") }
    private static var documents: URL { URL.documentsDirectory }

    /// For the simulator tests, which can't reach into Apple's folder picker: a folder in the app's
    /// Documents, as if picked there.
    static var pickedInTests: URL? {
        guard UserDefaults.standard.bool(forKey: "ScoopPicksFolder") else { return nil }
        let folder = documents.appending(path: "Picked", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Whether each account's files go into a folder of their own inside the one picked. On unless
    /// turned off.
    static var perAccount: Bool {
        get { UserDefaults.standard.object(forKey: "filesFolderPerAccount") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "filesFolderPerAccount") }
    }

    static var isChosen: Bool { usesDocuments || UserDefaults.standard.data(forKey: key) != nil }

    /// The folder's name, to show next to the Save button.
    static var name: String? {
        if usesDocuments { return "Scoop" }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale) else { return nil }
        return FileManager.default.displayName(atPath: url.path)
    }

    /// Remembers the folder the person just picked.
    static func keep(_ folder: URL) throws {
        let isAllowed = folder.startAccessingSecurityScopedResource()
        defer { if isAllowed { folder.stopAccessingSecurityScopedResource() } }
        let data = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: key)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Opens the folder for one round of saving. Close it when done.
    static func open() throws -> OpenFolder {
        if usesDocuments { return OpenFolder(url: documents, isAllowed: false) }
        guard let data = UserDefaults.standard.data(forKey: key) else { throw FolderError.gone }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale) else {
            throw FolderError.gone
        }
        let isAllowed = url.startAccessingSecurityScopedResource()
        if isStale, let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: key)
        }
        return OpenFolder(url: url, isAllowed: isAllowed)
    }

    // MARK: - Names

    /// A name that's safe as a file or folder name: no slashes or colons, not hidden, not too long.
    static func safeName(_ name: String) -> String {
        var safe = String(name.map { "/:\\\n\r\t".contains($0) ? "-" : $0 })
        safe = safe.trimmingCharacters(in: .whitespaces)
        while safe.hasPrefix(".") { safe.removeFirst() }
        safe = String(safe.prefix(100)).trimmingCharacters(in: .whitespaces)
        return safe.isEmpty ? "Scoop" : safe
    }

    /// "name.jpg", or "name 2.jpg" if that's taken, and so on.
    static func freeName(_ stem: String, _ fileExtension: String, in folder: URL, taken: (URL) -> Bool) -> URL {
        func file(_ number: Int) -> URL {
            let name = number == 1 ? stem : "\(stem) \(number)"
            return folder.appending(path: fileExtension.isEmpty ? name : "\(name).\(fileExtension)")
        }
        var number = 1
        while taken(file(number)) { number += 1 }
        return file(number)
    }
}

/// A folder that's open for saving.
struct OpenFolder {
    var url: URL
    /// Whether iOS let Scoop in with the bookmark, which has to be undone at the end.
    var isAllowed = false

    func close() {
        if isAllowed { url.stopAccessingSecurityScopedResource() }
    }

    /// Puts a download in the account's folder, under the name the site gave it unless `name` says
    /// otherwise. If the same file is already there, from an earlier save, it isn't added twice.
    @discardableResult
    func add(_ download: PictureSaver.Download, account: String?, name: String?) throws -> URL {
        defer { try? FileManager.default.removeItem(at: download.file) }
        let place = account.map { url.appending(path: FilesFolder.safeName($0), directoryHint: .isDirectory) } ?? url
        let fileExtension = download.file.pathExtension
        let stem = FilesFolder.safeName(name ?? (download.name as NSString).deletingPathExtension)
        let size = Self.size(of: download.file)

        var result: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        var coordinationError: NSError?
        // Files on iCloud Drive and other places may be in use elsewhere; this waits for its turn.
        NSFileCoordinator().coordinate(writingItemAt: place, options: [], error: &coordinationError) { folder in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let same = folder.appending(path: fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)")
                if let size, Self.size(of: same) == size {
                    result = .success(same)
                    return
                }
                let target = FilesFolder.freeName(stem, fileExtension, in: folder) {
                    FileManager.default.fileExists(atPath: $0.path)
                }
                try FileManager.default.copyItem(at: download.file, to: target)
                result = .success(target)
            } catch {
                result = .failure(error)
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func size(of file: URL) -> Int? {
        (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }
}
