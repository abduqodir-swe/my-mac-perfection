import AppKit
import Core
import SwiftUI

/// Состояние окна у выреза.
@Observable final class FaceIslandModel {
    nonisolated deinit {}
    var open = false
    var began = Date()
    /// Когда и какой пришёл ответ; nil — ещё ищет.
    var answer: (at: Date, ok: Bool)?
    /// Ждём моргания: с какого и по какое время; nil — не ждали.
    var hint: (from: Date, to: Date?)?
    var notch = CGSize(width: 185, height: 32)
    /// Вырез настоящий: в покое окно прячется за ним. Нарисованный — вырастает из края экрана.
    var real = true
}

/// Окно Face Unlock: растёт из выреза, показывает поиск и ответ, уходит обратно. Своё, а не «Острова»:
/// тот может быть выключен, и на экране блокировки его нет.
final class FaceIsland {
    nonisolated deinit {}
    private let model = FaceIslandModel()
    private var panel: NSPanel?
    private var generation = 0
    private var raised = false
    private static let size = NSSize(width: 420, height: 240)
    /// Сколько ответ виден после того, как сложился.
    private static let hold = 0.55

    /// Начать поиск. `overLock` — показать поверх экрана блокировки.
    func scan(overLock: Bool = false) {
        generation += 1
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let n = screen.islandNotch
        model.notch = n.rect.size
        model.real = n.real
        model.answer = nil
        model.hint = nil
        model.began = Date()
        let p = panel ?? makePanel()
        panel = p
        p.setFrame(NSRect(x: (n.rect.midX - Self.size.width / 2).rounded(), y: screen.frame.maxY - Self.size.height,
                          width: Self.size.width, height: Self.size.height), display: true)
        p.orderFrontRegardless()
        if overLock, !raised { FaceLockSpace.shared?.raise(p); raised = true }
        // Сначала окно в размер выреза, со следующего прохода — растёт.
        DispatchQueue.main.async { [self] in withAnimation(Springs.island) { model.open = true } }
    }

    /// Показать или убрать подсказку «моргни».
    func waitForBlink(_ on: Bool) {
        if on, model.hint == nil || model.hint?.to != nil { model.hint = (Date(), nil) }
        if !on, model.hint != nil, model.hint?.to == nil { model.hint?.to = Date() }
    }

    /// Ответ; потом окно само уходит в вырез.
    func finish(_ ok: Bool, then: @escaping () -> Void = {}) {
        guard panel?.isVisible == true, model.answer == nil else { return }
        model.answer = (Date(), ok)
        after(FaceDots.answer + Self.hold) { self.hide(then) }
    }

    func hide(_ then: @escaping () -> Void = {}) {
        generation += 1
        withAnimation(.easeInOut(duration: 0.28)) { model.open = false }
        after(0.34) {
            self.lower()
            self.panel?.orderOut(nil)
            then()
        }
    }

    /// Окно закрыть и отпустить: модуль выключают.
    func close() {
        generation += 1
        model.open = false
        lower()
        panel?.close()
        panel = nil
    }

    private func lower() {
        if raised, let panel { FaceLockSpace.shared?.lower(panel) }
        raised = false
    }

    #if DEBUG
    /// Показ без камеры: поиск, потом заданный ответ.
    func demo(_ ok: Bool) {
        scan()
        after(2.2) { self.finish(ok) }
    }

    /// То же, но с подсказкой «моргни» посередине.
    func demoBlink() {
        scan()
        after(1.2) { self.waitForBlink(true) }
        after(5) { self.waitForBlink(false); self.finish(true) }
    }
    #endif

    private func after(_ s: Double, _ f: @escaping () -> Void) {
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if self?.generation == g { f() } }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        // На шаг выше «Острова»: пока идёт поиск, закрывает его собой.
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: FaceIslandView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}

struct FaceIslandView: View {
    let model: FaceIslandModel
    @Environment(\.accessibilityReduceMotion) private var still

    static let art: CGFloat = 112

    var body: some View {
        let ear: CGFloat = model.open ? 10 : 6
        let width = model.open ? max(model.notch.width + 20, Self.art + 60) : model.notch.width
        let height = model.open ? model.notch.height + Self.art + 18 : (model.real ? model.notch.height : 0)
        ZStack(alignment: .top) {
            IslandShape(ear: ear, bottom: model.open ? Radius.islandExpanded : 10)
                .fill(.black)
                .shadow(color: .black.opacity(model.open ? 0.5 : 0), radius: 22, y: 10)
            TimelineView(.animation(paused: !model.open)) { line in
                let r = model.answer.map { max(line.date.timeIntervalSince($0.at), 0) / FaceDots.answer }
                let hint = model.hint.map { h in
                    FaceDots.Hint.at(line.date.timeIntervalSince(h.from), ended: h.to.map { line.date.timeIntervalSince($0) })
                }
                FaceDotsFrame(time: line.date.timeIntervalSince(model.began), answer: r, ok: model.answer?.ok ?? true, still: still, hint: hint ?? .none)
            }
            .frame(width: Self.art, height: Self.art)
            .padding(.top, model.notch.height + 4)
            .scaleEffect(model.open ? 1 : 0.5, anchor: .top)
            .opacity(model.open ? 1 : 0)
        }
        .frame(width: width + ear * 2, height: height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "Face Unlock"))
    }
}
