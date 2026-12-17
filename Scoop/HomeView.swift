import Photos
import SwiftUI

struct HomeView: View {
    private struct Link: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var opened: Link?
    @State private var linkProblem: String?
    @State private var photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)

    var body: some View {
        NavigationStack {
            Form {
                linkSection
                photosSection
                shareSection
                safariSection
            }
            .navigationTitle("Scoop")
        }
        .sheet(item: $opened) { link in
            LinkPicker(url: link.url)
        }
        .onOpenURL(perform: handle)
        .onChange(of: scenePhase) {
            photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        }
    }

    // MARK: - Sections

    private var linkSection: some View {
        Section {
            TextField("Link to a post, page or profile", text: $text)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { open(text) }
                .accessibilityIdentifier("link")
            HStack {
                PasteButton(payloadType: String.self) { strings in
                    guard let pasted = strings.first else { return }
                    Task { @MainActor in
                        text = pasted
                        open(pasted)
                    }
                }
                Spacer()
                Button("Find Pictures") { open(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } footer: {
            if let linkProblem {
                Text(linkProblem).foregroundStyle(.red)
            } else {
                Text("Pictures are saved at the largest size the site has. For videos you can pick the quality. "
                    + "A link to an X account or pixiv artist lists all their posts.")
            }
        }
    }

    private var photosSection: some View {
        Section("1. Allow saving to Photos") {
            switch photos {
            case .authorized, .limited:
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .notDetermined:
                Button("Allow…", action: allowPhotos)
            default:
                Button("Turn On in Settings") {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
            }
        }
    }

    private var shareSection: some View {
        Section("2. Use the share button") {
            step("square.and.arrow.up", "In X, pixiv or another app, tap Share on a post, then pick Scoop.")
            step("ellipsis", "Scoop not in the row? Swipe to the end, tap More, then add it.")
            step("bolt", "To skip tapping Save in X and pixiv, turn on Save posts straight away when Scoop opens from the share button.")
            step("person.crop.circle", "Posts marked sensitive or R-18 need an account: Scoop offers to sign in to X or pixiv the first time.")
            step("person.2", "Share someone's profile to get all their posts, newest first. X profiles need the X sign-in.")
            step("folder", "To keep them in Files instead of Photos, pick Files above the Save button. Each account gets a folder of its own.")
        }
    }

    private var safariSection: some View {
        Section {
            step("gearshape", "Open Settings › Apps › Safari › Extensions › Scoop.")
            step("switch.2", "Turn on Allow Extension, then set All Websites to Allow.")
            step("hand.tap", "In Safari, hold a picture or video to see everything in the post.")
        } header: {
            Text("3. Turn on hold-tap in Safari")
        } footer: {
            Text("This replaces Safari's own menu for holding a picture. "
                + "You can switch it off for a site from the extension button in Safari's address bar.")
        }
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
    }

    // MARK: - Actions

    private func open(_ text: String) {
        guard let url = PictureFinder.firstLink(in: text) else {
            linkProblem = "That doesn't look like a web link."
            return
        }
        linkProblem = nil
        opened = Link(url: url)
    }

    private func allowPhotos() {
        Task {
            photos = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
    }

    /// Links from the Safari extension: scoop://photos asks for Photos access,
    /// scoop://open?link=… opens a page's pictures here.
    private func handle(_ url: URL) {
        switch url.host {
        case "photos":
            if photos == .notDetermined { allowPhotos() }
        case "open":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if let link = items?.first(where: { $0.name == "link" })?.value { open(link) }
        default:
            break
        }
    }
}

private struct LinkPicker: View {
    var url: URL
    @StateObject private var model = PickerModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PickerView(model: model) { dismiss() }
            .onAppear { model.find(url) }
            .interactiveDismissDisabled(model.isSaving)
    }
}
