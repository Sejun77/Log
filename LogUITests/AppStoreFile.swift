import Foundation
import SQLite3
import XCTest

/// The app's own store file, opened from the test process. It shows what is
/// really saved, and makes the app's saves fail for real, without any hook in
/// the app: a trigger in the file rejects the write.
///
/// Simulator only, like the tests that use it: they launch with
/// `--ui-testing`, which wipes the store.
struct AppStoreFile {
    private let path: String

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// The store used last, next to this test runner's own data container.
    init() throws {
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let files = try FileManager.default
            .contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)
            .map { $0.appendingPathComponent("Library/Application Support/default.store") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        func modified(_ url: URL) -> Date {
            let wal = URL(fileURLWithPath: url.path + "-wal")
            return (try? wal.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
        }
        guard let newest = files.max(by: { modified($0) < modified($1) }) else {
            throw Failure(description: "no app store next to \(NSHomeDirectory())")
        }
        path = newest.path
    }

    /// Runs `sql` and returns its rows as text ("" for NULL).
    @discardableResult
    func run(_ sql: String) throws -> [[String]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw Failure(description: "can't open \(path)")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure(description: String(cString: sqlite3_errmsg(db)) + ": " + sql)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map {
                    sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE:
                return rows
            default:
                throw Failure(description: String(cString: sqlite3_errmsg(db)) + ": " + sql)
            }
        }
    }

    /// Every save that does `event` on `table` fails until `allowWrites`, with
    /// an ordinary SQLite error. (A trigger's own `RAISE` is a constraint
    /// error, which Core Data takes for a merge conflict it can't resolve and
    /// traps on.)
    func rejectWrites(_ event: String, on table: String) throws {
        try run("""
            CREATE TRIGGER UITEST_REJECT BEFORE \(event) ON \(table)
            BEGIN INSERT INTO UITEST_NO_SUCH_TABLE VALUES (1); END
            """)
    }

    func allowWrites() throws { try run("DROP TRIGGER IF EXISTS UITEST_REJECT") }

    // MARK: What is saved

    /// The latest workout's exercises: name, status, sets logged.
    func items() throws -> [String] {
        try run("""
            SELECT i.ZEXERCISENAMESNAPSHOT, i.ZSTATUSRAW,
              (SELECT COUNT(*) FROM ZSETLOG s WHERE s.Z15SETLOGS = i.Z_PK)
            FROM ZWORKOUTITEM i WHERE i.Z14ITEMS = (SELECT MAX(Z_PK) FROM ZWORKOUT)
            ORDER BY i.ZSESSIONORDER, i.Z_PK
            """).map { $0.joined(separator: " ") }
    }

    /// The latest workout's sets: exercise, kind, index, drop, reps, in their
    /// recorded sequence.
    func sets() throws -> [String] {
        try run("""
            SELECT i.ZEXERCISENAMESNAPSHOT, s.ZKINDRAW, s.ZINDEXINEXERCISE,
              COALESCE(s.ZSUBINDEX, '-'), s.ZREPS
            FROM ZSETLOG s JOIN ZWORKOUTITEM i ON i.Z_PK = s.Z15SETLOGS
            WHERE i.Z14ITEMS = (SELECT MAX(Z_PK) FROM ZWORKOUT)
            ORDER BY s.ZSEQUENCE, s.ZTIMESTAMP
            """).map { $0.joined(separator: " ") }
    }

    /// The routine: block, exercise and planned sets, in order.
    func routine() throws -> [String] {
        try run("""
            SELECT b.ZORDER, e.ZNAME, p.ZSETS FROM ZROUTINEEXERCISE r
            JOIN ZROUTINEBLOCK b ON b.Z_PK = r.Z5EXERCISES
            JOIN ZEXERCISE e ON e.Z_PK = r.ZEXERCISE
            JOIN ZSLOTPRESCRIPTION p ON p.Z_PK = r.ZPRESCRIPTION
            ORDER BY b.ZORDER, r.ZORDER
            """).map { $0.joined(separator: " ") }
    }

    func count(_ table: String) throws -> Int {
        Int(try run("SELECT COUNT(*) FROM \(table)").first?.first ?? "") ?? -1
    }

    /// Records attached to nothing: exercise entries without a workout, sets
    /// without an entry, plan snapshots without one.
    func disconnected() throws -> [Int] {
        try [
            "SELECT COUNT(*) FROM ZWORKOUTITEM WHERE Z14ITEMS IS NULL",
            "SELECT COUNT(*) FROM ZSETLOG WHERE Z15SETLOGS IS NULL OR Z15SETLOGS NOT IN (SELECT Z_PK FROM ZWORKOUTITEM)",
            "SELECT COUNT(*) FROM ZPLANNEDPRESCRIPTIONSNAPSHOT WHERE Z_PK NOT IN (SELECT ZPLANNEDPRESCRIPTIONSNAPSHOT FROM ZWORKOUTITEM WHERE ZPLANNEDPRESCRIPTIONSNAPSHOT IS NOT NULL)",
        ].map { Int(try run($0).first?.first ?? "") ?? -1 }
    }

    /// Unfinished workouts and the app's state, e.g. "1 active".
    func session() throws -> String {
        let open = try run("SELECT COUNT(*) FROM ZWORKOUT WHERE ZCOMPLETEDAT IS NULL")
        let state = try run("SELECT ZWORKOUTSTATERAW FROM ZAPPSTATE")
        return "\(open.first?.first ?? "?") \(state.first?.first ?? "?")"
    }
}
