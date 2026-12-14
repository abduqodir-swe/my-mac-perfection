import Foundation
import os

/// Подключение хуков Claude Code и Codex. Хук — маленький shell-скрипт: каждое событие агента он кладёт
/// отдельным файлом во «входящие» острова (остров забирает и удаляет). Ничего не блокирует; пока остров
/// не запущен, скрипт ничего не пишет. Наши записи дописываются к чужим хукам; нечитаемый файл настроек
/// не трогаем, оригинал один раз копируется рядом (.mmp-backup).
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
    /// Метка «остров запущен»: PID приложения. Без живого PID скрипт ничего не пишет.
    static var marker: URL { base.appendingPathComponent("agent-app.pid") }

    static let scriptText = #"""
    #!/bin/sh
    # My Mac Perfection: событие AI-агента → файл во «входящих» острова. Всегда завершается успешно.
    # Пишет, только пока остров запущен, и берёт из события лишь нужные поля.
    AGENT="$1"; EVENT="$2"
    BASE="$HOME/Library/Application Support/MyMacPerfection"
    DIR="$BASE/agent-events"
    PID=
    read -r PID 2>/dev/null < "$BASE/agent-app.pid"
    case "$PID" in ''|*[!0-9]*) cat >/dev/null 2>&1; exit 0 ;; esac
    kill -0 "$PID" 2>/dev/null || { cat >/dev/null 2>&1; exit 0; }
    [ -d "$DIR" ] || mkdir -p "$DIR" 2>/dev/null
    if [ -x /usr/bin/jq ]; then
      # Один jq на событие: нужные поля, время и приложение — вместо десятка процессов.
      OUT=$(/usr/bin/jq -Rsr --arg a "$AGENT" --arg e "$EVENT" --arg app "${__CFBundleIdentifier:-}" '(fromjson? // {}) as $raw | (if ($raw|type) == "object" then $raw else {} end) as $p | (["session_id","sessionId","cwd"] + (if $e == "PreToolUse" or $e == "PostToolUse" or $e == "PermissionRequest" then ["tool_name"] elif $e == "Notification" then ["message"] else [] end)) as $keys | (reduce $keys[] as $k ({}; ($p[$k] | type) as $t | if $t == "string" or $t == "number" or $t == "boolean" then . + {($k): ($p[$k] | tostring)} else . end)) as $pl | (now | floor) as $t | "\($t) " + ({agent: $a, event: $e, at: $t, app: ($app | explode | map(select((. >= 48 and . <= 57) or (. >= 65 and . <= 90) or (. >= 97 and . <= 122) or . == 46 or . == 45)) | implode), payload: $pl} | tojson)' 2>/dev/null)
      TS=${OUT%% *}
      JSON=${OUT#* }
      case "$TS" in ''|*[!0-9]*) exit 0 ;; esac
      TMP="$DIR/.$TS.$$.tmp"
      printf '%s' "$JSON" > "$TMP" 2>/dev/null || exit 0
      mv "$TMP" "$DIR/$TS.$$.json" 2>/dev/null
      exit 0
    fi
    PAYLOAD=$(cat 2>/dev/null)
    TS=$(date +%s)
    TMP="$DIR/.$TS.$$.tmp"
    APP=$(printf '%s' "${__CFBundleIdentifier:-}" | tr -cd 'A-Za-z0-9.-')
    printf '{"agent":"%s","event":"%s","at":%s,"app":"%s","payload":{}}' "$AGENT" "$EVENT" "$TS" "$APP" > "$TMP" 2>/dev/null || exit 0
    KEYS="session_id sessionId cwd"
    case "$EVENT" in
      PreToolUse|PostToolUse|PermissionRequest) KEYS="$KEYS tool_name" ;;
      Notification) KEYS="$KEYS message" ;;
    esac
    for K in $KEYS; do
      V=$(printf '%s' "$PAYLOAD" | /usr/bin/plutil -extract "$K" raw -o - - 2>/dev/null) &&
        /usr/bin/plutil -insert "payload.$K" -string "$V" "$TMP" >/dev/null 2>&1
    done
    mv "$TMP" "$DIR/$TS.$$.json" 2>/dev/null
    # Старше 10 минут остров уже не покажет.
    find "$DIR" -maxdepth 1 -type f \( -name '*.json' -o -name '.*.tmp' \) -mmin +10 -delete 2>/dev/null
    exit 0
    """#

    /// Положить скрипт на место (при подключении и при запуске острова — вдруг обновился).
    static func installScript() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try scriptText.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    /// Остров запущен/остановлен: метка с PID для скрипта.
    static func markRunning(_ on: Bool) {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        if on {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try? pid.write(to: marker, atomically: true, encoding: .utf8)
        } else if (try? String(contentsOf: marker, encoding: .utf8)) == pid {
            // Метку второй копии приложения не трогаем.
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// Хоть один агент ссылается на наш скрипт (по тексту файла — даже если он не разбирается).
    static var anyReferencesScript: Bool {
        Agent.allCases.contains { agent in
            (try? String(contentsOf: agent.settings, encoding: .utf8))?.contains("MyMacPerfection/agent-hook.sh") == true
        }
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
        // Сначала разобрать файл: нечитаемый не трогаем вовсе.
        var root = try parsed(agent) ?? [:]
        if root["hooks"] != nil, !(root["hooks"] is [String: Any]) { throw HookError.shape(agent.settings) }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in agent.events {
            if hooks[event] != nil, !(hooks[event] is [[String: Any]]) { throw HookError.shape(agent.settings) }
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.removeAll { ($0["hooks"] as? [Any])?.contains(where: isOurs) == true }
            groups.append(["hooks": [["type": "command", "command": command(agent, event), "timeout": 5]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try installScript()
        try write(agent, root)
    }

    static func uninstall(_ agent: Agent) throws {
        if var root = try parsed(agent), var hooks = root["hooks"] as? [String: Any] {
            for (event, value) in hooks {
                guard var groups = value as? [[String: Any]] else { continue }
                groups.removeAll { ($0["hooks"] as? [Any])?.contains(where: isOurs) == true }
                hooks[event] = groups.isEmpty ? nil : groups
            }
            root["hooks"] = hooks
            try write(agent, root)
        }
        // Больше никто не зовёт скрипт — убрать его и «входящие».
        if !anyReferencesScript {
            try? FileManager.default.removeItem(at: script)
            try? FileManager.default.removeItem(at: inbox)
        }
    }

    /// Ошибки подключения — текст для настроек.
    enum HookError: LocalizedError {
        case unreadable(URL), invalid(URL), shape(URL)

        var errorDescription: String? {
            switch self {
            case .unreadable(let url):
                String(localized: "Файл \((url.path as NSString).abbreviatingWithTildeInPath) не читается. Ничего не изменено.")
            case .invalid(let url):
                String(localized: "Файл \((url.path as NSString).abbreviatingWithTildeInPath) не разобран как JSON. Ничего не изменено.")
            case .shape(let url):
                String(localized: "В файле \((url.path as NSString).abbreviatingWithTildeInPath) раздел hooks неожиданного вида. Ничего не изменено.")
            }
        }
    }

    private static func read(_ agent: Agent) -> [String: Any]? {
        try? parsed(agent)
    }

    /// Настройки агента: nil — файла нет; файл есть, но не разбирается — ошибка (писать нельзя).
    private static func parsed(_ agent: Agent) throws -> [String: Any]? {
        let url = agent.settings
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { throw HookError.unreadable(url) }
        // Пустой файл — как пустые настройки.
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HookError.invalid(url) }
        return root
    }

    private static func write(_ agent: Agent, _ root: [String: Any]) throws {
        let fm = FileManager.default
        // Файл-ссылку (настройки в репозитории) не подменяем: пишем по ней.
        let url = agent.settings.resolvingSymlinksInPath()
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var attributes: [FileAttributeKey: Any] = [:]
        if fm.fileExists(atPath: url.path) {
            // Копия оригинала — только первая: так в ней всегда файл до наших правок.
            let backup = agent.settings.appendingPathExtension("mmp-backup")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
            if let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] { attributes[.posixPermissions] = mode }
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
        try data.write(to: url, options: .atomic)
        if !attributes.isEmpty { try? fm.setAttributes(attributes, ofItemAtPath: url.path) }
    }
}
