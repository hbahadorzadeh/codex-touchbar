import Foundation

enum CodexAppServerStore {
    static func sessions() -> [CodexSession] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let releases = home.appendingPathComponent(".codex/packages/app-server-daemon/releases")
        let codex = (try? FileManager.default.contentsOfDirectory(at: releases, includingPropertiesForKeys: nil))?
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { $0.appendingPathComponent("bin/codex").path }
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            ?? ""
        let socket = home.appendingPathComponent(".codex/app-server-control/app-server-control.sock").path
        guard FileManager.default.isExecutableFile(atPath: codex), FileManager.default.fileExists(atPath: socket) else {
            DebugLog.write("Codex app-server: proxy or socket unavailable")
            return []
        }

        let requests: [[String: Any]] = [
            ["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "codex-touchbar", "title": "Codex Touch Bar", "version": "0.1.0"],
                "capabilities": ["experimentalApi": true]
            ]],
            ["method": "initialized"],
            ["id": 2, "method": "thread/list", "params": ["limit": 100, "archived": false]]
        ]
        let data = requests.compactMap { try? JSONSerialization.data(withJSONObject: $0) }
            .map { $0 + Data([10]) }
            .reduce(into: Data(), { $0.append($1) })
        guard let result = SessionStore.runCommandWithInput(codex, arguments: ["app-server", "proxy", "--sock", socket], input: data, timeout: 3) else {
            DebugLog.write("Codex app-server: proxy request failed")
            return []
        }

        let responses = result.data.split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
        guard let response = responses.first(where: { ($0["id"] as? Int) == 2 }),
              let payload = response["result"] as? [String: Any] else {
            DebugLog.write("Codex app-server: no thread/list response (exit=\(result.status))")
            return []
        }
        let threads = (payload["data"] as? [[String: Any]]) ?? (payload["threads"] as? [[String: Any]]) ?? []
        return threads.compactMap { thread in
            guard let id = string(thread, keys: ["id", "threadId"]),
                  let cwd = string(thread, keys: ["cwd"]), !cwd.isEmpty else { return nil }
            let title = string(thread, keys: ["title", "name"])
            let status = (thread["status"] as? [String: Any])?["type"] as? String ?? "idle"
            let state: SessionState = status == "active" ? .active : .idle
            return CodexSession(provider: .codex, sessionID: id, pid: 0, command: "codex app-server", directory: cwd, state: state, started: "", displayTitle: title, subagents: [])
        }
    }

    private static func string(_ record: [String: Any], keys: [String]) -> String? {
        for key in keys { if let value = record[key] as? String, !value.isEmpty { return value } }
        return nil
    }
}
