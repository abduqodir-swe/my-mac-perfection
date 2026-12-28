import AppKit
import Core

/// Вопрос после падения. Системное окно, а не своё: программа только что упала, и чем меньше нашего кода
/// между человеком и отчётом, тем вернее он дойдёт.
enum CrashPrompt {
    static var promise: String {
        String(localized: "Хранятся не дольше 90 дней, третьим лицам не передаются.")
    }
    static var details: String {
        String(localized: "В отчёте: модель Mac, версии macOS и программы, место падения, какие модули работали и что было перед ним. Буфера обмена, снимков, данных лица, названий окон и твоего имени в нём нет.")
    }

    /// Прошлые падения: отправить с согласия, а без него — спросить.
    static func handle(module: String?) async {
        let reports = CrashReports.shared
        guard reports.consent != .never else { return }
        let list = await reports.pending(module: module)
        if list.isEmpty {
            // Не ушедшее в прошлый раз — в фоне, запуск не ждёт.
            Task { await reports.flush() }
            if CrashReports.previousRunBroke { lookAgain(module: module) }
            return
        }
        if reports.consent == .always {
            await reports.send(list)
        } else if ask(list) {
            let sent = await reports.send(list)
            Toasts.shared.show(sent ? String(localized: "Отчёт отправлен, спасибо") : String(localized: "Нет связи: отчёт уйдёт при следующем запуске"),
                               symbol: sent ? "checkmark.circle.fill" : "wifi.slash", tint: sent ? Palette.success : Palette.warning)
        } else {
            reports.markHandled(list)
        }
    }

    /// macOS пишет файл падения не сразу: на большой программе бывает и 20 с. Заглядываем, пока не появится.
    private static func lookAgain(module: String?) {
        Task {
            for _ in 0..<18 {
                try? await Task.sleep(for: .seconds(5))
                if await CrashReports.shared.pending(module: module).isEmpty { continue }
                await handle(module: module)
                return
            }
        }
    }

    static func makeAlert(always: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Программа неожиданно закрылась")
        alert.informativeText = String(localized: "Отправить отчёт разработчику, чтобы это исправить?") + "\n\n" + details + "\n\n"
            + String(localized: "Отчёт хранится не дольше 90 дней и не передаётся третьим лицам.")
        alert.addButton(withTitle: String(localized: "Отправить"))
        alert.addButton(withTitle: String(localized: "Не отправлять")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Показать отчёт"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Отправлять всегда")
        alert.suppressionButton?.state = always ? .on : .off
        return alert
    }

    /// true — «Отправить». Галочка переводит согласие во «Всегда» только вместе с отправкой.
    private static func ask(_ list: [CrashPayload]) -> Bool {
        var always = false, first = true
        while true {
            let alert = makeAlert(always: always)
            // После «Показать отчёт» вопрос остаётся на виду, но не отбирает фокус у открытого отчёта.
            if first { NSApp.activate(ignoringOtherApps: true) } else { alert.window.level = .floating }
            first = false
            let answer = alert.runModal()
            always = alert.suppressionButton?.state == .on
            switch answer {
            case .alertFirstButtonReturn:
                if always { CrashReports.shared.consent = .always }
                return true
            case .alertThirdButtonReturn:
                show(list)
            default:
                return false
            }
        }
    }

    /// Открыть отчёт как есть: тот же JSON, что уйдёт на сервер.
    private static func show(_ list: [CrashPayload]) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(String(localized: "Отчёт о падении") + ".txt")
        try? list.map(\.readable).joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}
