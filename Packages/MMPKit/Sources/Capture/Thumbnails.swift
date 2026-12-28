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
    /// Сохранить и дождаться итога: карточка уходит, только если файл записан. Не задано — `save`, и карточка уходит сразу.
    var trySave: (@MainActor (Shot) async -> Bool)? = nil
    /// Закрепить с полётом из рамки карточки. Не задано — `pin`.
    var pinFrom: ((Shot, NSRect) -> Void)? = nil
}

@Observable final class CardModel {
    nonisolated deinit {}
    enum Kind {
        case shot(Shot)
        /// Распознанный текст и QR: заголовок, текст, ссылка.
        case text(title: String, body: String, link: URL?)
    }
    let kind: Kind
    var hover = false
    var leaving = false
    var copied = false
    /// Идёт сохранение: кнопка ждёт итога.
    var saving = false
    /// Превью: верх снимка в пропорциях карточки, маленькое (строится не на главном потоке).
    var preview: CGImage?
    /// Готовый временный PNG для перетаскивания (готовится, пока курсор над карточкой).
    var dragURL: URL?
    init(_ kind: Kind) { self.kind = kind }
}

/// Миниатюры в углу экрана: снимок вылетает из места съёмки в правый нижний угол, стопкой.
/// Сами уходят через 6 с; наведение курсора останавливает таймер.
final class ThumbnailCenter {
    nonisolated deinit {}
    private final class Entry {
        nonisolated deinit {}
        let panel: NSPanel
        let model: CardModel
        let screen: NSScreen
        var timer: DispatchWorkItem?
        /// Место в стопке; сдвигается, когда приходят новые карточки.
        var target = NSRect.zero
        init(panel: NSPanel, model: CardModel, screen: NSScreen) { self.panel = panel; self.model = model; self.screen = screen }
    }

    private var entries: [Entry] = []
    var actions = ShotActions(copy: { _ in }, save: { _ in }, pin: { _ in }, edit: { _ in })
    /// Сколько карточка живёт без курсора (секунды); 0 — пока не закроют вручную (по умолчанию, решение автора).
    static let lifetimeKey = "module.capture.cardLifetime"
    static let lifetimeChoices: [(seconds: Int, title: String)] = [(0, String(localized: "Не закрывать")), (6, String(localized: "6 секунд")), (10, String(localized: "10 секунд")),
                                                                   (30, String(localized: "30 секунд")), (60, String(localized: "1 минута"))]
    static var lifetime: TimeInterval { TimeInterval(UserDefaults.standard.integer(forKey: lifetimeKey)) }
    static let width: CGFloat = 232

    /// Миниатюра всегда одной формы (решение автора): снимок любой формы заполняет её с обрезкой, по верхнему краю.
    static let cardSize = CGSize(width: 232, height: 134)
    static func size(for shot: Shot) -> CGSize { cardSize }

    func show(_ shot: Shot) {
        let model = CardModel(.shot(shot))
        let entry = add(model, size: Self.size(for: shot), screen: shot.screen, fadeIn: false)
        let start = Self.flightStart(shot.rect)
        let cardAspect = Self.cardSize.width / Self.cardSize.height
        let cardCover = CGSize(width: Self.cardSize.width * 2, height: Self.cardSize.height * 2)
        // Летит сам снимок; длинный (с прокруткой) или огромный — его верх, уменьшенный (предел текстуры Core Animation).
        let flightAspect = min(start.width / start.height, cardAspect)
        let w = CGFloat(shot.image.width), h = CGFloat(shot.image.height)
        let copyForFlight = w / h < flightAspect * 0.9 || max(w, h) > Preview.maxSide
        let flightCover = CGSize(width: start.width * shot.scale, height: start.height * shot.scale)
        if !copyForFlight { fly(entry, shot.image, from: start) }
        let box = UncheckedImage(shot.image)
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) {
                let card = Preview.top(box.image, aspect: cardAspect, cover: cardCover).map(UncheckedImage.init)
                let flight = copyForFlight ? Preview.top(box.image, aspect: flightAspect, cover: flightCover).map(UncheckedImage.init) : nil
                return (card, flight)
            }.value
            model.preview = made.0?.image
            if copyForFlight { self?.fly(entry, made.1?.image, from: start) }
        }
    }

    func showText(title: String, body: String, link: URL?, from rect: NSRect, screen: NSScreen) {
        let model = CardModel(.text(title: title, body: body, link: link))
        add(model, size: CGSize(width: 280, height: link == nil ? 118 : 146), screen: screen, fadeIn: true)
    }

    private static func flightStart(_ rect: NSRect) -> NSRect {
        rect.width < 60 || rect.height < 60 ? NSRect(x: rect.midX - 30, y: rect.midY - 30, width: 60, height: 60) : rect
    }

    @discardableResult
    private func add(_ model: CardModel, size: CGSize, screen: NSScreen, fadeIn: Bool) -> Entry {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        CaptureExclusion.add(p)
        p.appearance = PanelStyle.appearance
        p.isOpaque = false
        p.backgroundColor = .clear
        // Тень окна по форме карточки: как у плавающих панелей. Пересчитывается, когда карточка проявилась.
        p.hasShadow = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let entry = Entry(panel: p, model: model, screen: screen)
        // «Закрепить» из карточки: снимок перелетает из неё на место закрепа.
        var cardActions = actions
        let pin = actions.pin, pinFrom = actions.pinFrom
        cardActions.pin = { [weak p] shot in
            if let pinFrom, let p { pinFrom(shot, p.frame) } else { pin(shot) }
        }
        let view = CardView(model: model, actions: cardActions,
                            onHover: { [weak self, weak entry] h in guard let entry else { return }; self?.hover(entry, h) },
                            onClose: { [weak self, weak entry] in guard let entry else { return }; self?.dismiss(entry) })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        makeRoom(for: size.height, on: screen)
        entries.insert(entry, at: 0)
        // Карточка сразу встаёт на своё место в стопке (без изменения размера окна: при перелёте между
        // экранами с разной плотностью окно оставалось с растянутой старой картинкой), а из места съёмки
        // к ней летит отдельное окно с самим снимком.
        let target = relayout(newSize: size)
        p.setFrame(target, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        if fadeIn { reveal(entry) }
        schedule(entry)
        return entry
    }

    /// Стопка не выше экрана: самые старые карточки этого экрана уходят, пока новая не поместится.
    private func makeRoom(for height: CGFloat, on screen: NSScreen) {
        let limit = screen.visibleFrame.height - 32
        var same = entries.filter { $0.screen.displayID == screen.displayID }
        while let oldest = same.last, 16 + height + same.reduce(0, { $0 + $1.panel.frame.height + 10 }) > limit {
            same.removeLast()
            dismiss(oldest)
        }
    }

    /// Снимок летит в карточку; карточка проявляется, когда он долетел (если её ещё не закрыли).
    /// Место спрашивается в конце полёта: новый снимок мог сдвинуть стопку.
    private func fly(_ e: Entry, _ image: CGImage?, from start: NSRect) {
        guard alive(e) else { return }
        guard let image else { reveal(e); return }
        Flyer.fly(image, from: start, to: { [weak self, weak e] in
            guard let self, let e, self.alive(e) else { return nil }
            return e.target
        }, done: { [weak self, weak e] in
            guard let self, let e, self.alive(e) else { return }
            e.panel.alphaValue = 1
            e.panel.invalidateShadow()
        })
    }

    private func alive(_ e: Entry) -> Bool { entries.contains { $0 === e } }

    private func reveal(_ e: Entry) {
        // Следующим проходом: SwiftUI должен успеть нарисовать карточку, иначе тень по пустому окну.
        DispatchQueue.main.async { [weak e] in e?.panel.invalidateShadow() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            e.panel.animator().alphaValue = 1
        }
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
            e.target = target
            if i == 0, newSize != nil { first = target; continue }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                // setFrameOrigin через animator окно не двигает — только setFrame.
                e.panel.animator().setFrame(target, display: true)
            }
        }
        return first
    }

    private func schedule(_ e: Entry) {
        e.timer?.cancel()
        e.timer = nil
        guard Self.lifetime > 0 else { return }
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
            // Уход быстрее появления.
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            e.panel.animator().setFrame(f, display: true)
            e.panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { e.panel.orderOut(nil) } })
        relayout()
    }

    func dismissAll() { entries.forEach { dismiss($0) } }

    /// Самопроверка: навести курсор на верхнюю миниатюру.
    func debugHover() { if let e = entries.first { e.model.hover = true; e.timer?.cancel() } }

    /// Самопроверка: номер окна верхней миниатюры.
    var debugWindowNumber: Int { entries.first?.panel.windowNumber ?? 0 }
}

/// Миниатюра: снимок; при наведении — кнопки и крестик. Снимок можно утащить в другое приложение — и с кнопок тоже.
struct CardView: View {
    let model: CardModel
    let actions: ShotActions
    let onHover: (Bool) -> Void
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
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
        // Обводка как у панелей, чуть плотнее: карточка лежит на любом фоне.
        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .padding(0.5)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.12)) { model.hover = h }
            onHover(h)
            if h, case .shot(let shot) = model.kind, model.dragURL == nil { prepareDrag(shot) }
        }
        .modifier(CardLook(text: isText))
    }

    private var isText: Bool { if case .text = model.kind { true } else { false } }

    /// У снимка ✕ не только убирает карточку, но и стирает его из буфера обмена и истории.
    private var closeButton: some View {
        let hint = isText ? String(localized: "Закрыть") : String(localized: "Закрыть и стереть из буфера")
        return Button {
            if case .shot(let shot) = model.kind { shot.forget() }
            onClose()
        } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.black.opacity(0.75)))
        }
        .buttonStyle(TapButtonStyle())
        .help(hint)
        .accessibilityLabel(hint)
    }

    @ViewBuilder private func shotBody(_ shot: Shot) -> some View {
        GeometryReader { g in
            ZStack {
                // Превью заполняет карточку по верхнему краю и обрезается по ней — не раздвигает раскладку
                // (у широкой низкой области оно шире карточки, и кнопки уезжали за край).
                Color.black
                    .overlay(alignment: .top) {
                        if let preview = model.preview {
                            Image(decorative: preview, scale: 1).resizable().aspectRatio(contentMode: .fill)
                                // При наведении снимок размывается — плитки читаются на любом фоне.
                                .blur(radius: model.hover ? 9 : 0, opaque: true)
                        }
                    }
                    .clipped()
                if model.hover {
                    // Плитки 2×2 на размытом снимке (выбор автора 26.11.2026): одноцветные тёмные, без цветов.
                    // Крестик — в левом верхнем углу, плитки — справа от него.
                    Color.black.opacity(0.28)
                    HStack(alignment: .top, spacing: 6) {
                        closeButton
                        VStack(spacing: 5) {
                            HStack(spacing: 5) { buttons(shot, range: 0..<2) }
                            HStack(spacing: 5) { buttons(shot, range: 2..<4) }
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .contentShape(Rectangle())
        .onDrag { dragItem(shot) }
    }

    /// Временный PNG для перетаскивания — заранее, пока курсор над карточкой (пишется не на главном потоке).
    private func prepareDrag(_ shot: Shot) {
        Task { model.dragURL = await shot.temporaryURL() }
    }

    /// Готовый файл отдаём сразу; не готов — обещание файла: PNG допишется не на главном потоке, когда его попросят.
    private func dragItem(_ shot: Shot) -> NSItemProvider {
        if let url = model.dragURL, let item = NSItemProvider(contentsOf: url) { return item }
        let item = NSItemProvider()
        item.suggestedName = (CaptureFiles.name(shot.date) as NSString).deletingPathExtension
        let box = UncheckedShot(shot)
        item.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { done in
            Task { @MainActor in
                let url = await box.shot.temporaryURL()
                done(url, false, url == nil ? CocoaError(.fileWriteUnknown) : nil)
            }
            return nil
        }
        return item
    }

    @ViewBuilder private func buttons(_ shot: Shot, range: Range<Int>) -> some View {
        let all: [(String, String, () -> Void)] = [
            (model.copied ? "checkmark" : "doc.on.doc", model.copied ? String(localized: "Скопировано") : String(localized: "Копировать"), {
                actions.copy(shot)
                withAnimation { model.copied = true }
            }),
            ("square.and.arrow.down", model.saving ? String(localized: "Сохраняю…") : String(localized: "Сохранить"), { save(shot) }),
            ("pin", String(localized: "Закрепить"), { actions.pin(shot); onClose() }),
            ("pencil.tip.crop.circle", String(localized: "Править"), { actions.edit(shot); onClose() }),
        ]
        ForEach(range, id: \.self) { i in
            CardButton(symbol: all[i].0, title: all[i].1, action: all[i].2)
                .help(all[i].1)
                .accessibilityLabel(all[i].1)
        }
    }

    /// Карточка уходит, только если файл записан: при ошибке остаётся — снимок не потерян, можно повторить или утащить.
    private func save(_ shot: Shot) {
        guard let trySave = actions.trySave else { actions.save(shot); onClose(); return }
        guard !model.saving else { return }
        model.saving = true
        Task {
            let ok = await trySave(shot)
            model.saving = false
            if ok { onClose() }
        }
    }

    @ViewBuilder private func textBody(_ title: String, _ text: String, _ link: URL?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: link == nil ? "text.viewfinder" : "qrcode.viewfinder")
                    .foregroundStyle(ModuleColor.capture.color)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            Text(text).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .lineLimit(link == nil ? 4 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let link {
                Button(String(localized: "Открыть ссылку")) {
                    NSWorkspace.shared.open(link)
                    onClose()
                }
                .buttonStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.panelSolid)
    }
}

/// Снимок всегда тёмный (плитки лежат на фото), текстовая карточка следует виду всплывающих окон.
private struct CardLook: ViewModifier {
    let text: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if text { content.panelLook() } else { content.environment(\.colorScheme, .dark) }
    }
}

struct CardButton: View {
    let symbol: String
    /// Без подписи — компактная кнопка-значок (низкая карточка).
    let title: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                if let title { Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                shape.fill(Color(white: 0.08).opacity(0.58))
                    .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TapButtonStyle())
    }
}

/// Кнопка карточки срабатывает по щелчку без сдвига (onTapGesture): протяжка, начатая на кнопке,
/// уходит в перетаскивание снимка. При наведении — подсветка.
struct TapButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tappable(configuration: configuration) }

    private struct Tappable: View {
        let configuration: PrimitiveButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            configuration.label
                .brightness(hover ? 0.12 : 0)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .onTapGesture { configuration.trigger() }
                // Карточка никогда не активное окно: первый же щелчок должен нажимать, как у обычной кнопки.
                .allowsWindowActivationEvents(true)
        }
    }
}

/// Снимок для замыкания, которое система зовёт не на главном потоке (обещание файла при перетаскивании).
nonisolated struct UncheckedShot: @unchecked Sendable {
    let shot: Shot
    init(_ s: Shot) { shot = s }
}

/// Полёт снимка (в угол или в закреп): окно-картинка. Картинка заполняет окно с обрезкой, прижатая к верху:
/// в начале совпадает с областью, в конце — с превью карточки или с закрепом. Растягивается слоем, без перерисовки.
enum Flyer {
    /// `target` спрашивается и в начале, и в конце: если место сдвинулось, пока летели (новый снимок), — короткий доскок.
    /// На лету не перенацеливаем: прерванная анимация зовёт завершение раньше времени. nil — лететь некуда.
    static func fly(_ image: CGImage, from start: NSRect, to target: @escaping () -> NSRect?, radius: CGFloat = 14,
                    done: @escaping () -> Void) {
        guard let first = target() else { return }
        let p = NSPanel(contentRect: start, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        CaptureExclusion.add(p)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = TopFillView(image, radius: radius)
        p.setFrame(start, display: true)
        p.orderFrontRegardless()
        move(p, to: first, duration: 0.42) {
            if let now = target(), !now.equalTo(first) {
                move(p, to: now, duration: 0.2) {
                    done()
                    p.orderOut(nil)
                }
            } else {
                done()
                p.orderOut(nil)
            }
        }
    }

    private static func move(_ p: NSPanel, to rect: NSRect, duration: TimeInterval, then: @escaping () -> Void) {
        // Завершение анимации приходит на главном потоке.
        let next = UncheckedAction(then)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            p.animator().setFrame(rect, display: true)
        }, completionHandler: { MainActor.assumeIsolated { next.run() } })
    }
}

nonisolated struct UncheckedAction: @unchecked Sendable {
    let run: () -> Void
    init(_ r: @escaping () -> Void) { run = r }
}

/// Картинка «заполнить с обрезкой», прижатая к верхнему краю (по ширине — по центру).
private final class TopFillView: NSView {
    nonisolated deinit {}
    private let picture = CALayer()
    private let pixels: CGSize

    init(_ image: CGImage, radius: CGFloat) {
        pixels = CGSize(width: max(image.width, 1), height: max(image.height, 1))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        picture.contents = image
        picture.contentsGravity = .resize
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let k = max(newSize.width / pixels.width, newSize.height / pixels.height)
        let w = pixels.width * k, h = pixels.height * k
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = CGRect(x: (newSize.width - w) / 2, y: newSize.height - h, width: w, height: h)
        CATransaction.commit()
    }
}

/// Уменьшенные копии снимка для слоёв (карточка, полёт, закреп): длинный снимок с прокруткой — до 40 000 px,
/// а у Core Animation предел текстуры. Строятся не на главном потоке; у копии своё хранилище — исходник она не держит.
nonisolated enum Preview {
    /// Больше этого по стороне слою не отдаём.
    static let maxSide: CGFloat = 8192

    /// Верх снимка: срезать снизу всё, что выше пропорции `aspect` (ширина / высота), и уменьшить, пока копия
    /// ещё покрывает `cover` пикселей (и не больше `maxSide`).
    static func top(_ image: CGImage, aspect: CGFloat, cover: CGSize) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w >= 1, h >= 1, aspect > 0 else { return nil }
        let ch = min(h, max(1, (w / aspect).rounded()))
        let k = min(1, max(cover.width / w, cover.height / ch), maxSide / max(w, ch))
        return draw(image, crop: CGRect(x: 0, y: 0, width: w, height: ch), scale: k)
    }

    /// Целиком, не больше `maxSide` по большей стороне.
    static func limited(_ image: CGImage, maxSide side: CGFloat) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w >= 1, h >= 1 else { return nil }
        return draw(image, crop: CGRect(x: 0, y: 0, width: w, height: h), scale: min(1, side / max(w, h)))
    }

    /// `crop` — в пикселях, от верхнего левого угла (как у `cropping(to:)`).
    private static func draw(_ image: CGImage, crop: CGRect, scale k: CGFloat) -> CGImage? {
        let whole = crop.width == CGFloat(image.width) && crop.height == CGFloat(image.height)
        guard let part = whole ? image : image.cropping(to: crop) else { return nil }
        let ow = max(1, Int((crop.width * k).rounded())), oh = max(1, Int((crop.height * k).rounded()))
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = own.flatMap({ CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: info) })
                ?? CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: ow, height: oh))
        return ctx.makeImage()
    }
}

/// Вспышка по контуру области в миг снимка.
enum Flash {
    static func show(_ rect: NSRect) {
        let r = rect.insetBy(dx: -3, dy: -3)
        let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        CaptureExclusion.add(p)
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
        }, completionHandler: { MainActor.assumeIsolated { p.orderOut(nil) } })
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

/// Файлы снимков: папка сохранения, имена, запись на диск.
enum CaptureFiles {
    static let folderKey = ModuleDefaults(moduleID: "capture").key("folder")

    static var folder: URL {
        if let p = UserDefaults.standard.string(forKey: folderKey), !p.isEmpty { return URL(fileURLWithPath: p) }
        let pictures = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        // Папка, куда снимки уже сохранялись, остаётся той же при смене языка интерфейса.
        let russian = pictures.appendingPathComponent("Снимки экрана")
        if FileManager.default.fileExists(atPath: russian.path) { return russian }
        return pictures.appendingPathComponent(String(localized: "Снимки экрана", comment: "Default folder name for saved screenshots, inside ~/Pictures"))
    }

    /// Имя файла по времени снимка (не сохранения).
    nonisolated static func name(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = String(localized: "yyyy-MM-dd 'в' HH.mm.ss", comment: "Date format in screenshot file names; quoted text is literal")
        return String(localized: "Снимок экрана \(f.string(from: date)).png", comment: "Screenshot file name; %@ is the date and time")
    }

    /// Не удалось сохранить; `message` — причина словами для тоста.
    nonisolated struct SaveError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// В папку сохранения. PNG — готовый у снимка, запись — не на главном потоке.
    static func save(_ shot: Shot) async throws -> URL {
        guard let data = await shot.pngData() else { throw SaveError(message: String(localized: "Не удалось сохранить")) }
        let dir = folder, base = name(shot.date)
        return try await Task.detached(priority: .userInitiated) {
            try CaptureFiles.write(data, named: base, in: dir)
        }.value
    }

    nonisolated private static func write(_ data: Data, named base: String, in dir: URL) throws -> URL {
        let fm = FileManager.default
        // Папка на отключённом диске: создать её не выйдет, а ошибка была бы про права.
        let parts = dir.standardizedFileURL.pathComponents
        if parts.count > 2, parts[1] == "Volumes", !fm.fileExists(atPath: "/Volumes/\(parts[2])") {
            throw SaveError(message: String(localized: "Папка недоступна, диск отключён"))
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let stem = (base as NSString).deletingPathExtension
            var n = 1
            while true {
                let url = dir.appendingPathComponent(n == 1 ? base : "\(stem) \(n).png")
                n += 1
                if fm.fileExists(atPath: url.path) { continue }
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    return url
                } catch let e as NSError where (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError)
                    || (e.domain == NSPOSIXErrorDomain && e.code == Int(EEXIST)) {
                    // Имя только что заняло другое сохранение того же снимка (время то же) — берём следующее.
                    continue
                }
            }
        } catch {
            throw SaveError(message: explain(error))
        }
    }

    /// Причина словами вместо системной ошибки.
    nonisolated private static func explain(_ error: Error) -> String {
        let ns = error as NSError
        let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix: Int? = ns.domain == NSPOSIXErrorDomain ? ns.code : under?.domain == NSPOSIXErrorDomain ? under?.code : nil
        let cocoa: Int? = ns.domain == NSCocoaErrorDomain ? ns.code : nil
        let full = [CocoaError.Code.fileWriteOutOfSpace.rawValue]
        let denied = [CocoaError.Code.fileWriteNoPermission.rawValue, CocoaError.Code.fileWriteVolumeReadOnly.rawValue]
        if let c = cocoa, full.contains(c) { return String(localized: "Нет места на диске") }
        if let p = posix, [ENOSPC, EDQUOT].contains(Int32(truncatingIfNeeded: p)) { return String(localized: "Нет места на диске") }
        if let c = cocoa, denied.contains(c) { return String(localized: "Нет доступа к папке, выбери другую") }
        if let p = posix, [EACCES, EPERM, EROFS].contains(Int32(truncatingIfNeeded: p)) {
            return String(localized: "Нет доступа к папке, выбери другую")
        }
        return String(localized: "Не удалось сохранить")
    }
}
