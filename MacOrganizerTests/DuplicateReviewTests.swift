import Foundation
import OrganizerCore
import Testing
@testable import MacOrganizer

struct DuplicateReviewTests {
    @Test func onlyExplicitMarksBecomeDecisionsAndLastCopyIsProtected() {
        let group = makeGroup("one")
        let first = group.items[0].path
        let second = group.items[1].path
        var review = DuplicateReviewState(groups: [group, makeGroup("two")])

        #expect(review.decisions.isEmpty)
        let markedSecond = review.setMarked(true, for: second)
        #expect(markedSecond)
        let markedLast = review.setMarked(true, for: first)
        #expect(!markedLast)
        #expect(review.decisions.count == 1)
        #expect(review.decisions.first?.keepPaths == [first])

        let keptSecond = review.setMarked(false, for: second)
        #expect(keptSecond)
        #expect(review.decisions.isEmpty)
        let restoredSelection = review.undo()
        #expect(restoredSelection == second)
        #expect(review.decisions.first?.keepPaths == [first])
    }

    @Test func skippingClearsMarksAndUndoRestoresGroupAndSelection() {
        let group = makeGroup("one")
        let marked = group.items[1].path
        var review = DuplicateReviewState(groups: [group, makeGroup("two")])

        let markedCopy = review.setMarked(true, for: marked)
        #expect(markedCopy)
        review.skip(selection: marked)
        #expect(review.currentGroup?.id == "two")
        #expect(review.decisions.isEmpty)
        let restoredSelection = review.undo()
        #expect(restoredSelection == marked)
        #expect(review.currentGroup?.id == "one")
        #expect(review.marks[group.id] == [marked])
    }

    @Test func draftRestoresPositionSkipsAndOnlyUnchangedMarks() throws {
        let first = makeGroup("one")
        let second = makeGroup("two")
        let third = makeGroup("three")
        let marked = first.items[1].path
        var review = DuplicateReviewState(groups: [first, second, third])
        _ = review.setMarked(true, for: marked)
        review.next()
        review.skip(selection: second.items[0].path)
        let data = try JSONEncoder().encode(review.draft)
        let draft = try JSONDecoder().decode(DuplicateReviewState.Draft.self, from: data)

        var restored = DuplicateReviewState(groups: [third, second, first])
        restored.restore(draft)
        #expect(restored.currentGroup?.id == third.id)
        #expect(restored.skipped == [second.id])
        #expect(restored.marks[first.id] == [marked])

        let keeper = first.items[0]
        let changedKeeper = FileItem(path: keeper.path, size: keeper.size, modificationDate: .now,
                                     identity: keeper.identity)
        let changedGroup = DuplicateGroup(hash: first.id, items: [changedKeeper, first.items[1]])
        var changed = DuplicateReviewState(groups: [changedGroup, second, third])
        changed.restore(draft)
        #expect(changed.decisions.isEmpty)
        #expect(changed.changedMarks == [marked])
        #expect(!changed.reviewed.contains(first.id))
    }

    @Test func removingABasketMarkDoesNotMoveTheCurrentGroup() {
        let first = makeGroup("one")
        let second = makeGroup("two")
        let marked = first.items[1].path
        var review = DuplicateReviewState(groups: [first, second])
        _ = review.setMarked(true, for: marked)
        review.next()
        review.removeMark(marked, from: first.id)
        #expect(review.currentGroup?.id == second.id)
        #expect(review.decisions.isEmpty)
    }

    private func makeGroup(_ id: String) -> DuplicateGroup {
        let items = (1...2).map { index in
            FileItem(path: URL(fileURLWithPath: "/review-test/\(id)-\(index)"), size: 16,
                     modificationDate: .distantPast, identity: FileIdentity(device: 1, inode: UInt64(index)))
        }
        return DuplicateGroup(hash: id, items: items)
    }
}
