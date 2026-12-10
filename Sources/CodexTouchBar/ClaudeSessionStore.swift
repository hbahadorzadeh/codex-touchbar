import Foundation

enum ClaudeSessionStore {
    static func sessions() -> [CodexSession] {
        let claudePath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/claude").path
        guard FileManager.default.isExecutableFile(atPath: claudePath) else {
            DebugLog.write("Claude scan: CLI not found at \(claudePath)")
            return []
        }
        guard let result = SessionStore.runCommand(claudePath, arguments: ["agents", "--json"], timeout: 3), result.status == 0 else {
            DebugLog.write("Claude scan: claude agents --json failed")
            return []
        }
        guard let json = try? JSONSerialization.jsonObject(with: result.data) else {
            DebugLog.write("Claude scan: invalid JSON")
            return []
        }

        let records: [[String: Any]]
        if let array = json as? [[String: Any]] { records = array }
        else if let object = json as? [String: Any], let array = object["sessions"] as? [[String: Any]] { records = array }
        else { records = [] }

        let sessions = records.compactMap { record -> CodexSession? in
            let directory = string(record, keys: ["cwd", "projectPath", "directory", "baseDir"]) ?? "~"
            let id = string(record, keys: ["sessionId", "session_id", "id"]) ?? UUID().uuidString
            let title = string(record, keys: ["title", "name", "displayTitle", "display_title"])
            let rawState = (string(record, keys: ["status", "state"]) ?? "idle").lowercased()
            let state: SessionState = ["running", "active", "working", "in_progress", "inprogress"].contains(rawState) ? .active : .idle
            return CodexSession(provider: .claude, sessionID: id, pid: 0, command: "claude", directory: directory, state: state, started: "", displayTitle: title, subagents: [])
        }
        DebugLog.write("Claude scan: found \(sessions.count) active sessions")
        return sessions
    }

    private static func string(_ record: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = record[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }
}
