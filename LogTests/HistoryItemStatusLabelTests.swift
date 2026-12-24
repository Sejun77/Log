import Foundation
import SwiftData
import XCTest

@testable import Log

/// P3 — the status line History shows for an exercise.
@MainActor
final class HistoryItemStatusLabelTests: SwiftDataTestHarness {

    private func item(status: WorkoutItemStatus?, sets: Int) -> WorkoutItem {
        let e = Exercise(name: "Row")
        context.insert(e)
        let logs = (0..<sets).map { SetLog(indexInExercise: $0, reps: 8, weight: 50) }
        let item = WorkoutItem(exercise: e, setLogs: logs)
        item.statusRaw = status?.rawValue
        context.insert(item)
        return item
    }

    func testPartialItemsReadPartiallyCompleted() {
        XCTAssertEqual(HistoryItemStatusLabel.key(for: item(status: .partial, sets: 1)), "Partially Completed")
    }

    func testCompletedItemsShowNoStatusLine() {
        XCTAssertNil(HistoryItemStatusLabel.key(for: item(status: .completed, sets: 3)))
    }

    func testSkippedItemsReadSkipped() {
        XCTAssertEqual(HistoryItemStatusLabel.key(for: item(status: .skipped, sets: 0)), "Skipped")
    }

    /// Legacy items (no status) read exactly as before P3.
    func testLegacyItemsKeepTheirPresentation() {
        XCTAssertNil(HistoryItemStatusLabel.key(for: item(status: nil, sets: 2)))
        XCTAssertEqual(HistoryItemStatusLabel.key(for: item(status: nil, sets: 0)), "No sets logged")
        // An unknown raw value reads as no status.
        let unknown = item(status: nil, sets: 2)
        unknown.statusRaw = "future-status"
        XCTAssertNil(HistoryItemStatusLabel.key(for: unknown))
    }

    func testEveryCombination() {
        typealias L = HistoryItemStatusLabel
        let cases: [(WorkoutItemStatus?, Bool, String?)] = [
            (nil, false, "No sets logged"), (nil, true, nil),
            (.skipped, false, "Skipped"), (.skipped, true, nil),
            (.partial, false, "No sets logged"), (.partial, true, "Partially Completed"),
            (.completed, false, "No sets logged"), (.completed, true, nil),
        ]
        for (status, hasSets, expected) in cases {
            XCTAssertEqual(L.key(status: status, hasLoggedSets: hasSets), expected,
                           "\(String(describing: status)) hasSets=\(hasSets)")
        }
    }

    func testStatusKeysAreLocalizedInEnglishAndKorean() throws {
        let app = Bundle(for: Exercise.self)
        func bundle(_ lang: String) throws -> Bundle {
            try XCTUnwrap(app.path(forResource: lang, ofType: "lproj").flatMap(Bundle.init(path:)))
        }
        let ko = try bundle("ko"), en = try bundle("en")
        let expected = [
            "Partially Completed": "일부 완료",
            "Skipped": "건너뜀",
            "No sets logged": "기록된 세트 없음",
        ]
        for (key, korean) in expected {
            XCTAssertEqual(ko.localizedString(forKey: key, value: key, table: nil), korean)
            XCTAssertEqual(en.localizedString(forKey: key, value: key, table: nil), key)
        }
    }
}
