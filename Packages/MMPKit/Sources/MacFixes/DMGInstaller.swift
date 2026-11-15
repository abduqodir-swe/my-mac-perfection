import AppKit
import Core
import SwiftUI
import os

/// Раздел Mac Fixes «Установка из DMG»: открыл образ с приложением — карточка предлагает установить его
/// в «Программы», отмонтировать образ и убрать .dmg в Корзину.
/// Копирование через `ditto` во временную папку того же тома, проверка подписи (`codesign`, `spctl`), затем перенос.
public final class DMGInstaller {
    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")
    private var observer: NSObjectProtocol?
    private var card: DMGCardController?

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("dmg.enabled")
    static let trashKey = ModuleDefaults(moduleID: "macfixes").key("dmg.trashImage")
    var isEnabled: Bool { defaults.value("dmg.enabled") as? Bool ?? true }
    var trashImage: Bool { defaults.value("dmg.trashImage") as? Bool ?? true }

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.mounted(url) }
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        card?.dismiss()
        card = nil
    }

    /// Для самопроверки: предложить установку с уже смонтированного тома.
    public func offer(volume: URL) { mounted(volume) }

    /// Для самопроверки: нажать кнопку текущей карточки (install / force / open / close).
    public func debugAction(_ action: String) {
        guard let card else { return }
        switch action {
        case "install": card.job.install()
        case "force": card.job.copy()
        case "open": card.job.open()
        default: card.dismiss()
        }
    }

    private func mounted(_ volume: URL?) {
        guard isEnabled, let volume else { return }
        // Образ ли это и где его файл — спрашиваем hdiutil в фоне.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = DiskImages.imagePath(forMountPoint: volume.path)
            let apps = ((try? FileManager.default.contentsOfDirectory(at: volume, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "app" }
            DispatchQueue.main.async {
                guard let self, let image, apps.count == 1, let app = apps.first else { return }
                if image.path.contains("/Caskroom/") || image.path.contains("Homebrew") { return }   // образы Homebrew не трогаем
                self.log.info("Смонтирован образ с приложением: \(app.lastPathComponent, privacy: .public)")
                self.card?.dismiss()
                self.card = DMGCardController(job: DMGJob(app: app, volume: volume, image: image, trashImage: self.trashImage, log: self.log))
                self.card?.show()
            }
        }
    }
}

// MARK: - Задание установки

@Observable final class DMGJob {
    enum Phase: Equatable {
        case offer
        case working(String)
        case warning(String)        // проверка подписи не прошла — решение за пользователем
        case done
        case failed(String)
    }

    let app: URL
    let volume: URL
    let image: URL
    let trashImage: Bool
    let name: String
    let version: String
    let icon: NSImage
    let existing: URL?
    let existingVersion: String?
    var phase: Phase = .offer
    var installed: URL?
    @ObservationIgnored private let log: Logger

    nonisolated static let destination = URL(fileURLWithPath: "/Applications", isDirectory: true)

    init(app: URL, volume: URL, image: URL, trashImage: Bool, log: Logger) {
        self.app = app; self.volume = volume; self.image = image; self.trashImage = trashImage; self.log = log
        let info = Bundle(url: app)?.infoDictionary
        name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? app.deletingPathExtension().lastPathComponent
        version = (info?["CFBundleShortVersionString"] as? String) ?? ""
        icon = NSWorkspace.shared.icon(forFile: app.path)
        let target = Self.destination.appendingPathComponent(app.lastPathComponent)
        existing = FileManager.default.fileExists(atPath: target.path) ? target : nil
        existingVersion = existing.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
    }

    /// Шаг 1: проверка подписи. Не прошла — предупреждение, установка по решению пользователя.
    func install() {
        guard phase == .offer else { return }
        phase = .working("Проверяю подпись")
        let app = self.app
        let started = Date()
        log.info("Проверка подписи: \(app.lastPathComponent, privacy: .public)")
        DispatchQueue.global(qos: .userInitiated).async {
            let verdict = Signature.check(app)
            DispatchQueue.main.async {
                self.log.info("Проверка подписи заняла \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) с: \(verdict ?? "в порядке", privacy: .public)")
                if let problem = verdict { self.phase = .warning(problem) } else { self.place() }
            }
        }
    }

    /// Шаг 2 по кнопке пользователя: «Установить всё равно» после предупреждения (или в обход проверки).
    func copy() {
        guard phase == .offer || { if case .warning = phase { return true }; return false }() else { return }
        place()
    }

    /// Копирование и перенос в «Программы». Вызывается и после успешной проверки подписи —
    /// поэтому без проверки фазы (раньше здесь была проверка, и установка застревала на «Проверяю подпись»).
    private func place() {
        phase = .working("Копирую в «Программы»")
        log.info("Копирование в «Программы»: \(self.app.lastPathComponent, privacy: .public)")
        let app = self.app, existing = self.existing
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle(url: app)?.bundleIdentifier ?? "-").first {
            running.terminate()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.place(app, replacing: existing) }
            DispatchQueue.main.async {
                switch result {
                case .success(let url):
                    self.installed = url
                    self.log.info("Установлено: \(url.path, privacy: .public)")
                    self.finish()
                case .failure(let error):
                    self.log.error("Установка не удалась: \(error.localizedDescription, privacy: .public)")
                    self.phase = .failed("Не удалось скопировать: \(error.localizedDescription)")
                }
            }
        }
    }

    nonisolated private static func place(_ app: URL, replacing existing: URL?) throws -> URL {
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(app.lastPathComponent)
        // ditto сохраняет атрибуты и подпись; --noqtn снимает карантин, чтобы приложение не запускалось
        // из случайной read-only копии (App Translocation). Подпись уже проверена на шаге 1.
        try Shell.run("/usr/bin/ditto", ["--rsrc", "--extattr", "--acl", "--noqtn", app.path, staged.path])
        let target = destination.appendingPathComponent(app.lastPathComponent)
        if let existing {
            _ = try fm.replaceItemAt(existing, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: target)
        }
        return target
    }

    /// Шаг 3: отмонтировать образ, убрать .dmg в Корзину.
    private func finish() {
        let volume = self.volume, image = self.image, trash = self.trashImage
        DispatchQueue.global(qos: .utility).async {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            if trash { try? FileManager.default.trashItem(at: image, resultingItemURL: nil) }
        }
        Haptics.tap()
        phase = .done
    }

    func open() {
        guard let installed else { return }
        NSWorkspace.shared.openApplication(at: installed, configuration: .init())
    }
}

// MARK: - Вспомогательное: hdiutil, codesign, spctl

nonisolated enum Shell {
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(message: String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "код \(p.terminationStatus)")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

nonisolated enum DiskImages {
    /// Файл образа для точки монтирования (hdiutil info -plist).
    static func imagePath(forMountPoint mount: String) -> URL? {
        guard let xml = try? Shell.run("/usr/bin/hdiutil", ["info", "-plist"]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return nil }
        for img in images {
            let entities = img["system-entities"] as? [[String: Any]] ?? []
            if entities.contains(where: { ($0["mount-point"] as? String) == mount }), let path = img["image-path"] as? String {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

nonisolated enum Signature {
    /// nil — подпись в порядке и Gatekeeper согласен; иначе — что не так, простыми словами.
    static func check(_ app: URL) -> String? {
        if (try? Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])) == nil {
            return "Подпись приложения повреждена или отсутствует."
        }
        // Gatekeeper выключен — его мнение не спрашиваем.
        if let status = try? Shell.run("/usr/sbin/spctl", ["--status"]), status.contains("disabled") { return nil }
        if (try? Shell.run("/usr/sbin/spctl", ["-a", "-t", "exec", app.path])) == nil {
            return "Gatekeeper не узнаёт разработчика: приложение не нотаризовано Apple."
        }
        return nil
    }
}

// MARK: - Карточка

final class DMGCardController {
    let job: DMGJob
    private let panel: NSPanel
    private let model = DMGCardModel()
    private var keyMonitor: Any?

    init(job: DMGJob) {
        self.job = job
        panel = DMGCardPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 230),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: DMGCardView(job: job, model: model) { [weak self] in self?.dismiss() })
    }

    func show() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let s = screen {
            panel.setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - 420 - 8, y: s.visibleFrame.maxY - 230 - 8))
        }
        panel.orderFrontRegardless()
        model.visible = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53, e.windowNumber == self?.panel.windowNumber else { return e }
            MainActor.assumeIsolated { self?.dismiss() }
            return nil
        }
    }

    func dismiss() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.visible = false
        let p = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { p.orderOut(nil) }
    }
}

final class DMGCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@Observable final class DMGCardModel {
    var visible = false
}

struct DMGCardView: View {
    let job: DMGJob
    let model: DMGCardModel
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var flight

    private var tint: Color { ModuleColor.finder.color }
    private var appsIcon: NSImage { NSWorkspace.shared.icon(forFile: "/Applications") }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .top, spacing: Spacing.m) {
                iconRow
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.textSecondary)
                        .frame(width: 22, height: 22).background(Palette.fill, in: Circle())
                }
                .buttonStyle(.plain).help("Закрыть (Esc)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
                Text(subtitle).font(Typo.caption).foregroundStyle(subtitleColor).fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(Spacing.l)
        .frame(width: 380, alignment: .leading)
        .background(Palette.panelSolid, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.panelBorder))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
        .offset(x: model.visible || reduceMotion ? 0 : 60)
        .opacity(model.visible ? 1 : 0)
        .animation(Springs.island, value: model.visible)
        .animation(Springs.gesture, value: job.phase)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(Spacing.l)
        .environment(\.colorScheme, .dark)
    }

    /// Фирменный момент: значок приложения перелетает в папку «Программы».
    private var iconRow: some View {
        HStack(spacing: Spacing.m) {
            ZStack {
                if job.phase != .done {
                    Image(nsImage: job.icon).resizable().frame(width: 56, height: 56)
                        .matchedGeometryEffect(id: "app", in: flight)
                }
            }
            .frame(width: 56, height: 56)
            Image(systemName: "arrow.right").foregroundStyle(Palette.textSecondary)
                .opacity(job.phase == .done ? 0 : 1)
            ZStack {
                Image(nsImage: appsIcon).resizable().frame(width: 56, height: 56)
                if job.phase == .done {
                    Image(nsImage: job.icon).resizable().frame(width: 28, height: 28)
                        .matchedGeometryEffect(id: "app", in: flight)
                        .offset(x: 12, y: 10)
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.success)
                        .background(Circle().fill(Palette.panelSolid)).offset(x: 20, y: -20)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 56, height: 56)
            .scaleEffect(job.phase == .done && !reduceMotion ? 1.06 : 1)
        }
    }

    private var title: String {
        switch job.phase {
        case .offer: job.existing == nil ? "Установить «\(job.name)»?" : "Обновить «\(job.name)»?"
        case .working(let step): step
        case .warning: "Проверка подписи не прошла"
        case .done: "«\(job.name)» в «Программах»"
        case .failed: "Не установлено"
        }
    }

    private var subtitle: String {
        switch job.phase {
        case .offer:
            if let old = job.existingVersion, job.existing != nil {
                return "Сейчас стоит \(old), в образе \(job.version.isEmpty ? "другая версия" : job.version). Старая версия уйдёт в Корзину."
            }
            return [job.version.isEmpty ? nil : "Версия \(job.version)", job.trashImage ? "образ уйдёт в Корзину" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case .working: return "Образ отмонтируется сам, когда всё будет готово"
        case .warning(let problem): return problem + " Устанавливай, только если доверяешь источнику."
        case .done: return job.trashImage ? "Образ отмонтирован и убран в Корзину" : "Образ отмонтирован"
        case .failed(let message): return message
        }
    }

    private var subtitleColor: Color {
        switch job.phase {
        case .warning: Palette.warning
        case .failed: Palette.danger
        default: Palette.textSecondary
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: Spacing.s) {
            switch job.phase {
            case .offer:
                Button(job.existing == nil ? "Установить в «Программы»" : "Обновить") { job.install() }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                Button("Не сейчас", action: close).buttonStyle(.secondary)
            case .working:
                ProgressView().controlSize(.small)
            case .warning:
                Button("Установить всё равно") { job.copy() }.buttonStyle(.secondary)
                Button("Отмена", action: close).buttonStyle(.primary).keyboardShortcut(.defaultAction)
            case .done:
                Button("Открыть") { job.open(); close() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                Button("Готово", action: close).buttonStyle(.secondary)
            case .failed:
                Button("Закрыть", action: close).buttonStyle(.secondary)
            }
        }
    }
}

struct DMGSection: View {
    @AppStorage(DMGInstaller.trashKey) private var trash = true
    var body: some View {
        Card {
            Row("Убирать образ в Корзину", subtitle: "После установки .dmg больше не нужен") {
                EmptyView()
            } trailing: {
                Toggle("", isOn: $trash).toggleStyle(TintedToggleStyle(tint: ModuleColor.finder.color)).labelsHidden()
            }
            Row("Проверка перед установкой", subtitle: "Подпись приложения и Gatekeeper. Если что-то не так — предупреждение, решаешь ты") {
                Image(systemName: "checkmark.shield").foregroundStyle(Palette.textSecondary).frame(width: 22)
            }
        }
    }
}
