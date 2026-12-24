import Foundation

/// How much of a workout's exercise was done, recorded at Finish.
///
/// Stored as `WorkoutItem.statusRaw`. Nil (every existing item) means no status
/// was recorded, and History presents the item exactly as before.
enum WorkoutItemStatus: String, Codable, CaseIterable {
    /// Every prescribed set was logged.
    case completed
    /// Some, but fewer than the prescribed sets were logged.
    case partial
    /// No sets were logged.
    case skipped
}
