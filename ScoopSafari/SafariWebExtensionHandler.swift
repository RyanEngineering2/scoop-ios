import Foundation
import Photos
import SafariServices

/// Receives one picture at a time from background.js, downloads it and adds it to Photos.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        Task {
            let answer = await Self.answer(to: message ?? [:])
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: answer]
            context.completeRequest(returningItems: [response])
        }
    }

    /// Codes the sheet in content.js understands: "photos" (no permission) and "download".
    private static func answer(to message: [String: Any]) async -> [String: Any] {
        let candidates = (message["candidates"] as? [String] ?? [])
            .compactMap(URL.init(string:))
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        guard message["type"] as? String == "save", !candidates.isEmpty else {
            return ["code": "download", "error": "There was nothing to download."]
        }

        do {
            try await PictureSaver.askForPhotos()
            let page = (message["page"] as? String).flatMap(URL.init(string:))
            let download = try await PictureSaver.download(candidates, page: page)
            try await PictureSaver.addToPhotos(download)
            return ["ok": true, "width": download.width, "height": download.height]
        } catch PictureSaver.SaveError.photosDenied {
            return ["code": "photos", "error": PictureSaver.SaveError.photosDenied.localizedDescription]
        } catch {
            return ["code": "download", "error": error.localizedDescription]
        }
    }
}
