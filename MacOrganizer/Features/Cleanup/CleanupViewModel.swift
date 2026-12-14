import Foundation
import Observation
import OrganizerCore

enum CleanupStage: Int, CaseIterable, Identifiable {
    case duplicates, installers, oldFiles, emptyFolders, review, done
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .duplicates: return "Duplicates"
        case .installers: return "Installers"
        case .oldFiles: return "Old Files"
        case .emptyFolders: return "Empty Folders"
        case .review: return "Final Review"
        case .done: return "Done"
        }
    }
}

@MainActor
@Observable
final class CleanupViewModel {
    private(set) var report: ScanReport?
    var stage: CleanupStage = .duplicates
    private(set) var isLoadingReport = false
    private(set) var isExecuting = false
    private(set) var finalErrors: [String] = []
    private(set) var finalRecordCounts: (moved: Int, trashed: Int) = (0, 0)

    private(set) var finalTrashBytes: Int64 = 0
    private(set) var finalFailedCount = 0
    private(set) var finalRunID: UUID?

    var duplicateReview = DuplicateReviewState(groups: []) {
        didSet {
            if report != nil { duplicateReview.draft.save(for: root) }
        }
    }
    var requestedCopy: URL?
    private(set) var suggestedKeepers: [String: Set<URL>] = [:]
    var selectedInstallers: Set<URL> = []
    var selectedOldFiles: Set<URL> = []
    var selectedEmptyFolders: Set<URL> = []
    private var didLoadEmptyFolders = false
    private(set) var freshEmptyFolders: [EmptyFolderCandidate] = []

    let root: URL
    private let environment: AppEnvironment

    init(environment: AppEnvironment, root: URL) {
        self.environment = environment
        self.root = root
    }

    func loadIfNeeded() async {
        guard report == nil, !isLoadingReport else { return }
        isLoadingReport = true
        let options = environment.analysisOptions()
        let result = await environment.analysisService.analyze(root: root, options: options, clock: environment.clock)
        var review = DuplicateReviewState(groups: result.duplicateGroups)
        if let draft = DuplicateReviewState.Draft.load(for: root) {
            review.restore(draft)
        }
        duplicateReview = review
        report = result
        let policy = PathPolicy.system()
        for group in result.duplicateGroups {
            suggestedKeepers[group.id] = DuplicateSelection.defaultKeepers(group.items, keepDirectories: environment.settings.resolvedKeepDirectories, policy: policy)
        }
        selectedInstallers = Set(result.oldInstallers.map(\.path)).subtracting(review.changedMarks)
        selectedOldFiles = Set(result.oldFiles.map(\.path)).subtracting(review.changedMarks)
        selectedEmptyFolders = Set(result.emptyFolders.map(\.path))
        isLoadingReport = false
    }

    // MARK: - Derived

    var duplicateExtrasCount: Int {
        duplicateReview.marks.values.reduce(0) { $0 + $1.count }
    }

    struct BasketItem: Identifiable {
        let path: URL
        let size: Int64?
        let groupID: String?
        var id: URL { path }
    }

    var trashBasket: [BasketItem] {
        let duplicates = duplicateReview.groups.flatMap { group in
            group.items.filter { duplicateReview.marks[group.id]?.contains($0.path) == true }
                .map { BasketItem(path: $0.path, size: $0.size, groupID: group.id) }
        }
        return duplicates
            + installersToTrash.map { BasketItem(path: $0.path, size: $0.size, groupID: nil) }
            + freshEmptyFolders.filter { selectedEmptyFolders.contains($0.path) }
                .map { BasketItem(path: $0.path, size: nil, groupID: nil) }
    }

    private var markedDuplicatePaths: Set<URL> {
        duplicateReview.marks.values.reduce(into: Set<URL>()) { $0.formUnion($1) }
    }

    var eligibleInstallers: [FileItem] {
        let duplicatePaths = Set(duplicateReview.groups.flatMap { group in
            guard duplicateReview.marks[group.id]?.isEmpty == false else { return [URL]() }
            return group.items.map(\.path)
        })
        return (report?.oldInstallers ?? []).filter { !duplicatePaths.contains($0.path) }
    }

    private var installersToTrash: [FileItem] {
        eligibleInstallers.filter { selectedInstallers.contains($0.path) }
    }

    var eligibleOldFiles: [FileItem] {
        let excluded = markedDuplicatePaths.union(installersToTrash.map(\.path))
        return (report?.oldFiles ?? []).filter { !excluded.contains($0.path) }
    }

    private var filesToArchive: [FileItem] {
        eligibleOldFiles.filter { selectedOldFiles.contains($0.path) }
    }

    var totalTrashCount: Int { trashBasket.count }
    var totalTrashBytes: Int64 { trashBasket.compactMap(\.size).reduce(0, +) }
    var totalArchiveCount: Int { filesToArchive.count }
    var totalArchiveBytes: Int64 { filesToArchive.map(\.size).reduce(0, +) }

    func removeFromBasket(_ item: BasketItem) {
        if let id = item.groupID { duplicateReview.removeMark(item.path, from: id) }
        selectedInstallers.remove(item.path)
        selectedEmptyFolders.remove(item.path)
        selectedOldFiles.remove(item.path)
    }

    func showDuplicateGroup(_ groupID: String, copy: URL) {
        duplicateReview.jump(to: groupID)
        requestedCopy = copy
        stage = .duplicates
    }

    func keeperReason(for item: FileItem, in group: DuplicateGroup) -> String? {
        guard suggestedKeepers[group.id]?.contains(item.path) == true else { return nil }
        if PathPolicy.system().isContained(item.path, in: environment.settings.resolvedKeepDirectories) {
            return "In a protected folder"
        }
        let originals = group.items.filter {
            !SkipRules.looksLikeCopyName(stem: $0.path.deletingPathExtension().lastPathComponent)
        }
        let preferredNames = originals.isEmpty ? group.items : originals
        var reasons: [String] = []
        if !originals.isEmpty, originals.count < group.items.count { reasons.append("original-looking name") }
        let oldest = preferredNames.filter { $0.modificationDate == item.modificationDate }
        if oldest.count < preferredNames.count { reasons.append("oldest among eligible copies") }
        if oldest.contains(where: { $0.path.path.count > item.path.path.count }) { reasons.append("shorter path") }
        return reasons.isEmpty ? "Copies tied on name, date and path length" : reasons.joined(separator: ", ")
    }

    // MARK: - Navigation

    func advance() {
        if stage == .oldFiles {
            freshEmptyFolders = AnalysisService.findEmptyFolders(root: root)
            let available = Set(freshEmptyFolders.map(\.path))
            selectedEmptyFolders = didLoadEmptyFolders ? selectedEmptyFolders.intersection(available) : available
            didLoadEmptyFolders = true
        }
        if let next = CleanupStage(rawValue: stage.rawValue + 1) { stage = next }
    }

    func back() {
        if let previous = CleanupStage(rawValue: stage.rawValue - 1) { stage = previous }
    }

    // MARK: - Execution

    func execute() async {
        guard let report, !isExecuting, stage == .review else { return }
        let plannedCount = totalTrashCount + totalArchiveCount
        isExecuting = true
        let runID = try? await environment.journal.beginRun(root: root, label: "Cleanup \(root.lastPathComponent)")
        var errors: [String] = []
        var movedCount = 0
        var trashedCount = 0

        let decisions = duplicateReview.decisions
        let dupResult = await environment.cleanupService.trashDuplicates(decisions: decisions, groups: report.duplicateGroups)
        await append(dupResult, runID: runID)
        errors += dupResult.errors
        trashedCount += dupResult.trashed.count

        let installerItems = installersToTrash
        let instResult = await environment.cleanupService.trashOldInstallers(installerItems)
        await append(instResult, runID: runID)
        errors += instResult.errors
        trashedCount += instResult.trashed.count

        let oldItems = filesToArchive
        let archiveResult = await environment.cleanupService.archiveOldFiles(oldItems, root: root)
        await append(archiveResult, runID: runID)
        errors += archiveResult.errors
        movedCount += archiveResult.records.count

        let stillEmpty = Set(AnalysisService.findEmptyFolders(root: root).map(\.path))
        let emptyCandidates = freshEmptyFolders.filter { selectedEmptyFolders.contains($0.path) && stillEmpty.contains($0.path) }
        for path in selectedEmptyFolders.subtracting(stillEmpty) {
            errors.append("Skipped \(path.path): the folder is no longer an empty-folder candidate.")
        }
        let emptyResult = await environment.cleanupService.trashEmptyFolders(emptyCandidates, keepDirectories: environment.settings.resolvedKeepDirectories)
        await append(emptyResult, runID: runID)
        errors += emptyResult.errors
        trashedCount += emptyResult.trashed.count

        if let runID { try? await environment.journal.finish(runID: runID) }
        DuplicateReviewState.Draft.remove(for: root)
        finalRunID = runID
        finalFailedCount = max(0, plannedCount - movedCount - trashedCount)
        finalTrashBytes = (dupResult.records + instResult.records + emptyResult.records)
            .filter { $0.kind == .trash }.map(\.sizeBytes).reduce(0, +)
        finalErrors = errors
        finalRecordCounts = (movedCount, trashedCount)
        isExecuting = false
        stage = .done
        if !errors.isEmpty || finalFailedCount > 0 {
            environment.soundPlayer.error()
        } else if trashedCount > 0 {
            environment.soundPlayer.trash()
        } else {
            environment.soundPlayer.success()
        }
        environment.scanCoordinator.refresh(root: root, force: true)
    }

    private func append(_ result: CleanupStageResult, runID: UUID?) async {
        guard let runID else { return }
        for record in result.records {
            try? await environment.journal.append(record, toRun: runID)
        }
        for error in result.errors {
            try? await environment.journal.appendError(error, toRun: runID)
        }
    }
}
