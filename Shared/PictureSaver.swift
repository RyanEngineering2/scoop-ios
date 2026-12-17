import AVFoundation
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Downloads a picture or video and adds it to Photos, keeping the original file.
enum PictureSaver {
    enum SaveError: LocalizedError {
        case photosDenied
        case notAPicture
        case notAVideo
        case videoRefused
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .photosDenied:
                "Scoop isn't allowed to add to Photos. Turn it on in Settings › Privacy & Security › Photos › Scoop."
            case .notAPicture:
                "The site sent something that isn't a picture."
            case .notAVideo:
                "The site sent a kind of video that iPhones can't save."
            case .videoRefused:
                "Photos didn't accept this video."
            case .server(let code):
                "The site refused the download (error \(code))."
            }
        }
    }

    struct Download {
        var file: URL
        var type: UTType
        var width: Int
        var height: Int
        var name: String
        var isVideo = false
    }

    static func askForPhotos() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.photosDenied }
    }

    // MARK: - Downloading

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Image sites often refuse requests that don't look like a browser on the page the picture is from.
    static func request(for url: URL, page: URL?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        if let page, let scheme = page.scheme, let host = page.host {
            request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
        }
        return request
    }

    /// Tries each candidate in order. A hiccup (timeout, busy server) gets a second try first,
    /// so one bad moment doesn't quietly give you a smaller version.
    ///
    /// - Parameter progress: called with how much of the current file has arrived, from 0 to 1.
    static func download(
        _ candidates: [URL], page: URL?, isVideo: Bool = false, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Download {
        var firstError: Error?
        for url in candidates {
            for attempt in 0..<2 {
                do {
                    return try await fetch(url, page: page, isVideo: isVideo, progress: progress)
                } catch {
                    try Task.checkCancellation()
                    firstError = firstError ?? error
                    guard attempt == 0, isTemporary(error) else { break }
                    try await Task.sleep(for: .seconds(1))
                }
            }
        }
        throw firstError ?? (isVideo ? SaveError.notAVideo : SaveError.notAPicture)
    }

    /// Downloads something that moves and makes a GIF of it: X's GIFs come as short videos, pixiv's
    /// animations as a zip of frames.
    static func gif(
        _ animation: Animation, page: URL?, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Download {
        // Half the bar for downloading, half for making the GIF.
        let downloading: (@Sendable (Double) -> Void)? = progress.map { report in { report($0 / 2) } }
        let making: (@Sendable (Double) -> Void)? = progress.map { report in { report(0.5 + $0 / 2) } }
        let made: (file: URL, width: Int, height: Int)
        let address: URL
        switch animation.source {
        case .video(let url):
            address = url
            let video = try await download([url], page: page, isVideo: true, progress: downloading)
            defer { try? FileManager.default.removeItem(at: video.file) }
            made = try await GIFMaker.gif(fromVideo: video.file, progress: making)
        case .frames(let zip, let files, let delays):
            address = zip
            let file = try await downloadFile(zip, page: page, progress: downloading)
            defer { try? FileManager.default.removeItem(at: file) }
            made = try await GIFMaker.gif(fromZip: file, files: files, delays: delays, progress: making)
        }
        return Download(
            file: made.file, type: .gif, width: made.width, height: made.height,
            name: name(for: address, fallback: "Animation", fileExtension: "gif"))
    }

    /// Downloads a file as it is, such as a zip.
    private static func downloadFile(
        _ url: URL, page: URL?, progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        var firstError: Error?
        for attempt in 0..<2 {
            do {
                let (temporary, response) = try await session.download(
                    for: request(for: url, page: page), delegate: progress.map { ProgressWatcher($0) })
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    try? FileManager.default.removeItem(at: temporary)
                    throw SaveError.server(status)
                }
                return try keep(temporary, as: url.pathExtension.isEmpty ? "data" : url.pathExtension)
            } catch {
                try Task.checkCancellation()
                firstError = firstError ?? error
                guard attempt == 0, isTemporary(error) else { break }
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw firstError ?? SaveError.server(0)
    }

    private static func isTemporary(_ error: Error) -> Bool {
        if case SaveError.server(let code) = error { return code == 429 || code >= 500 }
        return error is URLError
    }

    /// How large a file is, if the site says.
    static func size(of url: URL, page: URL?) async -> Int? {
        var question = request(for: url, page: page)
        question.httpMethod = "HEAD"
        guard let (_, response) = try? await session.data(for: question),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength > 0 else { return nil }
        return Int(response.expectedContentLength)
    }

    /// Passes on how far a download is. URLSession's async calls only offer that through the task itself.
    private final class ProgressWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(_ report: @escaping @Sendable (Double) -> Void) {
            self.report = report
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let report = self.report
            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                report(progress.fractionCompleted)
            }
        }
    }

    private static func fetch(
        _ url: URL, page: URL?, isVideo: Bool, progress: (@Sendable (Double) -> Void)?
    ) async throws -> Download {
        let (temporary, response) = try await session.download(
            for: request(for: url, page: page), delegate: progress.map { ProgressWatcher($0) })
        defer { try? FileManager.default.removeItem(at: temporary) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw SaveError.server(status) }
        if isVideo { return try await readVideo(temporary, from: url, mimeType: response.mimeType) }

        // Trust the file itself, not its name, for what kind of picture it is.
        guard let source = CGImageSourceCreateWithURL(temporary as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 2, height > 2
        else { throw SaveError.notAPicture }

        // "jpg", which is what people know, not "jpeg".
        let fileExtension = type.conforms(to: .jpeg) ? "jpg" : type.preferredFilenameExtension ?? "jpg"
        let file = try keep(temporary, as: fileExtension)
        return Download(
            file: file, type: type, width: width, height: height,
            name: name(for: url, fallback: "Picture", fileExtension: fileExtension))
    }

    private static func readVideo(_ temporary: URL, from url: URL, mimeType: String?) async throws -> Download {
        // Going by the site's own description first; many video addresses don't end in .mp4.
        let type = [mimeType.flatMap { UTType(mimeType: $0) }, UTType(filenameExtension: url.pathExtension)]
            .compactMap { $0 }
            .first { $0.conforms(to: .movie) } ?? .mpeg4Movie
        let fileExtension = type.preferredFilenameExtension ?? "mp4"
        // AVFoundation needs the right ending to open a file.
        let file = try keep(temporary, as: fileExtension)
        do {
            guard let track = try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first else {
                throw SaveError.notAVideo
            }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: size).applying(transform)  // phones store portrait video on its side
            return Download(
                file: file, type: type, width: Int(shown.width.rounded()), height: Int(shown.height.rounded()),
                name: name(for: url, fallback: "Video", fileExtension: fileExtension), isVideo: true)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw SaveError.notAVideo
        }
    }

    /// Moves a finished download out of the way of the system's own clean-up.
    private static func keep(_ temporary: URL, as fileExtension: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + fileExtension)
        try FileManager.default.moveItem(at: temporary, to: file)
        return file
    }

    private static func name(for url: URL, fallback: String, fileExtension: String) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        return (stem.isEmpty || stem == "/" ? fallback : String(stem.prefix(80))) + "." + fileExtension
    }

    // MARK: - Photos

    /// Adds the file as it is. If Photos won't take that format, adds a converted copy instead.
    static func addToPhotos(_ download: Download) async throws {
        defer { try? FileManager.default.removeItem(at: download.file) }
        do {
            try await add(download.file, type: download.type, name: download.name, isVideo: download.isVideo)
        } catch {
            if download.isVideo { throw SaveError.videoRefused }
            guard ![UTType.jpeg, .png, .heic, .gif].contains(download.type),
                  let converted = convert(download) else { throw error }
            defer { try? FileManager.default.removeItem(at: converted.file) }
            try await add(converted.file, type: converted.type, name: converted.name, isVideo: false)
        }
    }

    private static func add(_ file: URL, type: UTType, name: String, isVideo: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.uniformTypeIdentifier = type.identifier
            // Saves needing twice the space for a long video.
            options.shouldMoveFile = isVideo
            PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: file, options: options)
        }
    }

    private static func convert(_ download: Download) -> Download? {
        guard let source = CGImageSourceCreateWithURL(download.file as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false
        let type: UTType = hasAlpha ? .png : .jpeg
        let fileExtension = hasAlpha ? "png" : "jpg"
        let file = download.file.deletingPathExtension().appendingPathExtension("converted." + fileExtension)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary
        CGImageDestinationAddImageFromSource(destination, source, 0, options)
        guard CGImageDestinationFinalize(destination) else { return nil }

        var converted = download
        converted.file = file
        converted.type = type
        converted.name = (download.name as NSString).deletingPathExtension + "." + fileExtension
        return converted
    }
}
