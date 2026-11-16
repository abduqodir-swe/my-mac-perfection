import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Что умеет миниатюра снимка.
struct ShotActions {
    var copy: (Shot) -> Void
    var save: (Shot) -> Void
    var pin: (Shot) -> Void
    var edit: (Shot) -> Void
}

@Observable final class CardModel {
    enum Kind {
        case shot(Shot)
        /// Распознанный текст и QR: заголовок, текст, ссылка (если есть).
        case text(title: String, body: String, link: URL?)
    }
    let kind: Kind
    var hover = false
    var leaving = false
    var copied = false
    init(_ kind: Kind) { self.kind = kind }
}

/// Миниатюры в углу экрана: снимок вылетает из места съёмки в правый нижний угол, стопкой.
/// Сами уходят через 6 с; наведение курсора останавливает таймер.
final class ThumbnailCenter {
    private final class Entry {
        let panel: NSPanel
        let model: CardModel
        let screen: NSScreen
        var timer: DispatchWorkItem?
        init(panel: NSPanel, model: CardModel, screen: NSScreen) { self.panel = panel; self.model = model; self.screen = screen }
    }

    private var entries: [Entry] = []
    var actions = ShotActions(copy: { _ in }, save: { _ in }, pin: { _ in }, edit: { _ in })
    static let lifetime: TimeInterval = 6
    static let width: CGFloat = 232

    static func size(for shot: Shot) -> CGSize {
        let a = max(CGFloat(shot.image.width) / max(CGFloat(shot.image.height), 1), 0.2)
        var w = width, h = w / a
        if h > 190 { h = 190; w = max(h * a, 120) }
        if h < 84 { h = 84 }
        return CGSize(width: w.rounded(), height: h.rounded())
    }

    func show(_ shot: Shot) {
        let model = CardModel(.shot(shot))
        add(model, size: Self.size(for: shot), from: shot.rect, screen: shot.screen, image: shot.image)
    }

    func showText(title: String, body: String, link: URL?, from rect: NSRect, screen: NSScreen) {
        let model = CardModel(.text(title: title, body: body, link: link))
        add(model, size: CGSize(width: 280, height: link == nil ? 118 : 146), from: rect, screen: screen)
    }

    private func add(_ model: CardModel, size: CGSize, from rect: NSRect, screen: NSScreen, image: CGImage? = nil) {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let entry = Entry(panel: p, model: model, screen: screen)
        let view = CardView(model: model, actions: actions,
                            onHover: { [weak self, weak entry] h in guard let entry else { return }; self?.hover(entry, h) },
                            onClose: { [weak self, weak entry] in guard let entry else { return }; self?.dismiss(entry) })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        entries.insert(entry, at: 0)
        // Карточка сразу встаёт на своё место в стопке (без изменения размера окна: при перелёте между
        // экранами с разной плотностью окно оставалось с растянутой старой картинкой), а из места съёмки
        // к ней летит отдельное окно с самим снимком.
        let target = relayout(newSize: size)
        p.setFrame(target, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        if let image {
            let start = rect.width < 60 || rect.height < 60
                ? NSRect(x: rect.midX - 30, y: rect.midY - 30, width: 60, height: 60) : rect
            Flyer.fly(image, from: start, to: target) { p.alphaValue = 1 }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                p.animator().alphaValue = 1
            }
        }
        schedule(entry)
    }

    /// Стопка снизу вверх у правого нижнего угла экрана. Новая (`newSize`) — первая, её место возвращается;
    /// остальные сдвигаются только по высоте, размер их окон не меняется.
    @discardableResult
    private func relayout(newSize: CGSize? = nil) -> NSRect {
        var y: [CGDirectDisplayID: CGFloat] = [:]
        var first = NSRect.zero
        for (i, e) in entries.enumerated() {
            let v = e.screen.visibleFrame
            let size = (i == 0 ? newSize : nil) ?? e.panel.frame.size
            let base = y[e.screen.displayID] ?? v.minY + 16
            let target = NSRect(x: v.maxX - size.width - 16, y: base, width: size.width, height: size.height)
            y[e.screen.displayID] = base + size.height + 10
            if i == 0, newSize != nil { first = target; continue }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                e.panel.animator().setFrameOrigin(target.origin)
            }
        }
        return first
    }

    private func schedule(_ e: Entry) {
        e.timer?.cancel()
        let w = DispatchWorkItem { [weak self, weak e] in guard let e else { return }; self?.dismiss(e) }
        e.timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime, execute: w)
    }

    private func hover(_ e: Entry, _ on: Bool) {
        if on { e.timer?.cancel(); e.timer = nil } else { schedule(e) }
    }

    private func dismiss(_ e: Entry) {
        guard let i = entries.firstIndex(where: { $0 === e }) else { return }
        e.timer?.cancel()
        entries.remove(at: i)
        var f = e.panel.frame
        f.origin.x += f.width + 24
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            e.panel.animator().setFrame(f, display: true)
            e.panel.animator().alphaValue = 0
        }, completionHandler: { e.panel.orderOut(nil) })
        relayout()
    }

    func dismissAll() { entries.forEach { dismiss($0) } }

    /// Самопроверка: навести курсор на верхнюю миниатюру.
    func debugHover() { if let e = entries.first { e.model.hover = true; e.timer?.cancel() } }

    /// Самопроверка: номер окна верхней миниатюры.
    var debugWindowNumber: Int { entries.first?.panel.windowNumber ?? 0 }
}

/// Миниатюра: снимок; при наведении — кнопки и крестик. Снимок можно утащить в другое приложение.
struct CardView: View {
    let model: CardModel
    let actions: ShotActions
    let onHover: (Bool) -> Void
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack(alignment: .topLeading) {
            switch model.kind {
            case .shot(let shot): shotBody(shot)
            case .text(let title, let text, let link): textBody(title, text, link)
            }
            if model.hover, case .text = model.kind {
                closeButton.padding(7)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .padding(0.5)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.12)) { model.hover = h }
            onHover(h)
        }
        .environment(\.colorScheme, .dark)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.black.opacity(0.75)))
        }
        .buttonStyle(.plain)
        .help("Закрыть")
        .accessibilityLabel("Закрыть")
    }

    @ViewBuilder private func shotBody(_ shot: Shot) -> some View {
        GeometryReader { g in
            ZStack {
                // Картинка заполняет карточку и обрезается по ней — не раздвигает раскладку
                // (у широкой низкой области она шире карточки, и кнопки уезжали за край).
                Color.black
                    .overlay { Image(decorative: shot.image, scale: shot.scale).resizable().aspectRatio(contentMode: .fill) }
                    .clipped()
                if model.hover {
                    Color.black.opacity(0.62)
                    if g.size.height < 130 {
                        // Низкая карточка — один ряд значков, крестик — первым в ряду.
                        HStack(spacing: 6) {
                            closeButton.frame(width: 22)
                            buttons(shot, compact: true)
                        }
                        .padding(8)
                    } else {
                        VStack(spacing: 6) {
                            HStack { closeButton; Spacer() }.frame(height: 20)
                            HStack(spacing: 6) { buttons(shot, compact: false, range: 0..<2) }
                            HStack(spacing: 6) { buttons(shot, compact: false, range: 2..<4) }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .contentShape(Rectangle())
        .onDrag {
            let url = CaptureFiles.temporary(shot)
            return url.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()
        }
    }

    @ViewBuilder private func buttons(_ shot: Shot, compact: Bool, range: Range<Int> = 0..<4) -> some View {
        let all: [(String, String, () -> Void)] = [
            (model.copied ? "checkmark" : "doc.on.doc", model.copied ? "Скопировано" : "Копировать", {
                actions.copy(shot)
                withAnimation { model.copied = true }
            }),
            ("square.and.arrow.down", "Сохранить", { actions.save(shot); onClose() }),
            ("pin", "Закрепить", { actions.pin(shot); onClose() }),
            ("pencil.tip.crop.circle", "Править", { actions.edit(shot); onClose() }),
        ]
        ForEach(range, id: \.self) { i in
            CardButton(symbol: all[i].0, title: compact ? nil : all[i].1, action: all[i].2)
                .help(all[i].1)
                .accessibilityLabel(all[i].1)
        }
    }

    @ViewBuilder private func textBody(_ title: String, _ text: String, _ link: URL?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: link == nil ? "text.viewfinder" : "qrcode.viewfinder").foregroundStyle(ModuleColor.capture.color)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary)
            }
            Text(text).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(link == nil ? 4 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let link {
                Button("Открыть ссылку") { NSWorkspace.shared.open(link); onClose() }
                    .buttonStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.panelSolid)
    }
}

struct CardButton: View {
    let symbol: String
    /// Без подписи — компактная кнопка-значок (низкая карточка).
    let title: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                if let title { Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.16)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Полёт снимка из места съёмки в угол: окно-картинка (слой, растягивается без перерисовки).
enum Flyer {
    static func fly(_ image: CGImage, from start: NSRect, to target: NSRect, done: @escaping () -> Void) {
        let p = NSPanel(contentRect: start, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.contents = image
        v.layer?.contentsGravity = .resizeAspectFill
        v.layer?.cornerRadius = 14
        v.layer?.masksToBounds = true
        p.contentView = v
        p.setFrame(start, display: true)
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.42
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            p.animator().setFrame(target, display: true)
        }, completionHandler: {
            done()
            p.orderOut(nil)
        })
    }
}

/// Вспышка по контуру области в миг снимка.
enum Flash {
    static func show(_ rect: NSRect) {
        let r = rect.insetBy(dx: -3, dy: -3)
        let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: FlashView())
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(r, display: true)
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.4
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}

struct FlashView: View {
    var body: some View {
        ZStack {
            Color.white.opacity(0.18)
            Rectangle().strokeBorder(Color.white, lineWidth: 3)
                .shadow(color: .white, radius: 6)
        }
    }
}

/// Файлы снимков: папка сохранения, имена, временные копии для перетаскивания и «Править».
enum CaptureFiles {
    static let folderKey = ModuleDefaults(moduleID: "capture").key("folder")

    static var folder: URL {
        if let p = UserDefaults.standard.string(forKey: folderKey), !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Снимки экрана")
    }

    static func name(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'в' HH.mm.ss"
        return "Снимок экрана \(f.string(from: date)).png"
    }

    static func save(_ shot: Shot) -> URL? {
        guard let data = shot.png() else { return nil }
        let dir = folder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir.appendingPathComponent(name())
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(name().replacingOccurrences(of: ".png", with: " \(n).png"))
            n += 1
        }
        do { try data.write(to: url); return url } catch { return nil }
    }

    static func temporary(_ shot: Shot) -> URL? {
        guard let data = shot.png() else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Снимки", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name())
        try? data.write(to: url)
        return url
    }
}
