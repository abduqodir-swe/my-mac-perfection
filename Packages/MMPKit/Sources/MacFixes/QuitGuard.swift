import AppKit
import Core
import SwiftUI
import os

/// Раздел Mac Fixes «Защита от ⌘Q и ⌘W»: случайное нажатие не закрывает приложение или окно.
/// Режимы: удержание (кольцо заполняется, по окончании — выход) или двойное нажатие.
/// Выход — штатный `terminate()`, поэтому вопросы «Сохранить изменения?» остаются.
final class QuitGuard {
    nonisolated deinit {}
    enum Mode: String, CaseIterable { case hold, double }

    static let doubleWindow: Double = 0.6
    private static let excluded: Set<String> = ["com.apple.finder"]

    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")
    private let hud = QuitGuardHUD()

    /// Коды здесь — физические: отпускание приходит с тем же кодом, что и нажатие.
    private var holding: (key: Int64, app: NSRunningApplication)?
    private var holdWork: DispatchWorkItem?
    private var lastPress: (key: Int64, pid: pid_t, at: Date)?
    private var swallowUp: Set<Int64> = []

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    func reset() {
        holdWork?.cancel(); holdWork = nil
        holding = nil; lastPress = nil; swallowUp = []
        hud.hide()
    }

    // MARK: Настройки

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("quit.enabled")
    static let quitModeKey = ModuleDefaults(moduleID: "macfixes").key("quit.qMode")
    static let closeOnKey = ModuleDefaults(moduleID: "macfixes").key("quit.wEnabled")
    static let closeModeKey = ModuleDefaults(moduleID: "macfixes").key("quit.wMode")
    static let holdKey = ModuleDefaults(moduleID: "macfixes").key("quit.holdSeconds")

    var isEnabled: Bool { defaults.value("quit.enabled") as? Bool ?? true }
    private var quitMode: Mode { Mode(rawValue: defaults.value("quit.qMode") as? String ?? "") ?? .hold }
    private var closeEnabled: Bool { defaults.value("quit.wEnabled") as? Bool ?? false }
    private var closeMode: Mode { Mode(rawValue: defaults.value("quit.wMode") as? String ?? "") ?? .hold }
    private var holdSeconds: Double { defaults.value("quit.holdSeconds") as? Double ?? 0.8 }

    // MARK: Перехват

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        let code = event.getIntegerValueField(.keyboardEventKeycode)

        if type == .keyUp {
            guard swallowUp.remove(code) != nil else { return .pass }
            if let h = holding, h.key == code {
                // Отпустили раньше времени — ничего не закрываем.
                holdWork?.cancel(); holdWork = nil
                holding = nil
                hud.release()
            }
            return .swallow
        }

        let mods = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        guard mods == [.maskCommand] else { return .pass }
        // Автоповтор при удержании: решение уже принято, повторы глушим — даже если впереди уже другое приложение.
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return swallowUp.contains(code) ? .swallow : .pass
        }
        // Клавишу узнаём по букве в текущей раскладке, а не по месту на клавиатуре.
        let letter = CommandKey.letter(code)
        guard letter == "q" || letter == "w" else { return .pass }
        let isQuit = letter == "q"
        guard isQuit || closeEnabled else { return .pass }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !Self.excluded.contains(app.bundleIdentifier ?? "") else { return .pass }

        swallowUp.insert(code)
        let mode = isQuit ? quitMode : closeMode
        let keyTitle = isQuit ? "⌘Q" : "⌘W"
        // Название приложения не склоняется — берём его в кавычки после глагола.
        let name = app.localizedName ?? String(localized: "приложение")
        let holdText = isQuit ? String(localized: "Держи, и «\(name)» закроется") : String(localized: "Держи, и окно закроется")
        let againText = isQuit ? String(localized: "Нажми ещё раз, и «\(name)» закроется") : String(localized: "Нажми ещё раз, и окно закроется")

        switch mode {
        case .hold:
            holding = (code, app)
            hud.showHold(key: keyTitle, text: holdText, icon: app.icon, duration: holdSeconds)
            holdWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let h = self.holding, h.key == code else { return }
                self.holding = nil
                self.holdWork = nil
                self.complete(isQuit: isQuit, app: h.app, code: code)
            }
            holdWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds, execute: work)
        case .double:
            if let last = lastPress, last.key == code, last.pid == app.processIdentifier,
               Date().timeIntervalSince(last.at) < Self.doubleWindow {
                lastPress = nil
                // Побочная работа — после решения.
                DispatchQueue.main.async { self.complete(isQuit: isQuit, app: app, code: code) }
            } else {
                lastPress = (code, app.processIdentifier, Date())
                hud.showHint(key: keyTitle, text: againText, icon: app.icon)
            }
        }
        return .swallow
    }

    /// Самопроверка: показать подсказку «нажми ещё раз», не нажимая ⌘Q.
    func debugHUD() {
        hud.showHint(key: "⌘Q", text: "Нажми ещё раз, чтобы закрыть «Проверка»", icon: NSApp.applicationIconImage)
    }

    /// Самопроверка пути ⌘Q без отправки в систему: нажатие и отпускание через 0,5 с (раньше, чем удержание закроет).
    func debugPress() {
        let q = CGKeyCode(CommandKey.code(for: "q") ?? 12)
        let down = CGEvent(keyboardEventSource: nil, virtualKey: q, keyDown: true)!
        down.flags = .maskCommand
        let d = handle(.keyDown, down)
        log.notice("quitsim: нажатие → \(d == .swallow ? "проглочено" : "пропущено", privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let up = CGEvent(keyboardEventSource: nil, virtualKey: q, keyDown: false)!
            up.flags = .maskCommand
            _ = self?.handle(.keyUp, up)
        }
    }

    /// `code` — физическая клавиша, которую нажали: ⌘W повторяем ею же (на AZERTY код 13 — это Z).
    private func complete(isQuit: Bool, app: NSRunningApplication, code: Int64) {
        Haptics.tap()
        hud.done()
        if isQuit {
            log.info("⌘Q подтверждён: выход из \(app.bundleIdentifier ?? "?", privacy: .public)")
            app.terminate()
        } else {
            log.info("⌘W подтверждён: закрываю окно в \(app.bundleIdentifier ?? "?", privacy: .public)")
            InputHub.postKey(CGKeyCode(code), flags: .maskCommand)
        }
    }
}

// MARK: - HUD: значок приложения, клавиша в кольце прогресса, подсказка

@Observable final class QuitHUDModel {
    nonisolated deinit {}
    enum Phase { case hidden, holding, hint, released, done }
    var phase: Phase = .hidden
    var key = "⌘Q"
    var text = ""
    var icon: NSImage?
    var duration: Double = 0.8
    var progress: Double = 0
}

final class QuitGuardHUD {
    nonisolated deinit {}
    private let model = QuitHUDModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private static let size = NSSize(width: 320, height: 120)

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: QuitHUDView(model: model))
        panel = p
        return p
    }

    private func present() {
        let p = ensurePanel()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let s = screen {
            // Чуть ниже центра, как системные HUD.
            p.setFrameOrigin(NSPoint(x: s.frame.midX - Self.size.width / 2, y: s.frame.minY + s.frame.height * 0.12))
        }
        hideWork?.cancel()
        p.appearance = PanelStyle.appearance
        p.orderFrontRegardless()
    }

    func showHold(key: String, text: String, icon: NSImage?, duration: Double) {
        model.key = key; model.text = text; model.icon = icon; model.duration = duration
        model.progress = 0
        model.phase = .holding
        present()
        // Кольцо заполняется линейно за время удержания — следующий кадр, чтобы анимация стартовала с нуля.
        DispatchQueue.main.async {
            withAnimation(.linear(duration: duration)) { self.model.progress = 1 }
        }
    }

    func showHint(key: String, text: String, icon: NSImage?) {
        model.key = key; model.text = text; model.icon = icon
        model.progress = 0
        model.phase = .hint
        present()
        scheduleHide(after: QuitGuard.doubleWindow + 0.3)
    }

    func release() {
        withAnimation(.easeOut(duration: 0.18)) { model.progress = 0 }
        model.text = String(localized: "Держи дольше")
        model.phase = .released
        scheduleHide(after: 0.9)
    }

    func done() {
        model.progress = 1
        model.phase = .done
        scheduleHide(after: 0.45)
    }

    func hide() {
        model.phase = .hidden
        panel?.orderOut(nil)
    }

    private func scheduleHide(after delay: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.phase = .hidden
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if self.model.phase == .hidden { self.panel?.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

struct QuitHUDView: View {
    let model: QuitHUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visible: Bool { model.phase != .hidden }

    var body: some View {
        HStack(spacing: Spacing.m) {
            // Кольцо прогресса со значком приложения внутри.
            ZStack {
                Circle().stroke(Color.primary.opacity(0.14), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: model.progress)
                    // Прогресс нейтральный, как у системных HUD: цвет здесь ничего не добавляет.
                    .stroke(Palette.textPrimary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if let icon = model.icon {
                    Image(nsImage: icon).resizable().frame(width: 28, height: 28)
                }
            }
            .frame(width: 46, height: 46)
            .scaleEffect(model.phase == .done && !reduceMotion ? 1.08 : 1)

            VStack(alignment: .leading, spacing: 3) {
                KeyHint(model.key)
                Text(model.text)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .modifier(Shake(amount: model.phase == .released && !reduceMotion ? 1 : 0))
        .animation(.linear(duration: 0.35), value: model.phase == .released)
        .padding(.horizontal, Spacing.m + 2)
        .padding(.vertical, Spacing.s + 2)
        .frame(width: 280)
        .floatingSurface(radius: Radius.panel)
        .scaleEffect(visible ? 1 : 0.95)
        .opacity(visible ? 1 : 0)
        // Уходит быстрее, чем появляется.
        .animation(visible ? Springs.panel : .easeOut(duration: 0.14), value: visible)
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: model.phase == .done)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelLook()
    }
}

/// Короткое покачивание «нет» при раннем отпускании.
struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(amount * .pi * 4), y: 0))
    }
}

// MARK: - Настройки раздела

struct QuitGuardSection: View {
    @AppStorage(QuitGuard.quitModeKey) private var qMode = QuitGuard.Mode.hold.rawValue
    @AppStorage(QuitGuard.closeOnKey) private var wOn = false
    @AppStorage(QuitGuard.closeModeKey) private var wMode = QuitGuard.Mode.hold.rawValue
    @AppStorage(QuitGuard.holdKey) private var hold = 0.8

    var body: some View {
        Row(String(localized: "Выход по ⌘Q")) {
            EmptyView()
        } trailing: {
            modePicker($qMode)
        }
        Row(String(localized: "Закрытие окна по ⌘W")) {
            EmptyView()
        } trailing: {
            HStack(spacing: Spacing.s) {
                if wOn { modePicker($wMode) }
                Toggle("", isOn: $wOn).toggleStyle(TintedToggleStyle()).labelsHidden()
            }
        }
        Row(String(localized: "Время удержания")) {
            EmptyView()
        } trailing: {
            Picker("", selection: $hold) {
                Text("0,5 с").tag(0.5)
                Text("0,8 с").tag(0.8)
                Text("1,2 с").tag(1.2)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 180)
        }
    }

    private func modePicker(_ value: Binding<String>) -> some View {
        Picker("", selection: value) {
            Text("Удержание").tag(QuitGuard.Mode.hold.rawValue)
            Text("Двойное").tag(QuitGuard.Mode.double.rawValue)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 190)
    }
}
