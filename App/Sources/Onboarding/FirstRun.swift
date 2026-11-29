import AppKit
import Core
import SwiftUI

/// Первый запуск — знакомство через остров (DESIGN.md, «Вау-эффект»):
/// экран темнеет, остров вырастает из челки и раскрывается в приветствие, модули «зажигаются»
/// по одному своими цветами; разрешения выдаются прямо из острова, выданное отмечается вспышкой
/// плиток модулей; в конце остров сворачивается обратно в челку.
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    static let doneKey = "internal.onboardingDone"

    private let model = FirstRunModel()
    private var card: FirstRunPanel?
    private var backdrops: [NSWindow] = []
    private var monitors: [Any] = []
    private var pollTimer: Timer?

    func show() {
        guard card == nil else { return }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        model.configure(screen: screen, registry: AppDelegate.shared.registry)
        model.onFinish = { [weak self] in self?.finish() }

        // Затемнение на всех экранах — ниже острова, клики не ловит.
        for s in NSScreen.screens {
            let w = NSWindow(contentRect: s.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: BackdropView(model: model))
            w.setFrame(s.frame, display: true)
            w.orderFrontRegardless()
            backdrops.append(w)
        }

        let size = FirstRunPanel.size
        let p = FirstRunPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: FirstRunView(model: model))
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(NSRect(x: (model.notchRect.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
                          width: size.width, height: size.height), display: true)
        p.orderFrontRegardless()
        NSApp.activate()
        p.makeKey()
        card = p

        // Окно ловит мышь только над островом — мимо клики проходят насквозь.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.trackMouse() }
            return e
        }) { monitors.append(l) }
        // Пока ждём разрешение — проверяем чаще, чем общий опрос раз в 2 с.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, case .waiting = self.model.scene else { return }
                PermissionCenter.shared.refresh()
            }
        }
        model.start()
    }

    /// Самопроверка: next | perm | finale | close.
    func debugStep(_ arg: String) {
        switch arg {
        case "next": model.next()
        case "perm": model.scene = .permissions
        case "wait": model.scene = .waiting(.accessibility)
        case "finale": model.scene = .finale
        case "close": model.close()
        default: show()
        }
    }

    private func trackMouse() {
        guard let card else { return }
        let p = NSEvent.mouseLocation
        let s = model.bodySize
        let r = NSRect(x: model.notchRect.midX - s.width / 2, y: model.screenTop - s.height, width: s.width, height: s.height)
        card.ignoresMouseEvents = !r.insetBy(dx: -4, dy: -4).contains(p)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        pollTimer?.invalidate()
        pollTimer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            self.card?.orderOut(nil)
            self.card = nil
            self.backdrops.forEach { $0.orderOut(nil) }
            self.backdrops = []
            Toasts.shared.show(String(localized: "Всё готово"), symbol: "checkmark.circle.fill", tint: Palette.success,
                               wings: ToastWings(String(localized: "Всё готово")))
        }
    }
}

final class FirstRunPanel: NSPanel {
    static let size = NSSize(width: 760, height: 520)
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Модель

/// Модуль на ленте знакомства: готовый или будущий (будущие горят приглушённо).
struct FirstRunModule: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let color: Color
    let ready: Bool
    let permissions: [Permission]
}

@Observable final class FirstRunModel {
    enum Scene: Equatable {
        case notch          // остров ещё в челке
        case greeting       // приветствие и лента модулей
        case permissions
        case waiting(Permission)
        case finale
        case closing
    }

    var scene: Scene = .notch
    /// Сколько модулей уже «зажглось».
    var lit = 0
    /// Модули, которые сейчас вспыхивают (только что выдали их разрешение).
    var flashing: Set<String> = []
    var modules: [FirstRunModule] = []
    var notchRect: NSRect = .zero
    var screenTop: CGFloat = 0
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private var granted: Set<Permission> = []

    var notch: CGSize { notchRect.size }

    func configure(screen: NSScreen, registry: ModuleRegistry) {
        let f = screen.frame
        screenTop = f.maxY
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            notchRect = NSRect(x: f.minX + l.width, y: f.maxY - screen.safeAreaInsets.top,
                               width: f.width - l.width - r.width, height: screen.safeAreaInsets.top)
        } else {
            let h = max(f.maxY - screen.visibleFrame.maxY, 24)
            notchRect = NSRect(x: f.midX - 90, y: f.maxY - h, width: 180, height: h)
        }
        let order = ["notch", "clipboard", "macfixes", "input"]
        let ready = order.compactMap { id in registry.modules.first { $0.descriptor.id == id } }.map {
            FirstRunModule(id: $0.descriptor.id, name: $0.descriptor.name, symbol: $0.descriptor.symbol,
                           color: $0.descriptor.color.color, ready: true, permissions: $0.descriptor.permissions)
        }
        let future: [FirstRunModule] = [
            .init(id: "windows", name: String(localized: "Окна"), symbol: "macwindow.on.rectangle", color: ModuleColor.windows.color, ready: false, permissions: []),
            .init(id: "capture", name: String(localized: "Захват"), symbol: "camera.viewfinder", color: ModuleColor.capture.color, ready: false, permissions: []),
            .init(id: "cleaner", name: String(localized: "Приложения"), symbol: "app.badge.checkmark", color: ModuleColor.cleaner.color, ready: false, permissions: []),
            .init(id: "sound", name: String(localized: "Звук"), symbol: "speaker.wave.2", color: Color(hex: 0x7DD3FC), ready: false, permissions: []),
            .init(id: "system", name: String(localized: "Система"), symbol: "gauge.with.dots.needle.50percent", color: ModuleColor.system.color, ready: false, permissions: []),
        ]
        modules = ready + future
        granted = Set(Permission.allCases.filter { PermissionCenter.shared.isGranted($0) })
        scene = .notch
        lit = 0
    }

    /// Разрешения, нужные уже готовым модулям.
    var permissions: [Permission] {
        Permission.allCases.filter { p in modules.contains { $0.ready && $0.permissions.contains(p) } }
    }

    /// Хронометраж вступления: затемнение → рост острова → приветствие → модули по одному.
    func start() {
        after(0.45) { self.scene = .greeting; Haptics.tap() }
        for i in modules.indices {
            after(1.35 + Double(i) * 0.13) {
                self.lit = i + 1
                if self.modules[i].ready { Haptics.tap() }
            }
        }
    }

    func next() {
        switch scene {
        case .greeting: scene = permissions.allSatisfy { PermissionCenter.shared.isGranted($0) } ? .finale : .permissions
        case .permissions, .waiting: scene = .finale
        case .finale: close()
        default: break
        }
    }

    func request(_ p: Permission) {
        PermissionCenter.shared.request(p)
        scene = .waiting(p)
    }

    /// Разрешение выдано: вернуться к списку и зажечь вспышкой модули, которым оно нужно.
    func permissionsChanged() {
        let now = Set(Permission.allCases.filter { PermissionCenter.shared.isGranted($0) })
        let fresh = now.subtracting(granted)
        granted = now
        guard !fresh.isEmpty else { return }
        if case .waiting = scene { scene = .permissions }
        let ids = modules.filter { m in m.permissions.contains { fresh.contains($0) } }.map(\.id)
        flashing.formUnion(ids)
        Haptics.tap()
        after(0.9) { self.flashing.subtract(ids) }
    }

    func close() {
        scene = .closing
        onFinish?()
    }

    private func after(_ t: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f)
    }

    // MARK: Размер острова по сцене

    var bodySize: CGSize {
        let w = notch.width, h = notch.height
        switch scene {
        case .notch, .closing: return CGSize(width: w - 2, height: h - 1)
        case .greeting: return CGSize(width: 620, height: h + 236)
        case .permissions: return CGSize(width: 620, height: h + 112 + CGFloat(permissions.count) * 58)
        case .waiting(let p):
            let text = String(localized: "Жду «\(p.title)»") as NSString
            let tw = text.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
            return CGSize(width: max(w + 140, tw + 120), height: h + 40)
        case .finale: return CGSize(width: 620, height: h + 250)
        }
    }

    var ear: CGFloat {
        switch scene {
        case .notch, .closing: 0
        case .waiting: 8
        default: 16
        }
    }

    var bottom: CGFloat {
        switch scene {
        case .notch, .closing: 10
        case .waiting: 20
        default: 40
        }
    }
}

// MARK: - Виды

struct BackdropView: View {
    let model: FirstRunModel

    var body: some View {
        let opacity: Double = switch model.scene {
        case .notch, .greeting, .finale: 0.86
        case .permissions: 0.6
        case .waiting, .closing: 0
        }
        Color.black.opacity(opacity)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: model.scene == .notch ? 0.6 : 0.45), value: opacity)
    }
}

struct FirstRunView: View {
    let model: FirstRunModel

    var body: some View {
        let size = model.bodySize
        let open = model.scene != .notch && model.scene != .closing
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandShape(ear: model.ear, bottom: model.bottom)
                    .fill(Palette.island)
                    .shadow(color: .black.opacity(open ? 0.6 : 0), radius: 40, y: 20)
                content
                    .padding(.horizontal, model.ear)
            }
            .frame(width: size.width + 2 * model.ear, height: size.height)
            .contentShape(IslandShape(ear: model.ear, bottom: model.bottom))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.62, dampingFraction: 0.74), value: model.scene)
        .environment(\.colorScheme, .dark)
        .onChange(of: PermissionCenter.shared.states) { _, _ in model.permissionsChanged() }
    }

    @ViewBuilder private var content: some View {
        ZStack(alignment: .top) {
            switch model.scene {
            case .greeting: GreetingScene(model: model).transition(.firstRunReveal)
            case .permissions: PermissionsScene(model: model).transition(.firstRunReveal)
            case .waiting(let p): WaitingScene(model: model, permission: p).transition(.firstRunReveal)
            case .finale: FinaleScene(model: model).transition(.firstRunReveal)
            case .notch, .closing: Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, model.notch.height)
        .clipped()
    }
}

extension AnyTransition {
    /// Сцена проявляется после того, как остров раздвинулся: из размытия и чуть меньшего масштаба.
    static var firstRunReveal: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: FirstRunReveal(p: 0), identity: FirstRunReveal(p: 1))
                .animation(.spring(response: 0.55, dampingFraction: 0.85).delay(0.18)),
            removal: .modifier(active: FirstRunReveal(p: 0), identity: FirstRunReveal(p: 1))
                .animation(.easeOut(duration: 0.15)))
    }
}

struct FirstRunReveal: ViewModifier {
    let p: Double
    func body(content: Content) -> some View {
        content.opacity(p).scaleEffect(0.9 + 0.1 * p, anchor: .top).blur(radius: (1 - p) * 10)
    }
}

/// Приветствие: название, строка о сути и лента модулей, которые зажигаются по одному.
struct GreetingScene: View {
    let model: FirstRunModel

    var body: some View {
        VStack(spacing: 0) {
            Text("My Mac Perfection")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Palette.textPrimary)
                .padding(.top, 22)
            Text("Одно приложение вместо пятнадцати")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .padding(.top, 4)
            ModuleStrip(model: model, tile: 44)
                .padding(.top, 26)
            HStack {
                Button("Пропустить") { model.close() }
                    .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Начать") { model.next() }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .opacity(model.lit >= model.modules.count ? 1 : 0)
                    .animation(Springs.island, value: model.lit >= model.modules.count)
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.top, 24)
        }
    }
}

/// Лента модулей: готовые зажигаются своим цветом с коротким свечением, будущие — приглушённо.
struct ModuleStrip: View {
    let model: FirstRunModel
    let tile: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: tile < 40 ? 10 : 14) {
            ForEach(Array(model.modules.enumerated()), id: \.element.id) { i, m in
                ModuleLamp(module: m, lit: i < model.lit, flashing: model.flashing.contains(m.id), size: tile,
                           showName: tile >= 40)
            }
        }
    }
}

struct ModuleLamp: View {
    let module: FirstRunModule
    let lit: Bool
    let flashing: Bool
    let size: CGFloat
    let showName: Bool
    @State private var pulse = false

    var body: some View {
        let on = lit && module.ready
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(on ? module.color.opacity(0.22) : Color.white.opacity(lit ? 0.06 : 0.03))
                Circle().strokeBorder(on ? module.color.opacity(flashing ? 1 : 0.5) : Color.white.opacity(lit ? 0.12 : 0.05),
                                      style: StrokeStyle(lineWidth: 1.5, dash: module.ready ? [] : [3, 3]))
                Image(systemName: module.symbol)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(on ? module.color : Color.white.opacity(lit ? 0.35 : 0.12))
            }
            .frame(width: size, height: size)
            .shadow(color: on ? module.color.opacity(pulse || flashing ? 0.85 : 0) : .clear, radius: flashing ? 18 : 12)
            .scaleEffect(pulse || flashing ? 1.14 : 1)
            if showName {
                Text(module.name).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                    .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary.opacity(lit ? 0.7 : 0.3))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: pulse)
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: flashing)
        .animation(.easeOut(duration: 0.3), value: lit)
        .onChange(of: lit) { _, now in
            guard now, module.ready else { return }
            pulse = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { pulse = false }
        }
    }
}

/// Разрешения — прямо в острове. Наверху ленточка модулей: выданное разрешение зажигает их вспышкой.
struct PermissionsScene: View {
    let model: FirstRunModel
    @State private var center = PermissionCenter.shared

    var body: some View {
        let missing = model.permissions.first { !center.isGranted($0) }
        VStack(spacing: 0) {
            ModuleStrip(model: model, tile: 30)
                .padding(.top, 14)
            VStack(spacing: Spacing.s) {
                ForEach(model.permissions) { p in
                    PermissionLine(permission: p, modules: model.modules.filter { $0.permissions.contains(p) },
                                   granted: center.isGranted(p), primary: p == missing) { model.request(p) }
                }
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.top, 16)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(missing == nil ? String(localized: "Дальше") : String(localized: "Позже")) { model.next() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(missing == nil ? .defaultAction : .cancelAction)
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.bottom, 20)
        }
    }
}

struct PermissionLine: View {
    let permission: Permission
    let modules: [FirstRunModule]
    let granted: Bool
    let primary: Bool
    let request: () -> Void

    var body: some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title).font(Typo.body).foregroundStyle(Palette.textPrimary)
                HStack(spacing: 5) {
                    ForEach(modules) { m in
                        Text(m.name).font(Typo.caption).foregroundStyle(m.color)
                    }
                }
            }
            Spacer()
            if granted {
                Label("Выдано", systemImage: "checkmark.circle.fill")
                    .font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.success)
                    .transition(.scale.combined(with: .opacity))
            } else if primary {
                Button("Выдать", action: request).buttonStyle(.primary).keyboardShortcut(.defaultAction)
            } else {
                Button("Выдать", action: request).buttonStyle(.secondary)
            }
        }
        .padding(.horizontal, Spacing.l)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.fill))
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: granted)
    }
}

/// Ждём, пока пользователь выдаст разрешение в Системных настройках: остров сжимается в строку
/// у челки, чтобы не закрывать настройки. Клик по нему — вернуться к списку.
struct WaitingScene: View {
    let model: FirstRunModel
    let permission: Permission
    @State private var beat = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            Circle().fill(Palette.accent).frame(width: 7, height: 7)
                .scaleEffect(beat ? 1.35 : 0.8).opacity(beat ? 1 : 0.5)
            Text("Жду «\(permission.title)»").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
            Button { model.scene = .permissions } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 40)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { beat = true }
        }
    }
}

/// Финал: что уже работает и как этим пользоваться. Перенос настроек — ссылкой.
struct FinaleScene: View {
    let model: FirstRunModel

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Palette.success)
                .symbolEffect(.bounce, value: model.scene)
                .padding(.top, 18)
            Text("Всё готово").font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.textPrimary)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 10) {
                tip(keys: String(localized: "Клик по челке"), String(localized: "плеер и полка"))
                tip(keys: "⇧⌘C", String(localized: "история буфера"))
                tip(keys: InputHub.panicTitle, String(localized: "снять все перехваты разом"))
            }
            .padding(.top, 18)
            HStack {
                Button("Перенести настройки с другого Mac") { Transfer.importFile() }
                    .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.accent)
                Spacer()
                Button("Поехали") { model.close() }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.top, 22)
        }
    }

    private func tip(keys: String, _ text: String) -> some View {
        HStack(spacing: Spacing.m) {
            KeyHint(keys).frame(width: 130, alignment: .trailing)
            Text(text).font(Typo.body).foregroundStyle(Palette.textSecondary)
                .frame(width: 220, alignment: .leading)
        }
    }
}
