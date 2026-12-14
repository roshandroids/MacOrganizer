import Foundation
import OrganizerCore

struct DuplicateReviewState {
    let groups: [DuplicateGroup]
    private(set) var index = 0
    private(set) var marks: [String: Set<URL>] = [:]
    private(set) var reviewed: Set<String> = []
    private(set) var skipped: Set<String> = []
    private(set) var changedMarks: [URL] = []
    private var history: [(index: Int, groupID: String, marks: Set<URL>, selection: URL, reviewed: Bool, skipped: Bool)] = []

    var currentGroup: DuplicateGroup? { groups.indices.contains(index) ? groups[index] : nil }
    var canUndo: Bool { !history.isEmpty }

    func canMark(_ path: URL) -> Bool {
        guard let group = currentGroup, group.items.contains(where: { $0.path == path }) else { return false }
        let marked = marks[group.id, default: []]
        return !marked.contains(path) && marked.count < group.items.count - 1
    }

    mutating func setMarked(_ marked: Bool, for path: URL) -> Bool {
        guard let group = currentGroup, group.items.contains(where: { $0.path == path }) else { return false }
        if marked && !canMark(path) { return false }
        remember(group, selection: path)
        skipped.remove(group.id)
        if marked {
            marks[group.id, default: []].insert(path)
        } else {
            marks[group.id, default: []].remove(path)
        }
        return true
    }

    mutating func skip(selection: URL) {
        guard let group = currentGroup else { return }
        remember(group, selection: selection)
        marks[group.id] = nil
        skipped.insert(group.id)
        next()
    }

    mutating func next() {
        guard let group = currentGroup else { return }
        reviewed.insert(group.id)
        index += 1
    }

    mutating func jump(to groupID: String) {
        if let destination = groups.firstIndex(where: { $0.id == groupID }) {
            index = destination
        }
    }

    mutating func removeMark(_ path: URL, from groupID: String) {
        guard let group = groups.first(where: { $0.id == groupID }), marks[groupID]?.contains(path) == true else { return }
        remember(group, selection: path)
        marks[groupID]?.remove(path)
    }
    mutating func previous() { index = max(index - 1, 0) }

    mutating func undo() -> URL? {
        guard let last = history.popLast() else { return nil }
        index = last.index
        if last.reviewed { reviewed.insert(last.groupID) } else { reviewed.remove(last.groupID) }
        if last.skipped { skipped.insert(last.groupID) } else { skipped.remove(last.groupID) }
        marks[last.groupID] = last.marks
        return last.selection
    }

    var decisions: [DuplicateDecision] {
        groups.compactMap { group in
            let marked = marks[group.id, default: []]
            guard !marked.isEmpty else { return nil }
            let keepers = group.items.map(\.path).filter { !marked.contains($0) }
            return DuplicateDecision(groupID: group.id, keepPaths: Set(keepers))
        }
    }

    private mutating func remember(_ group: DuplicateGroup, selection: URL) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == group.id }) else { return }
        history.append((groupIndex, group.id, marks[group.id, default: []], selection,
                        reviewed.contains(group.id), skipped.contains(group.id)))
    }
}

extension DuplicateReviewState {
    struct Draft: Codable {
        struct FileVersion: Codable, Equatable {
            let identity: FileIdentity
            let size: Int64
            let modified: Date

            init(_ item: FileItem) {
                identity = item.identity
                size = item.size
                modified = item.modificationDate
            }
        }

        let groupID: String?
        let totalGroups: Int
        let reviewed: Set<String>
        let skipped: Set<String>
        let marks: [String: Set<URL>]
        let versions: [String: [URL: FileVersion]]
        let changedMarks: [URL]

        private static func key(_ root: URL) -> String {
            "duplicate-review.v1." + root.standardizedFileURL.path
        }

        static func load(for root: URL) -> Self? {
            guard let data = UserDefaults.standard.data(forKey: key(root)) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }

        func save(for root: URL) {
            if let data = try? JSONEncoder().encode(self) {
                UserDefaults.standard.set(data, forKey: Self.key(root))
            }
        }

        static func remove(for root: URL) {
            UserDefaults.standard.removeObject(forKey: key(root))
        }
    }

    var draft: Draft {
        let nonempty = marks.filter { !$0.value.isEmpty }
        let versions = groups.filter { nonempty[$0.id] != nil }.map { group in
            (group.id, Self.versions(of: group))
        }
        return Draft(groupID: currentGroup?.id, totalGroups: groups.count, reviewed: reviewed, skipped: skipped,
                     marks: nonempty, versions: Dictionary(uniqueKeysWithValues: versions),
                     changedMarks: changedMarks)
    }

    mutating func restore(_ draft: Draft) {
        let groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        reviewed = draft.reviewed.intersection(groupsByID.keys)
        skipped = draft.skipped.intersection(groupsByID.keys)
        var dropped = Set(draft.changedMarks)
        for (id, paths) in draft.marks {
            if let group = groupsByID[id], Self.versions(of: group) == draft.versions[id],
               paths.count < group.items.count, paths.isSubset(of: Set(group.items.map(\.path))) {
                marks[id] = paths
            } else {
                dropped.formUnion(paths)
                reviewed.remove(id)
            }
        }
        changedMarks = dropped.sorted { $0.path < $1.path }
        if let id = draft.groupID, groupsByID[id] != nil {
            jump(to: id)
        } else {
            index = groups.firstIndex { !reviewed.contains($0.id) } ?? groups.count
        }
    }

    private static func versions(of group: DuplicateGroup) -> [URL: Draft.FileVersion] {
        Dictionary(uniqueKeysWithValues: group.items.map { ($0.path, Draft.FileVersion($0)) })
    }
}
