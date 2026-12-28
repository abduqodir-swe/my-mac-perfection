import AppKit
import Core
import SwiftUI
import os

/// Раздел Mac Fixes «Установка из DMG»: открыл образ с приложением — карточка предлагает установить его
/// в «Программы», отмонтировать образ и убрать .dmg в Корзину.
/// Копирование через `ditto` во временную папку того же тома, проверка подписи (`codesign`, `spctl`), затем перенос.
public final class DMGInstaller {
    nonisolated deinit {}
    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")
    private var observer: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?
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
            MainActor.assumeIsolated { self?.mounted(url, fromSystem: true) }
        }
        // Образ отключили, так и не установив, — карточка уходит сама.
        unmountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.unmounted(url) }
        }
    }

    private func unmounted(_ volume: URL?) {
        guard let volume, let card, card.job.volume.standardizedFileURL == volume.standardizedFileURL else { return }
        switch card.job.phase {
        case .offer, .warning:
            log.info("Образ отключён до установки — карточка убрана")
            card.dismiss()
            self.card = nil
        default: break
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let unmountObserver { NSWorkspace.shared.notificationCenter.removeObserver(unmountObserver) }
        observer = nil
        unmountObserver = nil
        card?.dismiss()
        card = nil
    }

    /// Для самопроверки: предложить установку с уже смонтированного тома.
    public func offer(volume: URL) { mounted(volume, fromSystem: false) }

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

    private func mounted(_ volume: URL?, fromSystem: Bool) {
        guard isEnabled, let volume else { return }
        // Предлагаем только то, что пользователь открыл сам: такие образы монтируются в /Volumes.
        // Служебные подключения (установщики, тесты, -mountpoint в другом месте) не трогаем.
        if fromSystem, !volume.path.hasPrefix("/Volumes/") { return }
        // Этот образ уже предложен.
        if let card, card.job.volume.standardizedFileURL == volume.standardizedFileURL { return }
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
    nonisolated deinit {}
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

    /// В образе версия старее установленной: это не обновление, а откат.
    var isOlder: Bool {
        guard existing != nil, let old = existingVersion, !version.isEmpty else { return false }
        return version.compare(old, options: .numeric) == .orderedAscending
    }

    /// Копия приложения на SSD (папка рядом с «Программами»): проверяется и переносится отсюда.
    /// Образ читается один раз — проверка подписи прямо из сжатого образа втрое дольше.
    @ObservationIgnored private var staged: URL?
    @ObservationIgnored private var stagingDir: URL?

    /// Шаг 1: копия из образа на SSD. Шаг 2: проверка подписи копии. Не прошла — предупреждение,
    /// установка по решению пользователя; прошла — перенос в «Программы».
    func install() {
        guard phase == .offer else { return }
        phase = .working(String(localized: "Копирую из образа"))
        let app = self.app
        let started = Date()
        log.info("Копирование из образа: \(app.lastPathComponent, privacy: .public)")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.stage(app) }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    self.log.error("Копирование не удалось: \(error.localizedDescription, privacy: .public)")
                    self.phase = .failed(self.explain(error))
                case .success(let (dir, copy)):
                    self.stagingDir = dir
                    self.staged = copy
                    self.log.info("Скопировано за \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) с")
                    self.verify(copy)
                }
            }
        }
    }

    private func verify(_ copy: URL) {
        phase = .working(String(localized: "Проверяю подпись"))
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let verdict = Signature.check(copy)
            DispatchQueue.main.async {
                self.log.info("Проверка подписи заняла \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) с: \(verdict ?? "в порядке", privacy: .public)")
                if let problem = verdict { self.phase = .warning(problem) } else { self.commit() }
            }
        }
    }

    /// По кнопке пользователя: «Установить всё равно» после предупреждения (или в обход проверки).
    func copy() {
        guard phase == .offer || { if case .warning = phase { return true }; return false }() else { return }
        // Подпись не проверена или не прошла: копию кладём с карантином, чтобы Gatekeeper спросил при первом запуске
        // (`stage` карантин снимает — это для проверенных приложений).
        if let staged {
            guard Quarantine.mark(staged) else { return failQuarantine() }
            commit()
            return
        }
        phase = .working(String(localized: "Копирую из образа"))
        let app = self.app
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.stage(app) }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    self.log.error("Копирование не удалось: \(error.localizedDescription, privacy: .public)")
                    self.phase = .failed(self.explain(error))
                case .success(let (dir, copy)):
                    self.stagingDir = dir
                    self.staged = copy
                    guard Quarantine.mark(copy) else { return self.failQuarantine() }
                    self.commit()
                }
            }
        }
    }

    /// Карантин поставить не удалось — неподписанное приложение без него не ставим.
    private func failQuarantine() {
        log.error("Установка: не удалось поставить карантин на непроверенное приложение")
        discard()
        phase = .failed(String(localized: "Не получилось установить «\(name)». Открой образ ещё раз и повтори."))
    }

    /// Перенос проверенной копии в «Программы» — переименование на том же диске, мгновенно.
    /// Открытое приложение сначала закрывается, и перенос ждёт, пока оно действительно завершится.
    /// В образе мы сами — себя не закрываем: переносим, запускаем новую копию и выходим.
    private func commit() {
        guard let staged else { return }
        phase = .working(String(localized: "Переношу в «Программы»"))
        let id = Bundle(url: staged)?.bundleIdentifier
        let isSelf = id != nil && id == Bundle.main.bundleIdentifier
        let running = isSelf ? [] : NSRunningApplication.runningApplications(withBundleIdentifier: id ?? "-")
        running.forEach { $0.terminate() }
        // Ждём, пока все копии действительно завершатся (не дольше 10 с), — иначе бандл меняется под живым процессом.
        Task {
            let deadline = Date().addingTimeInterval(10)
            while !running.allSatisfy(\.isTerminated), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard running.allSatisfy(\.isTerminated) else {
                log.error("Установка: «\(self.name, privacy: .public)» не закрылось за 10 с")
                discard()
                phase = .failed(String(localized: "«\(name)» сейчас открыто и не закрылось. Закрой его и попробуй ещё раз."))
                return
            }
            transfer(staged, isSelf: isSelf)
        }
    }

    private func transfer(_ staged: URL, isSelf: Bool) {
        let existing = self.existing
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.move(staged, replacing: existing) }
            DispatchQueue.main.async {
                self.discard()
                switch result {
                case .success(let url):
                    self.installed = url
                    self.log.info("Установлено: \(url.path, privacy: .public)")
                    if isSelf { self.finishAndRelaunch(url) } else { self.finish() }
                case .failure(let error):
                    self.log.error("Установка не удалась: \(error.localizedDescription, privacy: .public)")
                    self.phase = .failed(self.explain(error))
                }
            }
        }
    }

    /// Ошибка простыми словами. Технические подробности — только в лог.
    private func explain(_ error: Error) -> String {
        let text = error.localizedDescription.lowercased()
        let ns = error as NSError
        if !FileManager.default.fileExists(atPath: app.path) || text.contains("real path") || text.contains("no such file") {
            return String(localized: "Образ отключили до конца установки. Открой .dmg ещё раз.")
        }
        if ns.code == NSFileWriteOutOfSpaceError || text.contains("no space") {
            return String(localized: "Не хватает места на диске.")
        }
        if ns.code == NSFileWriteNoPermissionError || text.contains("permission denied") || text.contains("not permitted") {
            return String(localized: "Нет прав на запись в «Программы».")
        }
        let id = Bundle(url: app)?.bundleIdentifier ?? "-"
        // Себя мы не закрываем — то, что мы запущены, не причина.
        if id != Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).first != nil {
            return String(localized: "«\(name)» сейчас открыто и не закрылось. Закрой его и попробуй ещё раз.")
        }
        return String(localized: "Не получилось установить «\(name)». Открой образ ещё раз и повтори.")
    }

    /// Убрать временную копию (после переноса или если установку отменили).
    func discard() {
        if let stagingDir { try? FileManager.default.removeItem(at: stagingDir) }
        stagingDir = nil
        staged = nil
    }

    /// Копия из образа во временную папку на том же диске, что и «Программы».
    /// ditto сохраняет атрибуты и подпись; --noqtn снимает карантин, чтобы приложение не запускалось
    /// из случайной read-only копии (App Translocation).
    nonisolated private static func stage(_ app: URL) throws -> (URL, URL) {
        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        let copy = dir.appendingPathComponent(app.lastPathComponent)
        do {
            try Shell.run("/usr/bin/ditto", ["--rsrc", "--extattr", "--acl", "--noqtn", app.path, copy.path])
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
        return (dir, copy)
    }

    /// Старая версия — в Корзину (её можно вернуть), новая — на её место.
    nonisolated private static func move(_ staged: URL, replacing existing: URL?) throws -> URL {
        let fm = FileManager.default
        let target = destination.appendingPathComponent(staged.lastPathComponent)
        var trashed: NSURL?
        if let existing, fm.fileExists(atPath: existing.path) {
            try fm.trashItem(at: existing, resultingItemURL: &trashed)
        }
        do {
            try fm.moveItem(at: staged, to: target)
        } catch {
            // Новая не встала — вернуть старую из Корзины на место.
            if let existing, let back = trashed as URL? { try? fm.moveItem(at: back, to: existing) }
            throw error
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

    /// Обновили самих себя: отмонтировать образ, дождаться выхода этого процесса и открыть новую копию.
    private func finishAndRelaunch(_ app: URL) {
        let volume = self.volume, image = self.image, trash = self.trashImage
        Haptics.tap()
        phase = .done
        log.info("Обновлено само приложение — перезапуск")
        DispatchQueue.global(qos: .userInitiated).async {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            if trash { try? FileManager.default.trashItem(at: image, resultingItemURL: nil) }
            DispatchQueue.main.async {
                // Новая копия стартует, когда этот процесс завершится (не дольше 30 с ожидания).
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/sh")
                task.arguments = ["-c", "i=0; while /bin/kill -0 \"$1\" 2>/dev/null && [ $i -lt 150 ]; do /bin/sleep 0.2; i=$((i+1)); done; /usr/bin/open \"$2\"",
                                  "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
                try? task.run()
                NSApp.terminate(nil)
            }
        }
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
        // stderr читаем параллельно со stdout: заполненный буфер одной трубы иначе вешает процесс, а нас вместе с ним.
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        let errData = errBox.data
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(message: String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(localized: "код \(p.terminationStatus)"))
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// Результат чтения трубы из фонового потока (читает один поток, второй ждёт группу).
private nonisolated final class DataBox: @unchecked Sendable { var data = Data() }

nonisolated enum Quarantine {
    /// Пометить приложение карантином, как браузер: Gatekeeper проверит его при первом запуске.
    static func mark(_ app: URL) -> Bool {
        let value = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));\(ProcessInfo.processInfo.processName);"
        let bytes = Array(value.utf8)
        return setxattr(app.path, "com.apple.quarantine", bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0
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
            return String(localized: "Подпись приложения повреждена или отсутствует.")
        }
        // Gatekeeper выключен — его мнение не спрашиваем.
        if let status = try? Shell.run("/usr/sbin/spctl", ["--status"]), status.contains("disabled") { return nil }
        if (try? Shell.run("/usr/sbin/spctl", ["-a", "-t", "exec", app.path])) == nil {
            return String(localized: "Gatekeeper не узнаёт разработчика: приложение не нотаризовано Apple.")
        }
        return nil
    }
}

// MARK: - Карточка

final class DMGCardController {
    nonisolated deinit {}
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
        panel.contentView = NSHostingView(rootView: DMGCardView(job: job, model: model) { [weak self] in self?.dismiss() })
    }

    func show() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let s = screen {
            panel.setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - 420 - 8, y: s.visibleFrame.maxY - 230 - 8))
        }
        panel.appearance = PanelStyle.appearance
        panel.orderFrontRegardless()
        model.visible = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53, e.windowNumber == self?.panel.windowNumber else { return e }
            MainActor.assumeIsolated { self?.dismiss() }
            return nil
        }
    }

    func dismiss() {
        if case .working = job.phase {} else { job.discard() }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.visible = false
        let p = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { p.orderOut(nil) }
    }
}

final class DMGCardPanel: NSPanel {
    nonisolated deinit {}
    override var canBecomeKey: Bool { true }
}

@Observable final class DMGCardModel {
    nonisolated deinit {}
    var visible = false
}

struct DMGCardView: View {
    let job: DMGJob
    let model: DMGCardModel
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var flight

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
        .floatingSurface(radius: Radius.panel)
        .offset(x: model.visible || reduceMotion ? 0 : 40)
        .opacity(model.visible ? 1 : 0)
        // Въезжает пружиной, уходит быстрее и без перелёта.
        .animation(model.visible ? Springs.panel : .easeOut(duration: 0.16), value: model.visible)
        .animation(Springs.gesture, value: job.phase)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(Spacing.l)
        .panelLook()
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
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: 56, height: 56)
            .scaleEffect(job.phase == .done && !reduceMotion ? 1.06 : 1)
        }
    }

    private var title: String {
        switch job.phase {
        case .offer:
            job.existing == nil ? String(localized: "Установить «\(job.name)»?")
                : job.isOlder ? String(localized: "Заменить «\(job.name)» более старой версией?")
                : String(localized: "Обновить «\(job.name)»?")
        case .working(let step): step
        case .warning: String(localized: "Проверка подписи не прошла")
        case .done: String(localized: "«\(job.name)» в «Программах»")
        case .failed: String(localized: "Не установлено")
        }
    }

    private var subtitle: String {
        switch job.phase {
        case .offer:
            if let old = job.existingVersion, job.existing != nil {
                let newVersion = job.version.isEmpty ? String(localized: "другая версия") : job.version
                return String(localized: "\(old) → \(newVersion), старая версия уйдёт в Корзину")
            }
            return [job.version.isEmpty ? nil : String(localized: "Версия \(job.version)"), job.trashImage ? String(localized: "образ уйдёт в Корзину") : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case .working: return String(localized: "Образ отключится после установки")
        case .warning(let problem): return String(localized: "\(problem) Устанавливай, только если доверяешь источнику.")
        case .done: return job.trashImage ? String(localized: "Образ отмонтирован и убран в Корзину") : String(localized: "Образ отмонтирован")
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
                Button(job.existing == nil ? String(localized: "Установить в «Программы»")
                       : job.isOlder ? String(localized: "Заменить на более старую") : String(localized: "Обновить")) { job.install() }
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
        Row(String(localized: "Убирать образ в Корзину")) {
            EmptyView()
        } trailing: {
            Toggle("", isOn: $trash).toggleStyle(TintedToggleStyle()).labelsHidden()
        }
    }
}
