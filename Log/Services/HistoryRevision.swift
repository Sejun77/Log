import Combine
import Foundation

/// A counter that moves forward each time a change to workout history has been
/// **successfully** saved.
///
/// History's cached derivations (the calendar's workout days, the progress
/// chart and its PR markers, Analytics) recompute in `.onChange(of: workouts)`.
/// SwiftUI runs that only when the fetched `[Workout]` changes, and an in-place
/// edit of an existing workout (a logged set, a completion, a new date) leaves
/// that array equal, so those caches would keep showing stale values. Pinned by
/// `HistoryRefreshProbeTests`. Those views also recompute on `value`.
///
/// Call `didPersistChange()` only after the save succeeded: a failed save is
/// rolled back, so there is nothing new to show. Views that appear later
/// compute on appear and need no signal.
@MainActor
final class HistoryRevision: ObservableObject {
    static let shared = HistoryRevision()

    @Published private(set) var value = 0

    func didPersistChange() {
        value &+= 1
    }
}
