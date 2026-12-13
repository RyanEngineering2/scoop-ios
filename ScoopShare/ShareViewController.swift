import SwiftUI
import UniformTypeIdentifiers

/// What opens when you pick Scoop in the share sheet.
final class ShareViewController: UIViewController {
    private let model = PickerModel(offersStraightAway: true)

    override func viewDidLoad() {
        super.viewDidLoad()
        let picker = UIHostingController(rootView: PickerView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(picker)
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)

        Task { await start() }
    }

    private func start() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        // Safari: collect.js has already looked through the page you were on.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier)
            if let results = item as? [String: Any],
               let collected = results[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
               let onPage = FoundPictures(collected: collected) {
                return model.find(onPage.page, onPage: onPage)
            }
        }

        // Other apps: a link, or some text with a link in it.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               !url.isFileURL {
                return model.find(url)
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
               let url = PictureFinder.firstLink(in: text) {
                return model.find(url)
            }
        }
        if let text = items.lazy.compactMap({ $0.attributedContentText?.string }).first,
           let url = PictureFinder.firstLink(in: text) {
            return model.find(url)
        }

        model.fail("This app didn't share a web link. Try Copy Link, then paste it into Scoop.")
    }
}
