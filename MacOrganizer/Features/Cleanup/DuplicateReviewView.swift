import Quartz
import SwiftUI
import UniformTypeIdentifiers
import OrganizerCore

struct DuplicateReviewView: View {
    let viewModel: CleanupViewModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedPath: URL?
    @State private var compare = false
    @State private var comparisonPath: URL?
    @State private var showShortcuts = false

    private let pine = Color(red: 0x17 / 255, green: 0x3E / 255, blue: 0x35 / 255)
    private let ivory = Color(red: 0xFA / 255, green: 0xF3 / 255, blue: 0xE6 / 255)
    private let lime = Color(red: 0xD8 / 255, green: 0xE8 / 255, blue: 0x78 / 255)
    private var accent: Color { colorScheme == .dark ? lime : pine }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !viewModel.duplicateReview.changedMarks.isEmpty {
                DisclosureGroup("Saved marks cleared because the files or their groups changed") {
                    ForEach(viewModel.duplicateReview.changedMarks, id: \.self) { path in
                        Text(path.abbreviatedPath).font(.caption).textSelection(.enabled)
                    }
                }
            }
            reviewPanel
        }
        .onAppear {
            selectedPath = viewModel.requestedCopy
            viewModel.requestedCopy = nil
        }
    }

    @ViewBuilder
    private var reviewPanel: some View {
        let review = viewModel.duplicateReview
        if review.groups.isEmpty {
            EmptyStateView(symbolName: "doc.on.doc", title: "No duplicates", message: "Nothing to review here.")
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    ProgressView(value: Double(review.reviewed.count), total: Double(review.groups.count))
                        .progressViewStyle(.circular)
                        .tint(accent)
                        .accessibilityLabel("Duplicate group progress")
                    Text(review.currentGroup == nil
                         ? "\(review.reviewed.count) of \(review.groups.count) groups visited"
                         : "Group \(review.index + 1) of \(review.groups.count)")
                        .font(.headline.monospacedDigit())
                    if !review.skipped.isEmpty {
                        Menu("\(review.skipped.count) Skipped") {
                            ForEach(review.groups.filter { review.skipped.contains($0.id) }) { group in
                                Button(group.items.first?.path.abbreviatedPath ?? group.id) {
                                    viewModel.duplicateReview.jump(to: group.id)
                                }
                            }
                        }
                    }
                    Spacer()
                    Text("\(viewModel.duplicateExtrasCount) marked for Trash")
                        .foregroundStyle(.secondary)
                }
                if let group = review.currentGroup, let first = group.items.first {
                    let suggested = viewModel.suggestedKeepers[group.id, default: []]
                    let selected = group.items.first { $0.path == selectedPath }
                        ?? group.items.first { suggested.contains($0.path) } ?? first
                    groupReview(group, selected: selected, suggested: suggested)
                } else {
                    EmptyStateView(symbolName: "checkmark.circle", title: "End of duplicate groups",
                                   message: "Continue to Installers or go back to revisit your choices.")
                }
                HStack {
                    Button("Previous Group") { viewModel.duplicateReview.previous() }
                        .keyboardShortcut(.leftArrow, modifiers: [.command])
                        .disabled(review.index == 0)
                    Button("Undo") {
                        if let path = viewModel.duplicateReview.undo() {
                            selectedPath = path
                            environment.soundPlayer.reviewUndo()
                        }
                    }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!review.canUndo)
                    Spacer()
                    Button("Next Group") { viewModel.duplicateReview.next() }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .foregroundStyle(colorScheme == .dark ? pine : ivory)
                        .keyboardShortcut(.rightArrow, modifiers: [.command])
                        .disabled(review.currentGroup == nil)
                }
                .controlSize(.large)
            }
            .padding(16)
            .glassPanel(intensity: settingsStore.settings.glassIntensity, cornerRadius: 16)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func groupReview(_ group: DuplicateGroup, selected: FileItem, suggested: Set<URL>) -> some View {
        let review = viewModel.duplicateReview
        let marked = review.marks[group.id, default: []]
        let comparison = group.items.first { $0 != selected && $0.path == comparisonPath }
            ?? group.items.first { $0 != selected && !marked.contains($0.path) && suggested.contains($0.path) }
            ?? group.items.first { $0 != selected && !marked.contains($0.path) }
            ?? group.items.first { $0 != selected }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Copy", selection: Binding(get: { selected.path }, set: { selectedPath = $0 })) {
                    ForEach(group.items) { item in
                        let status = marked.contains(item.path) ? " · Marked for Trash"
                            : (suggested.contains(item.path) ? " · Suggested keeper" : "")
                        Text(item.path.abbreviatedPath + status).tag(item.path)
                    }
                }
                Toggle("Compare Copies", isOn: $compare)
            }
            HStack {
                Button { selectCopy(offset: -1, from: selected, in: group) } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("Previous copy")
                .help("Previous copy (Option–Left Arrow)")
                .keyboardShortcut(.leftArrow, modifiers: [.option])
                .disabled(group.items.first == selected)
                Button { selectCopy(offset: 1, from: selected, in: group) } label: {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel("Next copy")
                .help("Next copy (Option–Right Arrow)")
                .keyboardShortcut(.rightArrow, modifiers: [.option])
                .disabled(group.items.last == selected)
                Spacer()
                Button("Shortcuts") { showShortcuts.toggle() }
                    .popover(isPresented: $showShortcuts) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("K Keep · T Mark for Trash · S Skip Group")
                            Text("⌘Z Undo · ⌘← / ⌘→ Change Group")
                            Text("⌥← / ⌥→ Select Copy")
                        }
                        .padding()
                    }
            }
            HStack {
                Button("Keep") {
                    _ = viewModel.duplicateReview.setMarked(false, for: selected.path)
                    selectCopy(offset: 1, from: selected, in: group)
                    environment.soundPlayer.reviewKeep()
                }
                .keyboardShortcut("k", modifiers: [])
                Button("Mark for Trash") {
                    if viewModel.duplicateReview.setMarked(true, for: selected.path) {
                        selectCopy(offset: 1, from: selected, in: group)
                        environment.soundPlayer.reviewMark()
                    }
                }
                .keyboardShortcut("t", modifiers: [])
                .disabled(!review.canMark(selected.path))
                Button("Skip Group") {
                    viewModel.duplicateReview.skip(selection: selected.path)
                    environment.soundPlayer.reviewSkip()
                }
                .keyboardShortcut("s", modifiers: [])
            }
            .controlSize(.large)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    Label("Selected copy", systemImage: "scope").font(.caption.weight(.semibold))
                    inspector(selected)
                    if let reason = viewModel.keeperReason(for: selected, in: group) {
                        Text("Suggested keeper · \(reason)").font(.caption)
                    }
                }
                .padding(8)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent, lineWidth: 2))
                if compare, let comparison {
                    VStack(alignment: .leading) {
                        Picker("Compare with", selection: Binding(get: { comparison.path }, set: { comparisonPath = $0 })) {
                            ForEach(group.items.filter { $0 != selected }) { item in
                                Text(item.path.abbreviatedPath).tag(item.path)
                            }
                        }
                        inspector(comparison)
                        if let reason = viewModel.keeperReason(for: comparison, in: group) {
                            Text("Suggested keeper · \(reason)").font(.caption)
                        }
                    }
                    .padding(8)
                }
            }
            Text("Each group keeps at least one copy. Skipping clears the group’s marks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func selectCopy(offset: Int, from item: FileItem, in group: DuplicateGroup) {
        if let index = group.items.firstIndex(of: item), group.items.indices.contains(index + offset) {
            selectedPath = group.items[index + offset].path
        }
    }

    private func inspector(_ item: FileItem) -> some View {
        let fileType = UTType(filenameExtension: item.path.pathExtension)?.localizedDescription ?? "File"
        return VStack(alignment: .leading, spacing: 6) {
            DuplicateQuickLook(url: item.path)
                .id(item.path)
                .frame(height: 320)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Preview of \(item.path.lastPathComponent)")
            HStack {
                Text(item.path.lastPathComponent).font(.headline).textSelection(.enabled)
                Spacer()
                Button { FinderService.reveal([item.path]) } label: {
                    Image(systemName: "arrow.forward.square")
                }
                .accessibilityLabel("Reveal \(item.path.lastPathComponent) in Finder")
                .help("Reveal in Finder")
            }
            Text("\(item.size.humanSize) · \(fileType) · Modified \(item.modificationDate.formatted(date: .abbreviated, time: .shortened))")
            Text(item.path.deletingLastPathComponent().abbreviatedPath)
                .textSelection(.enabled)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DuplicateQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(labelWithString: "Preview unavailable")
        }
        preview.shouldCloseWithWindow = false
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? QLPreviewView)?.close()
    }
}
