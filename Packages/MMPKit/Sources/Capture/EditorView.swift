import AppKit
import Core
import SwiftUI

/// Снимок с пометками. Один и тот же код рисует и в редакторе, и в готовый файл.
struct AnnotatedImage: View {
    let model: EditorModel
    /// В редакторе: текст, который сейчас набирают, рисует поле ввода, а не холст.
    var editing = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: model.image, scale: model.scale).resizable().interpolation(.high)
            Canvas { ctx, _ in
                for a in model.annotations { Self.draw(a, in: &ctx, model: model, skipText: editing && a.id == model.editing) }
                if let d = model.draft { Self.draw(d, in: &ctx, model: model, skipText: false) }
            }
        }
        .frame(width: model.size.width, height: model.size.height)
    }

    static func draw(_ a: Annotation, in ctx: inout GraphicsContext, model: EditorModel, skipText: Bool) {
        let w = a.weight.line
        switch a.kind {
        case let .arrow(s, e):
            let dx = e.x - s.x, dy = e.y - s.y, len = hypot(dx, dy)
            guard len > 1 else { return }
            let ux = dx / len, uy = dy / len, nx = -uy, ny = ux
            let head = min(max(w * 3.4, 14), len * 0.6), half = max(w * 1.9, 8)
            let base = CGPoint(x: e.x - ux * head, y: e.y - uy * head)
            var shaft = Path()
            shaft.move(to: s)
            shaft.addLine(to: CGPoint(x: base.x + ux * 1, y: base.y + uy * 1))
            var tip = Path()
            tip.move(to: e)
            tip.addLine(to: CGPoint(x: base.x + nx * half, y: base.y + ny * half))
            tip.addLine(to: CGPoint(x: base.x - nx * half, y: base.y - ny * half))
            tip.closeSubpath()
            var c = ctx
            c.addFilter(.shadow(color: .black.opacity(0.35), radius: 2, x: 0, y: 1))
            c.stroke(shaft, with: .color(a.ink.line), style: StrokeStyle(lineWidth: w, lineCap: .round))
            c.fill(tip, with: .color(a.ink.line))
        case let .rect(r):
            var c = ctx
            c.addFilter(.shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1))
            c.stroke(Path(roundedRect: r, cornerRadius: 4), with: .color(a.ink.line), lineWidth: w)
        case let .text(p, t):
            // Пустая надпись видна только пока её набирают (под полем ввода).
            if !skipText, a.isBlankText { return }
            let f = a.weight.font
            let size = TextPlaque.size(t, font: f)
            ctx.fill(Path(roundedRect: CGRect(origin: p, size: size), cornerRadius: f * 0.32), with: .color(a.ink.plaque))
            if !skipText {
                ctx.draw(Text(t).font(.system(size: f, weight: .semibold)).foregroundColor(.white),
                         at: CGPoint(x: p.x + f * 0.45, y: p.y + f * 0.25), anchor: .topLeading)
            }
        case let .blur(r):
            guard r.width > 0, r.height > 0 else { return }
            if let m = model.mosaic {
                var c = ctx
                c.clip(to: Path(r.integral))
                c.draw(Image(decorative: m, scale: 1).interpolation(.none), in: CGRect(origin: .zero, size: model.size))
            } else {
                ctx.fill(Path(r), with: .color(.gray))
            }
        case let .step(cp, n):
            let d = a.weight.step
            let r = CGRect(x: cp.x - d / 2, y: cp.y - d / 2, width: d, height: d)
            var c = ctx
            c.addFilter(.shadow(color: .black.opacity(0.35), radius: 2, x: 0, y: 1))
            c.fill(Path(ellipseIn: r), with: .color(a.ink.plaque))
            ctx.stroke(Path(ellipseIn: r.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
            ctx.draw(Text("\(n)").font(.system(size: d * 0.5, weight: .bold)).foregroundColor(.white), at: cp, anchor: .center)
        case let .marker(ps):
            guard let first = ps.first else { return }
            var path = Path()
            path.move(to: first)
            for q in ps.dropFirst() { path.addLine(to: q) }
            var c = ctx
            c.blendMode = .multiply
            c.stroke(path, with: .color(a.ink.line.opacity(0.45)), style: StrokeStyle(lineWidth: w * 4, lineCap: .round, lineJoin: .round))
        }
    }
}

struct EditorView: View {
    let model: EditorModel
    let onSave: () -> Void
    let onCopy: () -> Void
    let onPin: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            EditorToolbar(model: model)
            GeometryReader { g in
                let fit = Self.fit(model, in: g.size)
                // Высокий снимок листается; жесты холста считают в его собственных координатах.
                ScrollView(.vertical) {
                    EditorCanvas(model: model, zoom: fit.zoom)
                        .frame(width: model.size.width * fit.zoom, height: model.size.height * fit.zoom)
                        .padding(.vertical, 20)
                        .frame(minWidth: g.size.width, minHeight: g.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.top)
                .onAppear { apply(fit) }
                .onChange(of: fit) { _, f in apply(f) }
            }
            .modifier(CanvasBackdrop())
            EditorBottomBar(model: model, onSave: onSave, onCopy: onCopy, onPin: onPin)
        }
        .panelLook()
    }

    private struct Fit: Equatable {
        var zoom: CGFloat
        var tall: Bool
    }

    /// Обычный снимок вписывается в окно целиком. Очень высокий (склейка прокруткой) — по ширине и листается:
    /// иначе он сжался бы в узкую полоску. «%» внизу переключает его на «целиком».
    private static func fit(_ model: EditorModel, in size: CGSize) -> Fit {
        let w = model.size.width, h = model.size.height
        guard w > 0, h > 0 else { return Fit(zoom: 1, tall: false) }
        let avail = CGSize(width: size.width - 40, height: size.height - 40)
        let zw = min(1, avail.width / w), zh = avail.height / h
        let tall = zh < zw * 0.5
        if tall, !model.fitAll { return Fit(zoom: max(0.01, min(1, (avail.width - 16) / w)), tall: true) }
        return Fit(zoom: max(0.01, min(zw, zh)), tall: tall)
    }

    private func apply(_ f: Fit) {
        model.zoom = f.zoom
        model.tall = f.tall
    }
}

/// Поле вокруг снимка: в «Острове» почти чёрное, в системном виде — как в «Просмотре».
private struct CanvasBackdrop: ViewModifier {
    @Environment(\.themeStyle) private var style
    func body(content: Content) -> some View {
        content.background(style == .native ? Color(nsColor: .underPageBackgroundColor) : Color(white: 0.09))
    }
}

struct EditorToolbar: View {
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: 2) {
                ForEach(Tool.allCases) { t in
                    let on = model.tool == t
                    Button { model.finishEditing(); model.tool = t } label: {
                        Self.glyph(t.symbol)
                            .frame(width: 32, height: 28)
                            .foregroundStyle(Palette.textPrimary)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Palette.fillStrong : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Self.tip(t.title, String(t.key).uppercased()))
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Divider().frame(height: 22)
            HStack(spacing: 4) {
                ForEach(Ink.allCases) { ink in
                    let on = model.ink == ink
                    Button { model.ink = ink } label: {
                        Circle().fill(ink.line)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(ink == .black ? 0.4 : 0), lineWidth: 1))
                            .frame(width: 16, height: 16)
                            .padding(3)
                            // Выбранный — белое кольцо с зазором: видно на любом цвете, в том числе на жёлтом.
                            .overlay(Circle().strokeBorder(on ? Palette.textPrimary : .clear, lineWidth: 1.5))
                            .frame(width: 26, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ink.title)
                    .accessibilityLabel(ink.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Picker("", selection: $model.weight) {
                ForEach(Weight.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            .help("Толщина")
            Spacer()
            HStack(spacing: 2) {
                Button { model.undo() } label: { Self.glyph("arrow.uturn.backward").frame(width: 32, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(!model.canUndo)
                    // Пока набирают надпись, ⌘Z/⌘⇧Z/⌘C/⌘S — правке текста (меню «Правка»), а не всему снимку.
                    .keyboardShortcut(model.editing == nil ? KeyboardShortcut("z", modifiers: .command) : nil)
                    .help(Self.tip(String(localized: "Отменить"), "⌘Z")).accessibilityLabel("Отменить")
                Button { model.redo() } label: { Self.glyph("arrow.uturn.forward").frame(width: 32, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(!model.canRedo)
                    .keyboardShortcut(model.editing == nil ? KeyboardShortcut("z", modifiers: [.command, .shift]) : nil)
                    .help(Self.tip(String(localized: "Вернуть"), "⌘⇧Z")).accessibilityLabel("Вернуть")
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, Spacing.m)
        .frame(height: 46)
        .background(Palette.panelSolid)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.panelBorder).frame(height: 1) }
    }

    /// Все значки панели — одного кегля и толщины.
    private static func glyph(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: .medium))
    }

    /// Подсказка с клавишей: «Стрелка · A».
    private static func tip(_ title: String, _ key: String) -> Text {
        Text(verbatim: "\(title) · \(key)")
    }
}

struct EditorBottomBar: View {
    let model: EditorModel
    let onSave: () -> Void
    let onCopy: () -> Void
    let onPin: () -> Void

    var body: some View {
        let r = model.crop ?? CGRect(origin: .zero, size: model.size)
        HStack(spacing: Spacing.m) {
            HStack(spacing: 0) {
                Text("\(Int(r.width * model.scale)) × \(Int(r.height * model.scale)) пикс · ")
                let percent = Text("\(Int((model.zoom * 100).rounded())) %")
                if model.tall {
                    // Высокий снимок: по ширине с прокруткой или целиком (для обрезки).
                    Button { model.fitAll.toggle() } label: {
                        HStack(spacing: 3) {
                            percent
                            Image(systemName: model.fitAll ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Palette.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(model.fitAll ? String(localized: "По ширине окна") : String(localized: "Вписать целиком"))
                } else {
                    percent
                }
            }
            .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            if model.crop != nil {
                Button("Сбросить обрезку") { model.checkpoint(); model.crop = nil }
                    .buttonStyle(.secondary)
            }
            Spacer()
            Button("Закрепить", action: onPin).buttonStyle(.secondary)
            Button("Сохранить", action: onSave).buttonStyle(.secondary)
                .keyboardShortcut(model.editing == nil ? KeyboardShortcut("s", modifiers: .command) : nil)
            Button("Копировать", action: onCopy).buttonStyle(.primary)
                .keyboardShortcut(model.editing == nil ? KeyboardShortcut("c", modifiers: .command) : nil)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: 50)
        .background(Palette.panelSolid)
        .overlay(alignment: .top) { Rectangle().fill(Palette.panelBorder).frame(height: 1) }
    }
}

/// Холст: снимок с пометками и жесты инструментов. Координаты жестов делятся на масштаб — пометки живут в точках снимка.
struct EditorCanvas: View {
    @Bindable var model: EditorModel
    let zoom: CGFloat
    @State private var moving: (original: Annotation, checkpointed: Bool)?
    @State private var started = false
    /// Этот щелчок закончил набор надписи — новую им не начинать.
    @State private var endedEdit = false
    @FocusState private var textFocus: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            AnnotatedImage(model: model)
                .scaleEffect(zoom, anchor: .topLeading)
                .frame(width: model.size.width * zoom, height: model.size.height * zoom, alignment: .topLeading)
            cropShade
            if let id = model.selected, model.editing == nil, let a = model.annotations.first(where: { $0.id == id }) {
                let b = a.bounds.insetBy(dx: -5, dy: -5)
                ZStack {
                    Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 2.5)
                    Rectangle().stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                }
                    .frame(width: b.width * zoom, height: b.height * zoom)
                    .offset(x: b.minX * zoom, y: b.minY * zoom)
                    .allowsHitTesting(false)
            }
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
            textField
        }
        .clipped()
        .pointerStyle(pointer)
    }

    private var pointer: PointerStyle {
        switch model.tool {
        case .text: .horizontalText
        case .select: .default
        default: .rectSelection
        }
    }

    @ViewBuilder private var cropShade: some View {
        if let c = model.cropDraft ?? model.crop {
            let full = CGRect(origin: .zero, size: CGSize(width: model.size.width * zoom, height: model.size.height * zoom))
            let r = CGRect(x: c.minX * zoom, y: c.minY * zoom, width: c.width * zoom, height: c.height * zoom)
            Path { p in p.addRect(full); p.addRect(r) }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            Rectangle().stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var textField: some View {
        if let id = model.editing, let a = model.annotations.first(where: { $0.id == id }), case let .text(p, t) = a.kind {
            let f = a.weight.font
            TextField("", text: Binding(get: { t }, set: { model.editText($0) }))
            .textFieldStyle(.plain)
            .font(.system(size: f * zoom, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: max(TextPlaque.size(t + "  ", font: f).width * zoom, 60))
            .offset(x: (p.x + f * 0.45) * zoom, y: (p.y + f * 0.22) * zoom)
            .focused($textFocus)
            .id(id)
            .onAppear { textFocus = true }
            .onSubmit { model.finishEditing() }
        }
    }

    private func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / zoom, y: p.y / zoom) }

    private func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func changed(_ v: DragGesture.Value) {
        let s = pt(v.startLocation), p = pt(v.location)
        if !started {
            started = true
            if model.editing != nil {
                model.finishEditing()
                endedEdit = true
            }
            switch model.tool {
            case .select:
                if let a = model.hitTest(s) { model.select(a); moving = (a, false) } else { model.selected = nil }
            case .arrow: model.draft = Annotation(kind: .arrow(s, s), ink: model.ink, weight: model.weight)
            case .rect: model.draft = Annotation(kind: .rect(CGRect(origin: s, size: .zero)), ink: model.ink, weight: model.weight)
            case .blur: model.draft = Annotation(kind: .blur(CGRect(origin: s, size: .zero)), ink: model.ink, weight: model.weight)
            case .marker: model.draft = Annotation(kind: .marker([s]), ink: model.ink, weight: model.weight)
            case .crop: model.cropDraft = CGRect(origin: s, size: .zero)
            case .text, .step: break
            }
            return
        }
        switch model.tool {
        case .select:
            guard let m = moving else { return }
            if !m.checkpointed { model.checkpoint(); moving?.checkpointed = true }
            model.replace(m.original.moved(by: CGSize(width: p.x - s.x, height: p.y - s.y)))
        case .arrow: model.draft?.kind = .arrow(s, p)
        case .rect: model.draft?.kind = .rect(rect(s, p))
        case .blur: model.draft?.kind = .blur(rect(s, p))
        case .marker:
            if case var .marker(ps) = model.draft?.kind, let last = ps.last, hypot(p.x - last.x, p.y - last.y) > 1.5 {
                ps.append(p)
                model.draft?.kind = .marker(ps)
            }
        case .crop:
            // Черновик сброшен по Esc — эта протяжка уже ничего не обрезает.
            guard model.cropDraft != nil else { return }
            let full = CGRect(origin: .zero, size: model.size)
            model.cropDraft = rect(s, p).intersection(full)
        case .text, .step: break
        }
    }

    private func ended(_ v: DragGesture.Value) {
        defer { started = false; moving = nil; endedEdit = false }
        let p = pt(v.location)
        switch model.tool {
        case .text:
            if let a = model.hitTest(p), case .text = a.kind {
                model.beginEditing(a)
            } else if !endedEdit {
                model.addText(at: CGPoint(x: p.x, y: p.y - model.weight.font * 0.7))
            }
        case .step:
            model.add(Annotation(kind: .step(p, model.nextStep), ink: model.ink, weight: model.weight))
        case .crop:
            if let c = model.cropDraft, c.width > 8, c.height > 8 { model.checkpoint(); model.crop = c.integral }
            model.cropDraft = nil
        case .select: break
        default:
            guard let d = model.draft else { return }
            model.draft = nil
            let b = d.bounds
            let ok: Bool = switch d.kind {
            case .marker(let ps): ps.count > 2
            case .arrow: hypot(b.width, b.height) > 6
            default: b.width > 4 && b.height > 4
            }
            if ok { model.add(d) }
        }
    }
}

/// Окна правки снаружи модуля: повторный запуск приложения (Dock, Finder, Spotlight) выводит открытый редактор вперёд.
public enum EditorWindows {
    static let id = NSUserInterfaceItemIdentifier("capture.editor")

    /// Вывести вперёд открытый редактор (свёрнутый — развернуть). false — открытых нет.
    @discardableResult public static func bringForward() -> Bool {
        let open = NSApp.windows.filter { $0.identifier == id && ($0.isVisible || $0.isMiniaturized) }
        guard let w = NSApp.orderedWindows.first(where: { o in open.contains { $0 === o } }) ?? open.first else { return false }
        NSApp.activate()
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        return true
    }
}

/// Делегат окна редактора: спрашивает перед закрытием с неотданными правками и сообщает о закрытии.
private final class EditorWindowDelegate: NSObject, NSWindowDelegate {
    nonisolated deinit {}
    let model: EditorModel
    /// Скопировать готовый снимок; false — не получилось.
    var copyImage: () -> Bool = { false }
    var willClose: (NSWindow) -> Void = { _ in }

    init(model: EditorModel) { self.model = model }

    /// Красная кнопка, ⌘W и Esc идут сюда (performClose); «Закрепить» закрывает окно напрямую, без вопроса.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        model.finishEditing()
        guard model.hasUnexportedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Закрыть без сохранения?")
        alert.informativeText = String(localized: "Пометки пропадут.")
        alert.addButton(withTitle: String(localized: "Копировать и закрыть"))
        alert.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: String(localized: "Не сохранять"))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        alert.beginSheetModal(for: sender) { [weak self, weak sender] r in
            MainActor.assumeIsolated {
                guard let self, let sender else { return }
                switch r {
                case .alertFirstButtonReturn: if self.copyImage() { sender.close() }
                case .alertThirdButtonReturn: sender.close()
                default: break
                }
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        willClose(w)
    }
}

/// Окна редактора. Каждое живёт, пока открыто; закрытое отпускает снимок и модель.
/// Пока открыт хоть один редактор, у приложения есть значок в Dock и меню: окно находится через ⌘Tab,
/// а ⌘C/⌘V/⌘Z работают в надписях.
final class EditorCenter {
    nonisolated deinit {}
    private struct Entry {
        let window: NSWindow
        let model: EditorModel
        let delegate: EditorWindowDelegate
    }

    private var entries: [Entry] = []
    private var monitor: Any?
    /// Откуда пришли к первому редактору — туда вернуть фокус, если под последним закрытым нет чужого окна.
    private var previous: NSRunningApplication?
    var onSave: (Shot) -> Void = { _ in }
    var onPin: (Shot) -> Void = { _ in }

    /// onPin — вместо общего «Закрепить» для этого окна (правка закреплённого снимка закрепляет его снова).
    /// onClosedWithoutExport — окно закрыли, ничего не скопировав, не сохранив и не закрепив.
    /// onClosed — при любом закрытии (вернуть спрятанный на время правки закреп).
    func open(_ shot: Shot, onPin pinOverride: ((Shot) -> Void)? = nil, onClosedWithoutExport: (() -> Void)? = nil,
              onClosed: (() -> Void)? = nil) {
        let model = EditorModel(image: shot.image, scale: shot.scale)
        let screen = shot.screen
        let v = screen.visibleFrame
        let chrome = CGSize(width: 40, height: 46 + 50 + 40)
        var size = CGSize(width: max(model.size.width + chrome.width, 720), height: model.size.height + chrome.height)
        size.width = min(size.width, v.width * 0.9)
        size.height = min(max(size.height, 420), v.height * 0.9)
        let w = NSWindow(contentRect: NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = String(localized: "Правка снимка")
        w.identifier = EditorWindows.id
        w.appearance = PanelStyle.appearance
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 640, height: 420)
        let finished = { () -> Shot? in
            model.finishEditing()
            guard let img = model.render() else {
                // Не молчим: иначе «Сохранить», «Копировать» и «Закрепить» просто ничего не делают.
                Toasts.shared.show(String(localized: "Снимок не получился"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
                return nil
            }
            var rect = shot.rect
            if let c = model.crop { rect = NSRect(x: rect.minX + c.minX, y: rect.maxY - c.maxY, width: c.width, height: c.height) }
            // Время снимка — исходное: имя файла по нему, а не по моменту правки.
            return Shot(image: img, rect: rect, screen: shot.screen, scale: shot.scale, date: shot.date)
        }
        let copy = { () -> Bool in
            guard let s = finished() else { return false }
            s.copy()
            model.markExported()
            Toasts.shared.show(String(localized: "Скопировано"))
            return true
        }
        let view = EditorView(model: model,
            onSave: { [weak self] in
                guard let s = finished() else { return }
                self?.onSave(s)
                model.markExported()
            },
            onCopy: { _ = copy() },
            onPin: { [weak self, weak w] in
                guard let s = finished() else { return }
                (pinOverride ?? self?.onPin)?(s)
                model.markExported()
                w?.close()
            })
        w.contentView = NSHostingView(rootView: view)
        let delegate = EditorWindowDelegate(model: model)
        delegate.copyImage = copy
        delegate.willClose = { [weak self] w in
            if !model.everExported { onClosedWithoutExport?() }
            onClosed?()
            self?.closed(w)
        }
        w.delegate = delegate
        if entries.isEmpty {
            if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current { previous = front }
            NSApp.setActivationPolicy(.regular)
        }
        entries.append(Entry(window: w, model: model, delegate: delegate))
        installKeys()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    private func closed(_ w: NSWindow) {
        guard let i = entries.firstIndex(where: { $0.window === w }) else { return }
        let entry = entries.remove(at: i)
        // Окно, модель и делегат отпускаем на следующем обороте: сейчас ещё идёт вызов делегата.
        DispatchQueue.main.async { withExtendedLifetime(entry) {} }
        guard entries.isEmpty else { return }
        removeKeys()
        // Значок в Dock убираем, только если других обычных окон приложения не осталось (окно «Приложения»).
        let others = NSApp.windows.contains {
            $0 !== w && $0.identifier != EditorWindows.id && ($0.isVisible || $0.isMiniaturized)
                && $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }
        if !others { NSApp.setActivationPolicy(.accessory) }
        // Закрываемое окно ещё на экране — смотрим, что под ним, на следующем обороте.
        DispatchQueue.main.async { [weak self] in self?.returnFocus() }
    }

    /// Последний редактор закрыт, а приложение впереди без окна — клавиши ушли бы в никуда.
    /// Фокус — приложению, чьё окно теперь сверху (наше окно, например настройки, — ему самому);
    /// не нашлось — тому, откуда пришли.
    private func returnFocus() {
        guard entries.isEmpty else { return }
        let back = previous
        previous = nil
        guard NSApp.isActive else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) > 40, (b["Height"] ?? 0) > 40 else { continue }
            if pid == me {
                let number = info[kCGWindowNumber as String] as? Int ?? 0
                guard let own = NSApp.window(withWindowNumber: number), own.isVisible,
                      own.styleMask.contains(.titled), own.canBecomeKey else { continue }
                own.makeKeyAndOrderFront(nil)
                return
            }
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { continue }
            app.activate()
            return
        }
        back?.activate()
    }

    /// Буквы — инструменты, Delete — удалить выбранное. Esc — по цепочке: закончить надпись → бросить черновик →
    /// снять выбор → закрыть окно (с вопросом, если правки никуда не ушли). Пока набирают текст — только Esc.
    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let w = NSApp.keyWindow, let model = self.entries.first(where: { $0.window === w })?.model else { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control])
            guard mods.isEmpty else { return e }
            if e.keyCode == 53 {
                if model.editing != nil {
                    model.finishEditing()
                } else if !model.cancelDraft() {
                    if model.selected != nil { model.selected = nil } else { w.performClose(nil) }
                }
                return nil
            }
            if model.editing != nil { return e }
            if e.keyCode == 51 || e.keyCode == 117 { model.deleteSelected(); return nil }
            // Сначала буква; не латинская (русская раскладка) — по коду клавиши.
            let c = e.charactersIgnoringModifiers?.lowercased().first
            let tool = if let c, c.isASCII { Tool.allCases.first { $0.key == c } } else { Tool.allCases.first { $0.keyCode == e.keyCode } }
            if let tool {
                model.tool = tool
                return nil
            }
            return e
        }
    }

    private func removeKeys() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    var debugWindowNumber: Int { entries.last?.window.windowNumber ?? 0 }
    var debugModel: EditorModel? { entries.last?.model }
}
