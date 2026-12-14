import XCTest
import SQLite3
@testable import GaugeCore

final class ProviderActivityTests: XCTestCase {
    func testCodexRolloutTailDetectsInProgressAndCompletion() {
        let running = """
        {"timestamp":"2026-12-13T07:59:13.572Z","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"2026-12-13T07:59:14.100Z","type":"response_item","payload":{"type":"message"}}
        """.data(using: .utf8)!
        XCTAssertTrue(ProviderActivity.isCodexRolloutTailInProgress(running))

        let completed = """
        {"timestamp":"2026-12-13T07:59:13.572Z","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"2026-12-13T07:59:15.295Z","type":"event_msg","payload":{"type":"task_complete"}}
        """.data(using: .utf8)!
        XCTAssertFalse(ProviderActivity.isCodexRolloutTailInProgress(completed))

        let aborted = """
        {"timestamp":"2026-12-13T07:59:13.572Z","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"2026-12-13T07:59:15.295Z","type":"event_msg","payload":{"type":"turn_aborted"}}
        """.data(using: .utf8)!
        XCTAssertFalse(ProviderActivity.isCodexRolloutTailInProgress(aborted))
    }

    func testCodexEndToEndRequiresHeldLockAndActiveTurn() throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let codexHome = tempHome.appendingPathComponent(".codex", isDirectory: true)
        let locksDir = codexHome.appendingPathComponent("thread-writer-locks", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1797148800)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = utc.dateComponents([.year, .month, .day], from: now)
        let dayDir = codexHome
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(String(format: "%04d", comps.year!), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", comps.month!), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", comps.day!), isDirectory: true)

        try FileManager.default.createDirectory(at: locksDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

        let threadID = "01a26e69-a139-78a0-8417-431e974bea1c"
        let lockFile = locksDir.appendingPathComponent("\(threadID).lock")
        try Data().write(to: lockFile)

        let rolloutFile = dayDir.appendingPathComponent("rollout-2026-12-13T08-00-00-\(threadID).jsonl")
        try """
        {"timestamp":"2026-12-13T07:59:59.000Z","type":"event_msg","payload":{"type":"task_started"}}
        """.write(to: rolloutFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutFile.path)

        XCTAssertTrue(ProviderActivity.activeProviders(
            environment: ["CODEX_HOME": codexHome.path],
            homeDirectory: tempHome,
            now: now,
            isProcessRunning: { _ in false },
            isFileLocked: { URL(fileURLWithPath: $0).standardizedFileURL.path == lockFile.standardizedFileURL.path }
        ).contains(.codex))

        // If the lock is not held (e.g. crashed process), it must not report working.
        XCTAssertFalse(ProviderActivity.activeProviders(
            environment: ["CODEX_HOME": codexHome.path],
            homeDirectory: tempHome,
            now: now,
            isProcessRunning: { _ in false },
            isFileLocked: { _ in false }
        ).contains(.codex))
    }

    func testClaudeSessionChecksLivePIDAndNonIdleStatus() {
        let running = #"{"pid":4242,"status":"working"}"#.data(using: .utf8)!
        XCTAssertTrue(ProviderActivity.isClaudeSessionDataWorking(running, isProcessRunning: { $0 == 4242 }))
        XCTAssertFalse(ProviderActivity.isClaudeSessionDataWorking(running, isProcessRunning: { _ in false }))

        let idle = #"{"pid":4242,"status":"idle"}"#.data(using: .utf8)!
        XCTAssertFalse(ProviderActivity.isClaudeSessionDataWorking(idle, isProcessRunning: { $0 == 4242 }))
    }

    func testAntigravitySummaryDatabaseDetectsRunningConversation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            status TEXT NOT NULL DEFAULT '',
            not_fully_idle NUMERIC NOT NULL DEFAULT 0,
            killed NUMERIC NOT NULL DEFAULT 0
        );
        INSERT INTO conversation_summaries VALUES ('c1', 'CASCADE_RUN_STATUS_IDLE', 0, 0);
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        let now = Date()
        XCTAssertFalse(ProviderActivity.isAntigravitySummaryDatabaseWorking(atPath: dbPath, now: now))

        XCTAssertEqual(sqlite3_exec(db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_RUNNING', not_fully_idle = 1 WHERE conversation_id = 'c1';", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(ProviderActivity.isAntigravitySummaryDatabaseWorking(atPath: dbPath, now: now))
    }
}
