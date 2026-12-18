import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The grid of pictures and videos with ticks and one Save button. Used by the app and the share button.
struct PickerView: View {
    @ObservedObject var model: PickerModel
    /// Called when the person closes the grid, or shortly after everything was saved.
    var close: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 3)]
    @State private var signingIn: Site?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isFinished ? "Done" : "Cancel") {
                            model.cancel()
                            close()
                        }
                    }
                    if model.pictures.count > 1 {
                        ToolbarItem(placement: .primaryAction) {
                            let all = model.selected.count == model.pictures.count
                            Button(all ? "Select None" : "Select All") { model.selectAll(!all) }
                                .disabled(model.isSaving)
                        }
                    }
                }
        }
        // Share extensions don't pick up the app's accent colour by themselves.
        .tint(.scoop)
        .fileImporter(isPresented: $model.isPickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): model.useFolder(folder)
            case .failure: model.folderPickerClosed()
            }
        }
        .background {
            // X's profile page, which WebKit only keeps loading while it's in a window.
            if let page = model.hiddenPage {
                HiddenPage(webView: page)
                    .frame(width: 390, height: 844)
                    .opacity(0.02)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .sheet(item: $signingIn) { site in
            SignInView(site: site) { isSignedIn in
                signingIn = nil
                if isSignedIn { model.didSignIn(to: site) }
            }
            .tint(.scoop)
        }
        .task(id: model.phase) {
            // Nothing left to look at: close by itself. A profile may have more to load.
            guard isFinished, model.failedCount == 0, !model.canLoadMore else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { close() }
        }
        .sensoryFeedback(trigger: model.phase) { _, phase in
            guard case .finished = phase else { return nil }
            return model.failedCount == 0 ? .success : .warning
        }
    }

    private var isFinished: Bool {
        if case .finished = model.phase { true } else { false }
    }

    private var title: String {
        let count = model.pictures.count
        let kinds = Set(model.pictures.map { Self.kind(of: $0) })
        let kind = kinds.count == 1 ? kinds.first ?? "Item" : "Item"
        return count == 0 ? "Scoop" : "\(count) \(kind)\(count == 1 ? "" : "s")"
    }

    /// What the title calls one tile: all of one kind gives "3 GIFs", a mix gives "3 Items".
    private static func kind(of picture: Picture) -> String {
        picture.animation != nil ? "GIF" : picture.video != nil ? "Video" : "Picture"
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .finding:
            ProgressView("Looking for pictures and videos…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Nothing to Save", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                if let site = model.signInSite {
                    let isSignedIn = model.signedIn.contains(site)
                    let title = isSignedIn ? "Sign In with Another Account" : "Sign In to \(site.name)"
                    Button(title) { signingIn = site }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("sign-in")
                    if isSignedIn {
                        Button("Sign Out of \(site.name)") { model.signOut(of: site) }
                            .font(.subheadline)
                    }
                }
            }
        default:
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            if model.profile != nil, let account = model.found?.account {
                Text("Posts by \(account), newest first")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
            }
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(model.pictures) { picture in
                    PictureTile(
                        picture: picture,
                        page: model.found?.page,
                        isSelected: model.selected.contains(picture.id),
                        state: model.states[picture.id],
                        progress: model.progress[picture.id],
                        version: picture.video.map { model.version(of: $0) }
                    ) {
                        model.toggle(picture)
                    }
                }
            }
            if let note = model.found?.note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
            }
            if model.profile != nil { profileFooter }
            if let page = model.found?.page, let site = Site(link: page), model.signedIn.contains(site) {
                Button("Signed in to \(site.name) · Sign Out") { model.signOut(of: site) }
                    .font(.footnote)
                    .padding()
                    .disabled(model.isSaving)
            }
        }
        .safeAreaInset(edge: .bottom) { saveBar }
    }

    /// Load More, and what keeps more from coming.
    private var profileFooter: some View {
        VStack(spacing: 12) {
            if let problem = model.moreProblem {
                Text(problem).foregroundStyle(.red)
            }
            if model.isLoadingMore {
                ProgressView("Loading older posts…")
            } else if model.canLoadMore {
                Button("Load More") { model.loadMore() }
                    .buttonStyle(.bordered)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("load-more")
            }
            if let site = model.signInForMore {
                Button("Sign In to \(site.name)") { signingIn = site }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("sign-in")
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .padding()
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            } else if case .finished = model.phase, model.failedCount > 0 {
                Text(failureSummary).font(.footnote).foregroundStyle(.red)
            }
            if !model.qualities.isEmpty { qualityPicker }
            destinationPicker
            if model.canSaveStraightAway {
                Toggle("Save posts straight away", isOn: $model.savesStraightAway)
                    .font(.subheadline)
                    .accessibilityIdentifier("straight-away")
                    .padding(.bottom, 4)
            }
            Button(action: model.save) {
                saveLabel.frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            // Not disabled while saving or done: that would make the progress text too faint to read.
            // save() ignores taps then.
            .disabled(model.chosen.isEmpty)
            .accessibilityIdentifier("save")
        }
        .multilineTextAlignment(.center)
        .padding()
        .background(.bar)
    }

    /// Photos or Files, and for Files the folder it goes into.
    @ViewBuilder private var destinationPicker: some View {
        HStack {
            Text("Save to")
            Spacer()
            Picker("Save to", selection: $model.destination) {
                Text("Photos").tag(Destination.photos)
                Text("Files").tag(Destination.files)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("destination")
        }
        .font(.subheadline)
        .disabled(model.isSaving)
        if model.destination == .files, let folder = model.folderName {
            let account = model.foldersPerAccount ? model.found?.account : nil
            let place = account.map { "\(folder) › \($0)" } ?? folder
            HStack {
                Label(place, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // One element, without the icon's own name.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Saves in \(place)")
                    .accessibilityIdentifier("folder")
                Spacer()
                Button("Change") { model.changeFolder() }
                    .accessibilityIdentifier("change-folder")
            }
            .font(.subheadline)
            .disabled(model.isSaving)
            Toggle("Folder for each account", isOn: $model.foldersPerAccount)
                .accessibilityIdentifier("per-account")
                .font(.subheadline)
                .disabled(model.isSaving)
        }
    }

    private var placeName: String { model.destination == .files ? "Files" : "Photos" }

    private var qualityPicker: some View {
        HStack {
            Text("Video quality")
            Spacer()
            Picker("Video quality", selection: Binding(
                get: { model.chosenQuality },
                set: { model.choose(quality: $0) }
            )) {
                ForEach(model.qualityChoices, id: \.self) { quality in
                    Text(verbatim: label(for: quality)).tag(quality)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityIdentifier("quality")
        }
        .font(.subheadline)
        .disabled(model.isSaving)
    }

    /// "Best (1080p) · 24 MB", "480p · 5 MB"
    private func label(for quality: Int?) -> String {
        var name = "Best"
        if let quality {
            name = "\(quality)p"
        } else if let best = model.qualities.first {
            name = "Best (\(best)p)"
        }
        guard let size = model.fileSize(at: quality) else { return name }
        return "\(name) · \(Int64(size).formatted(.byteCount(style: .file)))"
    }

    @ViewBuilder private var saveLabel: some View {
        switch model.phase {
        case .saving(let done, let total):
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Saving \(min(done + 1, total)) of \(total)")
            }
        case .finished(let saved) where model.failedCount == 0:
            Label("Saved \(saved) to \(placeName)", systemImage: "checkmark")
        case .finished:
            Text("Try \(model.failedCount) Again")
        default:
            Text(model.chosen.isEmpty ? "Save" : "Save \(model.chosen.count) to \(placeName)")
        }
    }

    private var failureSummary: String {
        let reason = model.pictures.lazy.compactMap { picture -> String? in
            if case .failed(let reason) = model.states[picture.id] { reason } else { nil }
        }.first ?? ""
        let count = model.failedCount
        return "\(count) \(count == 1 ? "wasn't" : "weren't") saved. \(reason)"
    }
}

private extension Color {
    static let scoop = Color("AccentColor")
}

/// Puts a web view that already exists into the view hierarchy.
private struct HiddenPage: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ webView: WKWebView, context: Context) {}
}

private struct PictureTile: View {
    var picture: Picture
    var page: URL?
    var isSelected: Bool
    var state: PickerModel.SaveState?
    /// How much of a video has arrived, while it's being saved.
    var progress: Double?
    /// For a video: the version that would be saved.
    var version: Video.Version?
    var toggle: () -> Void

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Button(action: toggle) {
            Color(.secondarySystemFill)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else if failed {
                        Image(systemName: picture.video == nil ? "photo" : "film").foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .opacity(isSelected ? 1 : 0.45)
                .overlay(alignment: .topTrailing) { badge.padding(6) }
                .overlay(alignment: .topLeading) { videoLabel.padding(5) }
                .overlay(alignment: .bottomLeading) { sizeLabel.padding(5) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: picture.thumbnail) {
            if let thumbnail = picture.thumbnail {
                image = await Thumbnails.shared.image(for: thumbnail, page: page)
            }
            failed = image == nil
        }
    }

    private var spokenName: String {
        let kind = picture.animation != nil ? "GIF" : picture.video == nil ? "Picture" : "Video"
        if picture.altText.isEmpty { return kind }
        return kind == "Picture" ? picture.altText : "\(kind), \(picture.altText)"
    }

    @ViewBuilder private var badge: some View {
        switch state {
        case .saving:
            if let progress {
                caption(Text(verbatim: "\(Int(progress * 100))%"))
            } else {
                ProgressView().tint(.white).padding(5).background(.black.opacity(0.55), in: Circle())
            }
        case .saved:
            symbol("checkmark.circle.fill", .green)
        case .failed:
            symbol("exclamationmark.circle.fill", .red)
        case nil:
            symbol(isSelected ? "checkmark.circle.fill" : "circle", isSelected ? .scoop : .black.opacity(0.35))
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.title2)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .shadow(radius: 1.5)
    }

    /// The original's size if the site says, then the real size of what was saved.
    @ViewBuilder private var sizeLabel: some View {
        if let size = pixelSize { caption(Text(verbatim: "\(size.0) × \(size.1)")) }
    }

    /// Marks a video, with its length if the site says, and a GIF.
    @ViewBuilder private var videoLabel: some View {
        if picture.animation != nil {
            caption(Text(verbatim: "GIF"))
        } else if let video = picture.video {
            caption(HStack(spacing: 3) {
                Image(systemName: "play.fill")
                if let seconds = video.seconds {
                    Text(verbatim: Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond)))
                }
            })
        }
    }

    private func caption(_ content: some View) -> some View {
        content
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
    }

    private var pixelSize: (Int, Int)? {
        if case .saved(let width, let height) = state { return (width, height) }
        if let width = version?.width, let height = version?.height { return (width, height) }
        if let width = picture.pixelWidth, let height = picture.pixelHeight { return (width, height) }
        return nil
    }
}
