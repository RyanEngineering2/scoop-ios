import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Downloads the largest version of a picture and adds it to Photos, keeping the original file.
enum PictureSaver {
    enum SaveError: LocalizedError {
        case photosDenied
        case notAPicture
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .photosDenied:
                "Scoop isn't allowed to add to Photos. Turn it on in Settings › Privacy & Security › Photos › Scoop."
            case .notAPicture:
                "The site sent something that isn't a picture."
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
    static func download(_ candidates: [URL], page: URL?) async throws -> Download {
        var firstError: Error?
        for url in candidates {
            for attempt in 0..<2 {
                do {
                    return try await fetch(url, page: page)
                } catch {
                    try Task.checkCancellation()
                    firstError = firstError ?? error
                    guard attempt == 0, isTemporary(error) else { break }
                    try await Task.sleep(for: .seconds(1))
                }
            }
        }
        throw firstError ?? SaveError.notAPicture
    }

    private static func isTemporary(_ error: Error) -> Bool {
        if case SaveError.server(let code) = error { return code == 429 || code >= 500 }
        return error is URLError
    }

    private static func fetch(_ url: URL, page: URL?) async throws -> Download {
        let (temporary, response) = try await session.download(for: request(for: url, page: page))
        defer { try? FileManager.default.removeItem(at: temporary) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw SaveError.server(status) }

        // Trust the file itself, not its name, for what kind of picture it is.
        guard let source = CGImageSourceCreateWithURL(temporary as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 2, height > 2
        else { throw SaveError.notAPicture }

        let stem = url.deletingPathExtension().lastPathComponent
        let name = (stem.isEmpty || stem == "/" ? "Picture" : String(stem.prefix(80)))
            + "." + (type.preferredFilenameExtension ?? "jpg")
        let file = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString + "." + (type.preferredFilenameExtension ?? "jpg"))
        try FileManager.default.moveItem(at: temporary, to: file)
        return Download(file: file, type: type, width: width, height: height, name: name)
    }

    // MARK: - Photos

    /// Adds the file as it is. If Photos won't take that format, adds a converted copy instead.
    static func addToPhotos(_ download: Download) async throws {
        defer { try? FileManager.default.removeItem(at: download.file) }
        do {
            try await add(download.file, type: download.type, name: download.name)
        } catch {
            guard ![UTType.jpeg, .png, .heic, .gif].contains(download.type),
                  let converted = convert(download) else { throw error }
            defer { try? FileManager.default.removeItem(at: converted.file) }
            try await add(converted.file, type: converted.type, name: converted.name)
        }
    }

    private static func add(_ file: URL, type: UTType, name: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.uniformTypeIdentifier = type.identifier
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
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
