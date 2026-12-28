import AppKit
import Carbon.HIToolbox
import Core
import KeyboardShortcuts
import SwiftUI
import os

/// Режим чистки: весь ввод (клавиатура, трекпад, клики, жесты, медиа-клавиши) забирает эксклюзивный
/// перехватчик InputHub, экран чёрный, чтобы были видны разводы. Выход — удержание обеих ⌘ три секунды.
/// Страховки: авторазблокировка по таймеру и аварийная комбинация ⌃⌥⌘Esc.
final class CleaningMode {
    nonisolated deinit {}
    let model = CleaningModel()
    private var defaults = ModuleDefaults(moduleID: "input")
    private var log = Log.logger("input")
    private var panels: [NSPanel] = []
    private var unlockWork: DispatchWorkItem?
    private var countdown: Task<Void, Never>?
    private var endReason: EndReason?
    private var lastSoftRipple = Date.distantPast

    enum EndReason { case unlocked, timeout, stopped, secureInput }

    static let holdSeconds: Double = 3
    static let timeoutKey = ModuleDefaults(moduleID: "input").key("cleaning.timeout")
    private var timeout: Int { defaults.value("cleaning.timeout") as? Int ?? 120 }

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    /// Старт после того, как отпущены все клавиши и кнопки мыши: иначе их отпускание
    /// проглотит перехватчик, и система будет считать их зажатыми.
    func start() {
        guard !model.active, InputHub.shared.exclusiveOwner == nil else { return }
        Task {
            await waitForRelease()
            begin()
        }
    }

    func stop() {
        guard model.active else { return }
        end(.stopped)
    }

    private func waitForRelease() async {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let mods = CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            let mouse = CGEventSource.buttonState(.combinedSessionState, button: .left)
                || CGEventSource.buttonState(.combinedSessionState, button: .right)
            if mods.isEmpty && !mouse { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(150))
    }

    private func begin() {
        endReason = nil
        // При защищённом вводе (поле пароля, терминал с защитой) клавиши перехватчику не приходят —
        // экран обещал бы «клавиатура отключена», а нажатия уходили бы в приложение.
        if IsSecureEventInputEnabled() {
            log.notice("Режим чистки не включён: защищённый ввод")
            Toasts.shared.show(String(localized: "Режим чистки не включился: приложение держит защищённый ввод"),
                               symbol: "lock.fill", tint: Palette.warning)
            return
        }
        let ok = InputHub.shared.beginExclusive(owner: "input.cleaning", handler: { [unowned self] type, event in
            self.handle(type, event)
        }, onEnd: { [weak self] in
            self?.finish()
        })
        guard ok else {
            Toasts.shared.show(String(localized: "Режим чистки не включился: нужен «Универсальный доступ»"),
                               symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
            return
        }
        log.notice("Режим чистки включён, авторазблокировка через \(self.timeout) с")
        model.reset(remaining: timeout)
        model.active = true
        showOverlay()
        CGDisplayHideCursor(CGMainDisplayID())
        Haptics.tap()
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.model.active else { return }
                if IsSecureEventInputEnabled() { self.end(.secureInput); return }
                self.model.remaining -= 1
                if self.model.remaining <= 0 { self.end(.timeout); return }
            }
        }
    }

    private func end(_ reason: EndReason) {
        endReason = reason
        InputHub.shared.endExclusive()   // вызовет finish()
    }

    /// Ввод уже вернулся системе (перехватчик снят) — убираем экран.
    private func finish() {
        countdown?.cancel(); countdown = nil
        unlockWork?.cancel(); unlockWork = nil
        CGDisplayShowCursor(CGMainDisplayID())
        switch endReason {
        case .unlocked: log.notice("Режим чистки: разблокировано обеими ⌘")
        case .timeout:
            log.notice("Режим чистки: авторазблокировка")
            Toasts.shared.show(String(localized: "Режим чистки завершён по таймеру"), symbol: "timer", tint: ModuleColor.input.color)
        case .stopped: break
        case .secureInput:
            log.notice("Режим чистки снят: включился защищённый ввод")
            Toasts.shared.show(String(localized: "Режим чистки снят: включился защищённый ввод"),
                               symbol: "lock.fill", tint: Palette.warning)
        case nil:
            log.notice("Режим чистки снят аварийной комбинацией")
            Toasts.shared.show(String(localized: "Режим чистки снят: \(InputHub.panicTitle)"), symbol: "hand.raised.fill", tint: Palette.warning)
        }
        withAnimation(Springs.reduceMotionAware(.easeIn(duration: 0.35))) { model.revealed = false }
        model.active = false
        let closing = panels
        panels = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { closing.forEach { $0.orderOut(nil) } }
    }

    // MARK: Ввод

    private func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        switch type {
        case .flagsChanged:
            // Левая и правая ⌘ различаются по «device»-битам флагов: 0x08 — левая, 0x10 — правая.
            let raw = event.flags.rawValue
            let left = raw & 0x08 != 0, right = raw & 0x10 != 0
            DispatchQueue.main.async { self.commandKeys(left: left, right: right) }
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
                DispatchQueue.main.async { self.model.keyRipple(code: code) }
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let p = event.location
            DispatchQueue.main.async { self.model.pointerRipple(cg: p, strong: true) }
        case .scrollWheel, .mouseMoved:
            softRipple(event.location)
        default:
            if type.rawValue >= 29 { softRipple(event.location) }   // жесты трекпада
        }
        return .swallow
    }

    private func softRipple(_ p: CGPoint) {
        guard Date().timeIntervalSince(lastSoftRipple) > 0.14 else { return }
        lastSoftRipple = Date()
        DispatchQueue.main.async { self.model.pointerRipple(cg: p, strong: false) }
    }

    private func commandKeys(left: Bool, right: Bool) {
        let wasBoth = model.leftCmd && model.rightCmd
        model.leftCmd = left
        model.rightCmd = right
        let both = left && right
        if both && !wasBoth {
            model.holdStart = Date()
            model.hint = nil
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.leftCmd && self.model.rightCmd else { return }
                Haptics.tap()
                self.end(.unlocked)
            }
            unlockWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdSeconds, execute: work)
        } else if !both && wasBoth {
            unlockWork?.cancel(); unlockWork = nil
            model.holdStart = nil
            model.hint = String(localized: "Держи обе ⌘ три секунды")
        }
    }

    // MARK: Экран

    private func showOverlay() {
        let center = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        for screen in NSScreen.screens {
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: CleaningOverlay(model: model, frame: screen.frame, showsControls: screen == center))
            p.setFrame(screen.frame, display: true)
            p.orderFrontRegardless()
            panels.append(p)
        }
        DispatchQueue.main.async {
            withAnimation(Springs.reduceMotionAware(.easeOut(duration: 0.6))) { self.model.revealed = true }
        }
    }
}

extension Springs {
    static func reduceMotionAware(_ a: Animation) -> Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration: 0.15) : a
    }
}

// MARK: - Модель экрана

@Observable final class CleaningModel {
    nonisolated deinit {}
    struct Ripple: Identifiable {
        let id = UUID()
        let point: CGPoint      // глобальные координаты AppKit (низ-лево)
        let start: Date
        let strong: Bool
    }

    var active = false
    var revealed = false
    var leftCmd = false
    var rightCmd = false
    var holdStart: Date?
    var hint: String?
    var remaining = 120
    var ripples: [Ripple] = []

    func reset(remaining: Int) {
        self.remaining = remaining
        leftCmd = false; rightCmd = false; holdStart = nil; hint = nil; ripples = []
    }

    /// Рябь из того места экрана, где клавиша стоит на клавиатуре.
    func keyRipple(code: Int) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let f = screen.frame
        let pos = KeyboardMap.position(code) ?? CGPoint(x: .random(in: 0.1...0.9), y: .random(in: 0.2...0.8))
        add(CGPoint(x: f.minX + f.width * pos.x, y: f.maxY - f.height * pos.y), strong: true)
    }

    /// Рябь под курсором. Координаты CGEvent — от верхнего левого угла главного экрана.
    func pointerRipple(cg p: CGPoint, strong: Bool) {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        add(CGPoint(x: p.x, y: mainHeight - p.y), strong: strong)
    }

    private func add(_ p: CGPoint, strong: Bool) {
        let now = Date()
        ripples.removeAll { now.timeIntervalSince($0.start) > 1.4 }
        ripples.append(Ripple(point: p, start: now, strong: strong))
    }
}

/// Примерное место клавиши на клавиатуре (ANSI) в долях экрана: x слева направо, y сверху вниз.
enum KeyboardMap {
    private static let rows: [[Int]] = [
        [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 51],   // ` 1 … = ⌫
        [48, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42],   // ⇥ q … ] \
        [57, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 36],             // ⇪ a … ' ↩
        [56, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 60],               // ⇧ z … / ⇧
    ]

    static func position(_ code: Int) -> CGPoint? {
        if code == 49 { return CGPoint(x: 0.5, y: 0.86) }   // пробел
        for (r, row) in rows.enumerated() {
            if let c = row.firstIndex(of: code) {
                let x = (Double(c) + 0.5 + Double(r) * 0.25) / 14.5
                return CGPoint(x: min(max(x, 0.04), 0.96), y: 0.2 + Double(r) * 0.17)
            }
        }
        return nil
    }
}

// MARK: - Вид

struct CleaningOverlay: View {
    let model: CleaningModel
    let frame: CGRect
    let showsControls: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { ModuleColor.input.color }

    var body: some View {
        ZStack {
            Color.black
            if !reduceMotion { ripples }
            if showsControls { controls.opacity(model.revealed ? 1 : 0) }
        }
        // Темнота расходится кругом из центра и тем же путём уходит.
        .mask {
            GeometryReader { g in
                let d = hypot(g.size.width, g.size.height)
                Circle()
                    .frame(width: d, height: d)
                    .scaleEffect(model.revealed ? 1.05 : 0.001)
                    .position(x: g.size.width / 2, y: g.size.height / 2)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var ripples: some View {
        TimelineView(.animation) { ctx in
            Canvas { gc, size in
                let now = ctx.date
                for r in model.ripples {
                    let life = r.strong ? 1.1 : 0.8
                    let age = now.timeIntervalSince(r.start) / life
                    guard age < 1, frame.insetBy(dx: -200, dy: -200).contains(r.point) else { continue }
                    let local = CGPoint(x: r.point.x - frame.minX, y: frame.maxY - r.point.y)
                    let radius = (r.strong ? 18 : 10) + age * (r.strong ? 260 : 120)
                    let rect = CGRect(x: local.x - radius, y: local.y - radius, width: radius * 2, height: radius * 2)
                    let alpha = pow(1 - age, 1.6) * (r.strong ? 0.55 : 0.3)
                    gc.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)), lineWidth: r.strong ? 2 : 1.5)
                    if r.strong, age > 0.12 {
                        let inner = radius * 0.62
                        gc.stroke(Path(ellipseIn: CGRect(x: local.x - inner, y: local.y - inner, width: inner * 2, height: inner * 2)),
                                  with: .color(tint.opacity(alpha * 0.5)), lineWidth: 1)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: Spacing.l) {
            IconTile("sparkles", color: tint, size: 46)
            VStack(spacing: Spacing.xs) {
                Text("Режим чистки").font(Typo.windowTitle).foregroundStyle(Palette.textPrimary)
                Text("Клавиатура и трекпад отключены. Для выхода зажми обе ⌘ на три секунды")
                    .font(Typo.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
            }
            HStack(spacing: Spacing.m) {
                CommandCap(pressed: model.leftCmd, tint: tint)
                TimelineView(.animation(paused: model.holdStart == nil)) { ctx in
                    let p = model.holdStart.map { min(1, ctx.date.timeIntervalSince($0) / CleaningMode.holdSeconds) } ?? 0
                    Meter(p, tint: tint).frame(width: 200)
                }
                CommandCap(pressed: model.rightCmd, tint: tint)
            }
            .padding(.top, Spacing.s)
            Text(model.hint ?? " ")
                .font(Typo.caption).foregroundStyle(Palette.warning)
                .opacity(model.hint == nil ? 0 : 1)
                .animation(Springs.control, value: model.hint)
            Text("Разблокируется сама через \(model.remaining / 60):\(String(format: "%02d", model.remaining % 60))")
                .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: 460)
        .scaleEffect(model.revealed ? 1 : 0.94)
    }
}

struct CommandCap: View {
    let pressed: Bool
    let tint: Color
    var body: some View {
        Text("⌘")
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(pressed ? tint : Palette.textSecondary)
            .frame(width: 56, height: 56)
            .background(pressed ? tint.opacity(0.22) : Palette.fillStrong,
                        in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
                .strokeBorder(pressed ? tint : Palette.panelBorder, lineWidth: pressed ? 1.5 : 1))
            .scaleEffect(pressed ? 0.95 : 1)
            .animation(Springs.control, value: pressed)
    }
}

// MARK: - Настройки

struct CleaningSettings: View {
    let mode: CleaningMode
    @AppStorage(CleaningMode.timeoutKey) private var timeout = 120

    var body: some View {
        SettingsSection(String(localized: "Режим чистки")) {
            Row(String(localized: "Протереть клавиатуру и трекпад"), subtitle: String(localized: "Экран станет чёрным, ввод отключится")) {
                EmptyView()
            } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Выход: зажми обе ⌘ на три секунды. Аварийный выход: \(InputHub.panicTitle)."))
                    Button(String(localized: "cleaning.start", defaultValue: "Начать")) { mode.start() }.buttonStyle(.primary)
                }
            }
            Row(String(localized: "Сочетание клавиш")) { EmptyView() } trailing: { KeyboardShortcuts.Recorder(for: .startCleaning) { _ in Hotkeys.settle([.startCleaning]) } }
            Row(String(localized: "Авторазблокировка")) {
                EmptyView()
            } trailing: {
                Picker("", selection: $timeout) {
                    Text("1 мин").tag(60)
                    Text("2 мин").tag(120)
                    Text("5 мин").tag(300)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
            }
        }
    }
}
