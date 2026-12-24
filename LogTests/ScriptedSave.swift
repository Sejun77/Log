import SwiftData
import XCTest

@testable import Log

struct ForcedSaveFailure: Error {}

/// An injectable `ModelContextSave.Save` that throws on the listed calls
/// (1-based) and saves for real on every other call, so tests can force a
/// persistence failure at an exact save boundary and then retry.
@MainActor
final class ScriptedSave {
    private(set) var calls = 0
    private let failOn: Set<Int>

    init(failOn: Set<Int>) { self.failOn = failOn }

    var save: ModelContextSave.Save {
        { [self] ctx in
            calls += 1
            if failOn.contains(calls) {
                // A real failed save processes pending changes first (cascade
                // deletes included) and only then fails. Reading the pending
                // sets does the same processing, so the rollback afterwards
                // meets the state a real failure leaves.
                _ = ctx.insertedModelsArray
                _ = ctx.changedModelsArray
                _ = ctx.deletedModelsArray
                throw ForcedSaveFailure()
            }
            try ctx.save()
        }
    }
}

extension SwiftDataTestHarness {
    /// What is actually in the store: a fresh context on the same container
    /// sees committed rows only, never the main context's pending changes.
    func persisted<T: PersistentModel>(_ type: T.Type) throws -> [T] {
        try ModelContext(container).fetch(FetchDescriptor<T>())
    }
}
