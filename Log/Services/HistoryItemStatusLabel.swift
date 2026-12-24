import Foundation

// ======================================================
// MARK: - History item status label
// ======================================================

/// The status line History shows under an exercise, as a localization key.
///
/// - No logged sets: **"Skipped"** for an item Finish recorded as skipped
///   (P3), **"No sets logged"** for a legacy empty item (no status), as
///   before.
/// - Logged sets: **"Partially Completed"** for a partial item; nothing for a
///   completed item or a legacy one, which read exactly as before.
///
/// Extracted from `HistoryView` so the rule is assertable without a SwiftUI
/// host. The keys are rendered through `LocalizedStringKey`, so they carry
/// manual entries in the string catalog (en/ko).
enum HistoryItemStatusLabel {

    static func key(for item: WorkoutItem) -> String? {
        key(status: item.status, hasLoggedSets: !item.setLogs.isEmpty)
    }

    static func key(status: WorkoutItemStatus?, hasLoggedSets: Bool) -> String? {
        guard hasLoggedSets else {
            return status == .skipped ? "Skipped" : "No sets logged"
        }
        return status == .partial ? "Partially Completed" : nil
    }
}
