import Foundation
import os

/// Подключение хуков Claude Code и Codex. Хук — маленький shell-скрипт: каждое событие агента он кладёт
/// отдельным файлом во «входящие» острова (остров забирает и удаляет). Ничего не блокирует и не теряется,
/// даже если приложение закрыто. Наши записи дописываются к чужим хукам, файл настроек перед записью
/// копируется рядом (.mmp-backup).
nonisolated enum AgentHooks {
    enum Agent: String, CaseIterable {
        case claude, codex

        var title: String { self == .claude ? "Claude Code" : "Codex" }

        /// Файл хуков агента.
        var settings: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return self == .claude ? home.appendingPathComponent(".claude/settings.json")
                : home.appendingPathComponent(".codex/hooks.json")
        }

        /// Какие события слушаем.
        var events: [String] {
            ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
             "Notification", "Stop", "SessionEnd"]
        }
    }

    /// Общая папка обеих копий приложения (стабильной и dev): хуки работают с любой.
    static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MyMacPerfection", isDirectory: true)
    }
    static var inbox: URL { base.appendingPathComponent("agent-events", isDirectory: true) }
    static var script: URL { base.appendingPathComponent("agent-hook.sh") }

    static let scriptText = """
    #!/bin/sh
    # My Mac Perfection: событие AI-агента → файл во «входящих» острова. Всегда завершается успешно.
    AGENT="$1"; EVENT="$2"
    DIR="$HOME/Library/Application Support/MyMacPerfection/agent-events"
    mkdir -p "$DIR" 2>/dev/null
    PAYLOAD=$(cat 2>/dev/null)
    TS=$(date +%s)
    TMP="$DIR/.$TS.$$.tmp"
    {
      printf '{"agent":"%s","event":"%s","at":%s,"app":"%s","term":"%s","payload":' "$AGENT" "$EVENT" "$TS" "${__CFBundleIdentifier:-}" "${TERM_PROGRAM:-}"
      if [ -n "$PAYLOAD" ]; then printf '%s' "$PAYLOAD"; else printf 'null'; fi
      printf '}\\n'
    } > "$TMP" 2>/dev/null && mv "$TMP" "$DIR/$TS.$$.json" 2>/dev/null
    exit 0
    """

    /// Положить скрипт на место (каждый запуск — вдруг обновился).
    static func installScript() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try scriptText.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    private static func command(_ agent: Agent, _ event: String) -> String {
        "\"\(script.path)\" \(agent.rawValue) \(event)"
    }

    private static func isOurs(_ hook: Any) -> Bool {
        ((hook as? [String: Any])?["command"] as? String)?.contains("MyMacPerfection/agent-hook.sh") == true
    }

    /// Подключены ли наши хуки у агента.
    static func isInstalled(_ agent: Agent) -> Bool {
        guard let root = read(agent), let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { groups in
            (groups as? [[String: Any]])?.contains { ($0["hooks"] as? [Any])?.contains(where: isOurs) == true } == true
        }
    }

    /// Агент установлен (есть его папка).
    static func isAvailable(_ agent: Agent) -> Bool {
        FileManager.default.fileExists(atPath: agent.settings.deletingLastPathComponent().path)
    }

    static func install(_ agent: Agent) throws {
        try installScript()
        var root = read(agent) ?? [:]
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in agent.events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.removeAll { ($0["hooks"] as? [Any])?.contains(where: isOurs) == true }
            groups.append(["hooks": [["type": "command", "command": command(agent, event), "timeout": 5]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try write(agent, root)
    }

    static func uninstall(_ agent: Agent) throws {
        guard var root = read(agent), var hooks = root["hooks"] as? [String: Any] else { return }
        for (event, value) in hooks {
            guard var groups = value as? [[String: Any]] else { continue }
            groups.removeAll { ($0["hooks"] as? [Any])?.contains(where: isOurs) == true }
            hooks[event] = groups.isEmpty ? nil : groups
        }
        root["hooks"] = hooks
        try write(agent, root)
    }

    private static func read(_ agent: Agent) -> [String: Any]? {
        guard let data = try? Data(contentsOf: agent.settings) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func write(_ agent: Agent, _ root: [String: Any]) throws {
        let fm = FileManager.default
        let url = agent.settings
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("mmp-backup")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: url, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }
}
