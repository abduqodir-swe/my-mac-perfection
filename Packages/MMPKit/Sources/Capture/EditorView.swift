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
            let f = a.weight.font
            let size = TextPlaque.size(t, font: f)
            ctx.fill(Path(roundedRect: CGRect(origin: p, size: size), cornerRadius: f * 0.32), with: .color(a.ink.plaque))
            if !skipText {
                ctx.draw(Text(t).font(.system(size: f, weight: .semibold)).foregroundColor(.white),
                         at: CGPoint(x: p.x + f * 0.45, y: p.y + f * 0.25), anchor: .topLeading)
            }
        case let .blur(r):
            if let px = model.pixelated(r) {
                ctx.draw(Image(decorative: px, scale: model.scale), in: r.integral)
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
                let avail = CGSize(width: g.size.width - 40, height: g.size.height - 40)
                let z = min(1, min(avail.width / model.size.width, avail.height / model.size.height))
                EditorCanvas(model: model, zoom: z)
                    .frame(width: model.size.width * z, height: model.size.height * z)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { model.zoom = z }
                    .onChange(of: z) { _, nz in model.zoom = nz }
            }
            .background(Color(white: 0.09))
            EditorBottomBar(model: model, onSave: onSave, onCopy: onCopy, onPin: onPin)
        }
        .environment(\.colorScheme, .dark)
    }
}

struct EditorToolbar: View {
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: 2) {
                ForEach(Tool.allCases) { t in
                    Button { model.tool = t; model.editing = nil } label: {
                        Image(systemName: t.symbol).font(.system(size: 14, weight: .medium))
                            .frame(width: 32, height: 28)
                            .foregroundStyle(model.tool == t ? Palette.selectionText : Palette.textPrimary)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.tool == t ? Palette.selection : .clear))
                    }
                    .buttonStyle(.plain)
                    .help("\(t.title) — \(String(t.key).uppercased())")
                    .accessibilityLabel(t.title)
                }
            }
            Divider().frame(height: 22)
            HStack(spacing: 6) {
                ForEach(Ink.allCases) { ink in
                    Button { model.ink = ink } label: {
                        Circle().fill(ink.line)
                            .overlay(Circle().strokeBorder(Color.white.opacity(ink == .black ? 0.4 : 0), lineWidth: 1))
                            .frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(model.ink == ink ? Color.white : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .help(ink.title)
                    .accessibilityLabel(ink.title)
                }
            }
            Picker("", selection: $model.weight) {
                ForEach(Weight.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            .help("Толщина")
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 28, height: 28) }
                .buttonStyle(.plain).disabled(!model.canUndo).keyboardShortcut("z", modifiers: .command)
                .help("Отменить").accessibilityLabel("Отменить")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 28, height: 28) }
                .buttonStyle(.plain).disabled(!model.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
                .help("Вернуть").accessibilityLabel("Вернуть")
        }
        .padding(.leading, 78)
        .padding(.trailing, Spacing.m)
        .frame(height: 46)
        .background(Palette.panelSolid)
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
            Text("\(Int(r.width * model.scale)) × \(Int(r.height * model.scale)) пикс · \(Int((model.zoom * 100).rounded())) %")
                .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            if model.crop != nil {
                Button("Сбросить обрезку") { model.checkpoint(); model.crop = nil }
                    .buttonStyle(.secondary)
            }
            Spacer()
            Button("Закрепить", action: onPin).buttonStyle(.secondary)
            Button("Сохранить", action: onSave).buttonStyle(.secondary).keyboardShortcut("s", modifiers: .command)
            Button("Копировать", action: onCopy).buttonStyle(.primary).keyboardShortcut("c", modifiers: .command)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: 50)
        .background(Palette.panelSolid)
    }
}

/// Холст: снимок с пометками и жесты инструментов. Координаты жестов делятся на масштаб — пометки живут в точках снимка.
struct EditorCanvas: View {
    @Bindable var model: EditorModel
    let zoom: CGFloat
    @State private var moving: (original: Annotation, checkpointed: Bool)?
    @State private var started = false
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
        .onHover { inside in
            if inside { (model.tool == .text ? NSCursor.iBeam : (model.tool == .select ? NSCursor.arrow : NSCursor.crosshair)).push() } else { NSCursor.pop() }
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
            TextField("", text: Binding(get: { t }, set: { new in
                var b = a
                b.kind = .text(p, new)
                model.replace(b)
            }))
            .textFieldStyle(.plain)
            .font(.system(size: f * zoom, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: max(TextPlaque.size(t + "  ", font: f).width * zoom, 60))
            .offset(x: (p.x + f * 0.45) * zoom, y: (p.y + f * 0.22) * zoom)
            .focused($textFocus)
            .onAppear { textFocus = true }
            .onSubmit { finishText() }
        }
    }

    private func finishText() {
        guard let id = model.editing else { return }
        if let a = model.annotations.first(where: { $0.id == id }), case let .text(_, t) = a.kind,
           t.trimmingCharacters(in: .whitespaces).isEmpty {
            model.annotations.removeAll { $0.id == id }
        }
        model.editing = nil
    }

    private func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / zoom, y: p.y / zoom) }

    private func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func changed(_ v: DragGesture.Value) {
        let s = pt(v.startLocation), p = pt(v.location)
        if !started {
            started = true
            if model.editing != nil { finishText() }
            switch model.tool {
            case .select:
                if let a = model.hitTest(s) { model.selected = a.id; moving = (a, false) } else { model.selected = nil }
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
            let full = CGRect(origin: .zero, size: model.size)
            model.cropDraft = rect(s, p).intersection(full)
        case .text, .step: break
        }
    }

    private func ended(_ v: DragGesture.Value) {
        defer { started = false; moving = nil }
        let p = pt(v.location)
        switch model.tool {
        case .text:
            if let a = model.hitTest(p), case .text = a.kind {
                model.selected = a.id
                model.editing = a.id
            } else {
                let a = Annotation(kind: .text(CGPoint(x: p.x, y: p.y - model.weight.font * 0.7), ""), ink: model.ink, weight: model.weight)
                model.add(a)
                model.selected = a.id
                model.editing = a.id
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

/// Окна редактора. Каждое живёт, пока открыто.
final class EditorCenter {
    private var windows: [NSWindow] = []
    private var monitor: Any?
    var onSave: (Shot) -> Void = { _ in }
    var onPin: (Shot) -> Void = { _ in }

    func open(_ shot: Shot) {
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
        w.title = "Правка снимка"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 640, height: 420)
        let finished = { (model: EditorModel) -> Shot? in
            guard let img = model.render() else { return nil }
            var rect = shot.rect
            if let c = model.crop { rect = NSRect(x: rect.minX + c.minX, y: rect.maxY - c.maxY, width: c.width, height: c.height) }
            return Shot(image: img, rect: rect, screen: shot.screen, scale: shot.scale)
        }
        let view = EditorView(model: model,
            onSave: { [weak self] in if let s = finished(model) { self?.onSave(s) } },
            onCopy: { if let s = finished(model) { s.copy(); Toasts.shared.show("Скопировано") } },
            onPin: { [weak self, weak w] in
                if let s = finished(model) { self?.onPin(s) }
                w?.close()
            })
        w.contentView = NSHostingView(rootView: view)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self, weak w] _ in
            MainActor.assumeIsolated { self?.windows.removeAll { $0 === w } }
        }
        windows.append(w)
        installKeys()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        keyModels[ObjectIdentifier(w)] = model
    }

    private var keyModels: [ObjectIdentifier: EditorModel] = [:]

    /// Буквы — инструменты, Delete — удалить выбранное, Esc — снять выбор. Только когда не набирают текст.
    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let w = NSApp.keyWindow, let model = self.keyModels[ObjectIdentifier(w)], self.windows.contains(where: { $0 === w }) else { return e }
            if model.editing != nil { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control])
            guard mods.isEmpty else { return e }
            if e.keyCode == 51 || e.keyCode == 117 { model.deleteSelected(); return nil }
            if e.keyCode == 53 { if model.selected != nil { model.selected = nil } else { w.close() }; return nil }
            if let c = e.charactersIgnoringModifiers?.lowercased().first, let t = Tool.allCases.first(where: { $0.key == c }) {
                model.tool = t
                return nil
            }
            return e
        }
    }

    var debugWindowNumber: Int { windows.last?.windowNumber ?? 0 }
    var debugModel: EditorModel? { windows.last.flatMap { keyModels[ObjectIdentifier($0)] } }
}
