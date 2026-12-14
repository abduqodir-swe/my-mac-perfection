import AppKit
import Core
import SwiftUI
import os

/// «Док»: свой Dock вместо системного. Пока модуль работает, системный Dock спрятан;
/// выключение модуля, выход или падение приложения возвращают его как было.
public final class DockModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "dock", name: String(localized: "Док"),
        summary: String(localized: "Свой Dock со стеклом вместо системного"),
        symbol: "dock.rectangle", color: .dock, enabledByDefault: false)

    private var controller: DockController?
    private var log = Logger(subsystem: "dock", category: "dock")

    public init() {
        // Dock остался спрятан с прошлого раза (сбой, принудительный выход), а модуль выключен — вернуть.
        let on = UserDefaults.standard.object(forKey: "module.dock.enabled") as? Bool ?? false
        if SystemDock.hiddenByUs, !on { SystemDock.restore() }
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        let c = DockController()
        c.log = log
        controller = c
        SystemDock.hide()
        c.start()
        log.notice("dock: запущен, системный Dock спрятан")
        if !AXIsProcessTrusted() {
            return .limited(String(localized: "Без Универсального доступа на значках не будет счётчиков непрочитанного"))
        }
        return .running
    }

    public func deactivate() {
        controller?.stop()
        controller = nil
        SystemDock.restore()
        log.notice("dock: остановлен, системный Dock возвращён")
    }

    public func settingsView() -> AnyView { AnyView(DockSettings(controller: controller)) }

    // MARK: Самопроверка

    /// state | hover <x> | leave | show | hide | layout
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        guard let c = controller else { log.notice("dock: модуль не запущен"); return }
        let m = c.model
        switch p.first {
        case "hover":
            // hover <x> — указатель над полосой в точке x (от левого края полосы), без движения мыши
            if p.count > 1, let x = Double(p[1]) { m.shown = true; m.mouseX = x }
        case "leave": m.mouseX = nil
        case "show": m.shown = true
        case "hide": m.shown = false
        case "layout": c.layout()
        default:
            log.notice("dock: значков \(m.apps.count) закреплено \(m.pinned.count) запущено \(m.apps.filter(\.running).count) метки \(m.apps.compactMap { it in it.badge.map { "\(it.name)=\($0)" } }.joined(separator: ","), privacy: .public) показан=\(m.shown) автоскрытие=\(m.autohide) ширина=\(Int(m.baseWidth)) системный спрятан=\(SystemDock.hiddenByUs)")
            log.notice("dock: \(m.apps.map(\.name).joined(separator: " · "), privacy: .public)")
        }
    }
}

// MARK: Настройки

struct DockSettings: View {
    let controller: DockController?

    var body: some View {
        if let c = controller {
            DockSettingsContent(model: c.model, relayout: { c.layout() })
        } else {
            SettingsSection(footer: String(localized: "Пока модуль работает, системный Dock спрятан. Выключите модуль или закройте приложение — системный вернётся как был, даже после сбоя.")) {
                Row(String(localized: "Включите модуль, чтобы настроить Док")) { EmptyView() } trailing: { EmptyView() }
            }
        }
    }
}

private struct DockSettingsContent: View {
    @Bindable var model: DockModel
    let relayout: () -> Void
    @State private var confirmImport = false

    var body: some View {
        Group {
            SettingsSection(String(localized: "Размер")) {
                Row(String(localized: "Значки"), subtitle: "\(Int(model.tile)) pt") { EmptyView() } trailing: {
                    Slider(value: $model.tile, in: 32...96, step: 1).frame(width: 180)
                }
                Row(String(localized: "Увеличение под указателем")) { EmptyView() } trailing: {
                    Toggle("", isOn: $model.magnify).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                if model.magnify {
                    Row(String(localized: "Размер при увеличении"), subtitle: "\(Int(max(model.large, model.tile))) pt") { EmptyView() } trailing: {
                        Slider(value: $model.large, in: max(32, model.tile)...128, step: 1).frame(width: 180)
                    }
                }
            }
            SettingsSection(String(localized: "Поведение"),
                            footer: String(localized: "Пока модуль работает, системный Dock спрятан. Выключите модуль или закройте приложение — системный вернётся как был, даже после сбоя.")) {
                Row(String(localized: "Автоматически скрывать"),
                    subtitle: String(localized: "Появляется, когда указатель у нижнего края экрана")) { EmptyView() } trailing: {
                    Toggle("", isOn: $model.autohide).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                Row(String(localized: "Значки из системного Dock"),
                    subtitle: String(localized: "Заменить закреплённые значки набором системного Dock")) { EmptyView() } trailing: {
                    Button(String(localized: "Взять")) { confirmImport = true }
                        .buttonStyle(.secondary)
                        .confirmationDialog(String(localized: "Заменить закреплённые значки?"), isPresented: $confirmImport) {
                            Button(String(localized: "Заменить")) { model.pinned = DockModel.systemPinned() }
                        }
                }
            }
        }
        .onChange(of: model.tile) { _, _ in relayout() }
        .onChange(of: model.large) { _, _ in relayout() }
        .onChange(of: model.magnify) { _, _ in relayout() }
    }
}
