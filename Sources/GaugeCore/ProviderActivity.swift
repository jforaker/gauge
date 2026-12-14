import Foundation
import Darwin
import SQLite3

public enum ProviderActivity {
    public static func activeProviders(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = .now,
        isProcessRunning: (pid_t) -> Bool = Self.isProcessAlive,
        isFileLocked: (String) -> Bool = Self.isAdvisoryLocked
    ) -> Set<Provider> {
        var active = Set<Provider>()
        if isCodexWorking(environment: environment, homeDirectory: homeDirectory, now: now, isFileLocked: isFileLocked) {
            active.insert(.codex)
        }
        if isClaudeWorking(environment: environment, homeDirectory: homeDirectory, isProcessRunning: isProcessRunning) {
            active.insert(.claude)
        }
        if isAntigravityWorking(homeDirectory: homeDirectory, now: now) {
            active.insert(.antigravity)
        }
        return active
    }

    // MARK: - Codex

    static func isCodexWorking(
        environment: [String: String],
        homeDirectory: URL,
        now: Date,
        isFileLocked: (String) -> Bool
    ) -> Bool {
        let codexHome: URL = if let custom = environment["CODEX_HOME"], !custom.isEmpty {
            URL(fileURLWithPath: custom)
        } else {
            homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        }

        let locksDir = codexHome.standardizedFileURL.appendingPathComponent("thread-writer-locks", isDirectory: true)
        guard let lockFiles = try? FileManager.default.contentsOfDirectory(at: locksDir, includingPropertiesForKeys: nil) else {
            return false
        }

        let lockedThreadIDs = lockFiles.compactMap { url -> String? in
            guard url.pathExtension == "lock" else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
            return isFileLocked(url.standardizedFileURL.path) ? name : nil
        }
        guard !lockedThreadIDs.isEmpty else { return false }

        let rolloutMap = codexRolloutPaths(in: codexHome, threadIDs: lockedThreadIDs, now: now)
        for threadID in lockedThreadIDs {
            if let path = rolloutMap[threadID], isCodexRolloutInProgress(atPath: path, now: now) {
                return true
            }
            if isCodexTurnInProgressInSQLite(codexHome: codexHome, threadID: threadID, now: now) {
                return true
            }
        }
        return false
    }

    private static func codexRolloutPaths(in codexHome: URL, threadIDs: [String], now: Date) -> [String: String] {
        var paths: [String: String] = [:]
        let stateDB = codexHome.appendingPathComponent("state_5.sqlite").path
        if FileManager.default.fileExists(atPath: stateDB) {
            withReadOnlySQLite(atPath: stateDB) { db in
                let placeholders = Array(repeating: "?", count: threadIDs.count).joined(separator: ",")
                let sql = "SELECT id, rollout_path FROM threads WHERE id IN (\(placeholders));"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(stmt) }
                    for (index, id) in threadIDs.enumerated() {
                        sqlite3_bind_text(stmt, Int32(index + 1), (id as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let idPtr = sqlite3_column_text(stmt, 0),
                           let pathPtr = sqlite3_column_text(stmt, 1) {
                            let id = String(cString: idPtr)
                            let path = String(cString: pathPtr)
                            if !path.isEmpty { paths[id] = path }
                        }
                    }
                }
            }
        }

        let missing = Set(threadIDs).subtracting(paths.keys)
        guard !missing.isEmpty else { return paths }

        let sessionsDir = codexHome.appendingPathComponent("sessions", isDirectory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        var dayDirs = Set<URL>()
        for offset in -1...1 {
            if let date = calendar.date(byAdding: .day, value: offset, to: now) {
                for cal in [calendar, utcCalendar] {
                    let comps = cal.dateComponents([.year, .month, .day], from: date)
                    if let y = comps.year, let m = comps.month, let d = comps.day {
                        let dir = sessionsDir
                            .appendingPathComponent(String(format: "%04d", y), isDirectory: true)
                            .appendingPathComponent(String(format: "%02d", m), isDirectory: true)
                            .appendingPathComponent(String(format: "%02d", d), isDirectory: true)
                        dayDirs.insert(dir)
                    }
                }
            }
        }

        for dir in dayDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                let name = file.deletingPathExtension().lastPathComponent
                for threadID in missing where paths[threadID] == nil && name.hasSuffix(threadID) {
                    paths[threadID] = file.path
                }
            }
        }
        return paths
    }

    static func isCodexRolloutInProgress(atPath path: String, now: Date) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date,
              now.timeIntervalSince(modified) < 3600,
              let tail = readTail(ofFileAtPath: path, maxBytes: 131_072) else {
            return false
        }
        return isCodexRolloutTailInProgress(tail)
    }

    public static func isCodexRolloutTailInProgress(_ data: Data) -> Bool {
        // Scan raw lines from the end for lifecycle event markers without decoding
        // conversation message payloads into Swift objects or strings.
        let eventMarker = Data(#""type":"event_msg""#.utf8)
        let startedMarker = Data(#""type":"task_started""#.utf8)
        let completedMarker = Data(#""type":"task_complete""#.utf8)
        let abortedMarker = Data(#""type":"turn_aborted""#.utf8)

        var cursor = data.endIndex
        while cursor > data.startIndex {
            let lineStart: Data.Index
            if let newline = data[..<cursor].lastIndex(of: 10) {
                lineStart = data.index(after: newline)
            } else {
                lineStart = data.startIndex
            }
            let line = data[lineStart..<cursor]
            cursor = lineStart > data.startIndex ? data.index(before: lineStart) : data.startIndex

            guard !line.isEmpty, line.range(of: eventMarker) != nil else { continue }
            if line.range(of: startedMarker) != nil { return true }
            if line.range(of: completedMarker) != nil || line.range(of: abortedMarker) != nil { return false }
        }
        return false
    }

    private static func isCodexTurnInProgressInSQLite(codexHome: URL, threadID: String, now: Date) -> Bool {
        let historyDB = codexHome.appendingPathComponent("thread_history_1.sqlite").path
        guard FileManager.default.fileExists(atPath: historyDB) else { return false }
        var inProgress = false
        let cutoff = Int64(now.addingTimeInterval(-3600).timeIntervalSince1970)
        withReadOnlySQLite(atPath: historyDB) { db in
            let sql = "SELECT status, started_at FROM thread_turns WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, (threadID as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                if sqlite3_step(stmt) == SQLITE_ROW,
                   let statusPtr = sqlite3_column_text(stmt, 0) {
                    let status = String(cString: statusPtr)
                    let startedAt = sqlite3_column_int64(stmt, 1)
                    inProgress = (status == "inProgress") && (startedAt == 0 || startedAt >= cutoff)
                }
            }
        }
        return inProgress
    }

    // MARK: - Claude

    static func isClaudeWorking(
        environment: [String: String],
        homeDirectory: URL,
        isProcessRunning: (pid_t) -> Bool
    ) -> Bool {
        let claudeHome: URL = if let custom = environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            URL(fileURLWithPath: custom)
        } else {
            homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        }
        let sessionsDir = claudeHome.appendingPathComponent("sessions", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil) else {
            return false
        }
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  isClaudeSessionDataWorking(data, isProcessRunning: isProcessRunning) else {
                continue
            }
            return true
        }
        return false
    }

    public static func isClaudeSessionDataWorking(_ data: Data, isProcessRunning: (pid_t) -> Bool) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pidNumber = object["pid"] as? Int,
              pidNumber > 0,
              isProcessRunning(pid_t(pidNumber)),
              let status = (object["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !status.isEmpty else {
            return false
        }
        return status != "idle" && status != "exited" && status != "stopped" && status != "terminated"
    }

    // MARK: - Antigravity

    static func isAntigravityWorking(homeDirectory: URL, now: Date) -> Bool {
        for dbURL in antigravitySummaryDatabases(homeDirectory: homeDirectory) {
            if isAntigravitySummaryDatabaseWorking(atPath: dbURL.path, now: now) {
                return true
            }
        }
        return false
    }

    public static func antigravitySummaryDatabases(homeDirectory: URL) -> [URL] {
        var candidates: [URL] = [
            homeDirectory.appendingPathComponent(".gemini/antigravity/conversation_summaries.db"),
            homeDirectory.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db")
        ]
        let t3Antigravity = homeDirectory.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
        if let accounts = try? FileManager.default.contentsOfDirectory(at: t3Antigravity, includingPropertiesForKeys: nil) {
            for account in accounts {
                candidates.append(account.appendingPathComponent("antigravity-acp/conversation_summaries.db"))
            }
        }
        return candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func isAntigravitySummaryDatabaseWorking(atPath path: String, now: Date) -> Bool {
        let walPath = path + "-wal"
        let freshestDate = [path, walPath].compactMap { candidate -> Date? in
            (try? FileManager.default.attributesOfItem(atPath: candidate))?[.modificationDate] as? Date
        }.max()
        if let freshestDate, now.timeIntervalSince(freshestDate) > 1800 {
            return false
        }

        var working = false
        withReadOnlySQLite(atPath: path) { db in
            let sql = """
            SELECT status, not_fully_idle FROM conversation_summaries
            WHERE killed = 0 AND (status = 'CASCADE_RUN_STATUS_RUNNING' OR not_fully_idle = 1)
            LIMIT 1;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    working = true
                }
            }
        }
        return working
    }

    // MARK: - Helpers

    public static func watchedDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let codexHome = (environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) })
            ?? homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        let claudeHome = (environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) })
            ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)

        var dirs: [URL] = [
            codexHome,
            codexHome.appendingPathComponent("thread-writer-locks", isDirectory: true),
            claudeHome.appendingPathComponent("sessions", isDirectory: true),
            homeDirectory.appendingPathComponent(".gemini/antigravity", isDirectory: true),
            homeDirectory.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        ]

        let t3Antigravity = homeDirectory.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
        if let accounts = try? FileManager.default.contentsOfDirectory(at: t3Antigravity, includingPropertiesForKeys: nil) {
            for account in accounts {
                dirs.append(account.appendingPathComponent("antigravity-acp", isDirectory: true))
            }
        }
        return dirs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    @_silgen_name("flock")
    private static func sys_flock(_ fd: Int32, _ operation: Int32) -> Int32

    public static func isAdvisoryLocked(_ path: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if sys_flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = sys_flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN
    }

    private static func readTail(ofFileAtPath path: String, maxBytes: Int) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let offset = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: offset)
        return try? handle.readToEnd()
    }

    private static func withReadOnlySQLite(atPath path: String, _ body: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 50)
        body(db)
    }
}
