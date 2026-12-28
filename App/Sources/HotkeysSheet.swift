import AppKit
import Core
import KeyboardShortcuts
import SwiftUI

/// Шпаргалка по активным хоткеям: показывает только те сочетания, которые реально работают прямо сейчас
/// (приложение + включённые модули). Закрывается по Esc или клику мимо.
final class HotkeysSheetController {
    nonisolated deinit {}
    static let shared = HotkeysSheetController()

    private var panel: FloatingPanelController?

    func toggle(registry: ModuleRegistry) {
        if let panel, panel.isVisible {
            panel.close()
            return
        }
        let ctrl = FloatingPanelController(themed: true) {
            HotkeysSheetView(registry: registry) { [weak self] in self?.panel?.close() }
        }
        panel = ctrl
        let screen = NSScreen.underMouse ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        ctrl.show(at: NSPoint(x: vf.midX, y: vf.midY), anchor: .center)
    }
}

private struct HotkeyGroup: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let items: [(title: String, keys: String)]
}

private struct HotkeysSheetView: View {
    let registry: ModuleRegistry
    let close: () -> Void

    private var groups: [HotkeyGroup] {
        var out: [HotkeyGroup] = []
        let appItems = Hotkeys.app.compactMap { h -> (String, String)? in
            guard let s = KeyboardShortcuts.getShortcut(for: h.name) else { return nil }
            return (h.title, s.description)
        }
        if !appItems.isEmpty {
            out.append(HotkeyGroup(id: "app", title: String(localized: "Приложение"),
                                   symbol: "command", color: Palette.accent, items: appItems))
        }
        for m in registry.modules where !m.descriptor.id.hasPrefix("test.") && registry.isEnabled(m.descriptor.id) {
            let items = m.hotkeys.compactMap { h -> (String, String)? in
                guard let s = KeyboardShortcuts.getShortcut(for: h.name) else { return nil }
                return (h.title, s.description)
            }
            guard !items.isEmpty else { continue }
            let d = m.descriptor
            out.append(HotkeyGroup(id: d.id, title: d.name, symbol: d.symbol, color: d.color.color, items: items))
        }
        return out
    }

    var body: some View {
        let list = groups
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack {
                Text("Активные хоткеи").font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button {
                    close()
                    SettingsWindowController.shared.show(.hotkeys)
                } label: {
                    Text("Настроить…").font(Typo.caption).foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
            }
            if list.isEmpty {
                Text("У включённых модулей пока не назначено ни одного сочетания.")
                    .font(Typo.body).foregroundStyle(Palette.textSecondary)
                    .padding(.vertical, Spacing.l)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Spacing.m, alignment: .top),
                                        GridItem(.flexible(), spacing: Spacing.m, alignment: .top)],
                              spacing: Spacing.m) {
                        ForEach(list) { g in groupCard(g) }
                    }
                }
                .frame(maxHeight: 420)
            }
            HStack(spacing: Spacing.s) {
                Text("Отключить все перехваты").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                KeyHint(InputHub.panicTitle)
                Spacer()
                Text("Esc — закрыть").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(Spacing.l)
        .frame(width: 600)
    }

    private func groupCard(_ g: HotkeyGroup) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                IconTile(g.symbol, color: g.color, size: 22)
                Text(g.title).font(Typo.body.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            }
            VStack(spacing: 6) {
                ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: Spacing.s) {
                        Text(item.title).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        Spacer(minLength: 4)
                        KeyHint(item.keys)
                    }
                }
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}
