import Foundation

/// A workout's sets in the order they were performed, across exercises.
///
/// Uses `SetLog.sequence` only when **every** set has one. Otherwise, as for
/// every existing workout, it falls back to `timestamp`. Ties keep the input
/// order. Not mixing the two keys keeps the result predictable when a workout
/// holds both kinds of set.
enum SetSequence {
    static func chronological(_ logs: [SetLog]) -> [SetLog] {
        let useSequence = !logs.isEmpty && logs.allSatisfy { $0.sequence != nil }
        return logs.enumerated().sorted { a, b in
            if useSequence, let x = a.element.sequence, let y = b.element.sequence, x != y {
                return x < y
            }
            if !useSequence, a.element.timestamp != b.element.timestamp {
                return a.element.timestamp < b.element.timestamp
            }
            return a.offset < b.offset
        }.map(\.element)
    }
}
