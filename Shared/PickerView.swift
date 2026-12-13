import SwiftUI

/// The grid of pictures with ticks and one Save button. Used by the app and the share button.
struct PickerView: View {
    @ObservedObject var model: PickerModel
    /// Called when the person closes the grid, or shortly after everything was saved.
    var close: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 3)]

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
        .task(id: model.phase) {
            // Nothing left to look at: close by itself.
            guard isFinished, model.failedCount == 0 else { return }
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
        switch model.pictures.count {
        case 0: "Scoop"
        case 1: "1 Picture"
        case let count: "\(count) Pictures"
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .finding:
            ProgressView("Finding pictures…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("No Pictures", systemImage: "photo.badge.exclamationmark", description: Text(message))
        default:
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(model.pictures) { picture in
                    PictureTile(
                        picture: picture,
                        page: model.found?.page,
                        isSelected: model.selected.contains(picture.id),
                        state: model.states[picture.id]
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
        }
        .safeAreaInset(edge: .bottom) { saveBar }
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            } else if case .finished = model.phase, model.failedCount > 0 {
                Text(failureSummary).font(.footnote).foregroundStyle(.red)
            }
            if model.canSaveStraightAway {
                Toggle("Save X posts straight away", isOn: $model.savesStraightAway)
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

    @ViewBuilder private var saveLabel: some View {
        switch model.phase {
        case .saving(let done, let total):
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Saving \(min(done + 1, total)) of \(total)")
            }
        case .finished(let saved) where model.failedCount == 0:
            Label("Saved \(saved) to Photos", systemImage: "checkmark")
        case .finished:
            Text("Try \(model.failedCount) Again")
        default:
            Text(model.chosen.isEmpty ? "Save" : "Save \(model.chosen.count) to Photos")
        }
    }

    private var failureSummary: String {
        let reason = model.pictures.lazy.compactMap { picture -> String? in
            if case .failed(let reason) = model.states[picture.id] { reason } else { nil }
        }.first ?? ""
        let count = model.failedCount
        return "\(count) \(count == 1 ? "picture wasn't" : "pictures weren't") saved. \(reason)"
    }
}

private extension Color {
    static let scoop = Color("AccentColor")
}

private struct PictureTile: View {
    var picture: Picture
    var page: URL?
    var isSelected: Bool
    var state: PickerModel.SaveState?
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
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .opacity(isSelected ? 1 : 0.45)
                .overlay(alignment: .topTrailing) { badge.padding(6) }
                .overlay(alignment: .bottomLeading) { sizeLabel.padding(5) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(picture.altText.isEmpty ? "Picture" : picture.altText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: picture.thumbnail) {
            image = await Thumbnails.shared.image(for: picture.thumbnail, page: page)
            failed = image == nil
        }
    }

    @ViewBuilder private var badge: some View {
        switch state {
        case .saving:
            ProgressView().tint(.white).padding(5).background(.black.opacity(0.55), in: Circle())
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
        if let size = pixelSize {
            Text(verbatim: "\(size.0) × \(size.1)")
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private var pixelSize: (Int, Int)? {
        if case .saved(let width, let height) = state { return (width, height) }
        if let width = picture.pixelWidth, let height = picture.pixelHeight { return (width, height) }
        return nil
    }
}
