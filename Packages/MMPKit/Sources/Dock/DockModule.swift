import AppKit
import Core
import SwiftUI
import os

/// «Док»: свой Dock вместо системного. Пока модуль работает, системный Dock спрятан;
/// выключение модуля, выход или падение приложения возвращают его как было.
public final class DockModule: Module {
    nonisolated deinit {}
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
        DockBuiltins.register()
        ToolWidgets.register()
        DevWidgets.register()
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
        DockBuiltins.unregister()
        ToolWidgets.unregister()
        DevWidgets.unregister()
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
        case "card":
            // card <id> — открыть карточку виджета (как долгое нажатие); card off — закрыть
            if p.count > 1, p[1] == "off" { DockExtras.shared.closeCard() } else if p.count > 1 { m.shown = true; c.widgetHold(p[1]) }
        case "tap": if p.count > 1 { c.widgetTap(p[1]) }
        case "explorer":
            // explorer — карточка проводника; explorer go <путь> | enter <имя> | back | up | add|remove <путь>
            let rest = p.dropFirst(2).joined(separator: " ")
            let move = Animation.spring(duration: 0.3, bounce: 0)
            switch p.count > 1 ? p[1] : "" {
            case "add": m.addPlace(URL(fileURLWithPath: rest))
            case "remove": m.removePlace(rest)
            case "go": m.shown = true; c.openExplorer(at: URL(fileURLWithPath: rest, isDirectory: true))
            case "enter":
                if let f = c.browser?.current.files.first(where: { $0.isFolder && $0.name == rest }) { withAnimation(move) { c.browser?.go(to: f.url) } }
            case "back": withAnimation(move) { c.browser?.back() }
            case "up": withAnimation(move) { c.browser?.up() }
            default: m.shown = true; c.explorerTap()
            }
            log.notice("dock: проводник \(m.explorer) мест \(m.places.count) шагов \(c.browser?.steps.count ?? 0) глубина пути \(c.browser?.trail.count ?? 0) объектов \(c.browser?.current.files.count ?? 0) состояние \(String(describing: c.browser?.current.status), privacy: .public)")
        case "inline":
            // inline <id> <n> — виджет среди значков перед n-й видимой записью; inline <id> off — вернуть
            guard p.count > 2 else { return }
            if p[2] == "off" { m.returnWidgetToGroup(p[1]) } else if let n = Int(p[2]) {
                let v = m.pinnedVisible
                m.placeWidgetInline(p[1], before: n < v.count ? v[n] : nil)
            }
            log.notice("dock: среди значков \(m.inlineEntries.joined(separator: ","), privacy: .public)")
        case "overflow": if p.count > 1, let o = DockModel.Overflow(rawValue: p[1]) { m.overflow = o }
        case "position":
            // position bottom|left|right
            if p.count > 1, let o = DockModel.Position(rawValue: p[1]) { m.position = o; c.layout() }
        case "minis": log.notice("dock: свёрнуто \(m.minimized.count): \(m.minimized.map { "\(($0.appPath as NSString).lastPathComponent)" }.joined(separator: ", "), privacy: .public)")
        case "next": c.controlTap()
        case "widgets":
            // widgets a,b,c — набор виджетов; widgets — список доступных
            if p.count > 1 { m.widgetIDs = p[1].split(separator: ",").map(String.init) }
            log.notice("dock: виджеты \(m.widgetIDs.joined(separator: ","), privacy: .public) показаны \(m.shownWidgets.joined(separator: ","), privacy: .public) не влезли \(m.overflowWidgets.joined(separator: ","), privacy: .public) доступны \(DockCatalog.all.map(\.id).joined(separator: ","), privacy: .public)")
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
                Row(String(localized: "Значки"), subtitle: model.tile < model.baseTile
                        ? String(localized: "\(Int(model.baseTile)) pt, сейчас \(Int(model.tile)) — иначе не помещаются")
                        : "\(Int(model.baseTile)) pt") { EmptyView() } trailing: {
                    Slider(value: $model.baseTile, in: 32...96, step: 1).frame(width: 180)
                }
                Row(String(localized: "Увеличение под указателем")) { EmptyView() } trailing: {
                    Toggle("", isOn: $model.magnify).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                if model.magnify {
                    Row(String(localized: "Размер при увеличении"), subtitle: "\(Int(max(model.large, model.tile))) pt") { EmptyView() } trailing: {
                        Slider(value: $model.large, in: max(32, model.baseTile)...128, step: 1).frame(width: 180)
                    }
                }
            }
            DockExplorerSection(model: model)
            DockWidgetsSection(model: model)
            SettingsSection(String(localized: "Поведение"),
                            footer: String(localized: "Пока модуль работает, системный Dock спрятан. Выключите модуль или закройте приложение — системный вернётся как был, даже после сбоя.")) {
                Row(String(localized: "Положение на экране")) { EmptyView() } trailing: {
                    Picker("", selection: $model.position) {
                        Text(String(localized: "Снизу")).tag(DockModel.Position.bottom)
                        Text(String(localized: "Слева")).tag(DockModel.Position.left)
                        Text(String(localized: "Справа")).tag(DockModel.Position.right)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if NSScreen.screens.count > 1 || model.screenMode == .follow {
                    Row(String(localized: "Экран"),
                        subtitle: model.screenMode == .follow ? String(localized: "Задержите указатель у края другого экрана — Док переедет туда") : nil) { EmptyView() } trailing: {
                        Picker("", selection: $model.screenMode) {
                            Text(String(localized: "Главный")).tag(DockModel.ScreenMode.main)
                            Text(String(localized: "Где указатель")).tag(DockModel.ScreenMode.follow)
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                    }
                }
                Row(String(localized: "Свёрнутые окна у корзины"),
                    subtitle: String(localized: "Щелчок по окну разворачивает его")) { EmptyView() } trailing: {
                    Toggle("", isOn: $model.showMinimized).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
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
        .onChange(of: model.baseTile) { _, _ in relayout() }
        .onChange(of: model.large) { _, _ in relayout() }
        .onChange(of: model.magnify) { _, _ in relayout() }
        .onChange(of: model.position) { _, _ in relayout() }
        .onChange(of: model.screenMode) { _, _ in relayout() }
    }
}

/// Проводник: один значок у корзины и места — быстрые переходы в его карточке.
private struct DockExplorerSection: View {
    @Bindable var model: DockModel

    var body: some View {
        SettingsSection(String(localized: "Проводник"),
                        footer: String(localized: "Один значок у корзины ходит по любым папкам: внутрь, назад и вверх по пути. Места — быстрые переходы в его карточке; папку можно и перетащить на Док из Finder.")) {
            Row(String(localized: "Проводник в Доке")) { EmptyView() } trailing: {
                Toggle("", isOn: $model.explorer.animation(Springs.control)).toggleStyle(TintedToggleStyle()).labelsHidden()
                    .accessibilityLabel(String(localized: "Проводник в Доке"))
            }
            if model.explorer {
                Row(String(localized: "Открывать")) { EmptyView() } trailing: {
                    Picker("", selection: $model.explorerStart) {
                        Text("Где остановился").tag("")
                        Divider()
                        ForEach(model.places, id: \.self) { Text(DockModel.displayName(URL(fileURLWithPath: $0))).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                ForEach(model.places, id: \.self) { path in
                    Row(DockModel.displayName(URL(fileURLWithPath: path)), subtitle: (path as NSString).abbreviatingWithTildeInPath) {
                        Image(nsImage: model.folderIcon(path)).resizable().interpolation(.high).frame(width: 26, height: 26)
                    } trailing: {
                        Button(String(localized: "Убрать")) { withAnimation(Springs.control) { model.removePlace(path) } }.buttonStyle(.secondary)
                    }
                }
                Row(String(localized: "Другая папка")) { EmptyView() } trailing: {
                    Button(String(localized: "Добавить место…")) { model.choosePlaces() }.buttonStyle(.secondary)
                }
            }
        }
    }
}

/// Выбор виджетов: по разделам, порядок — порядок включения.
private struct DockWidgetsSection: View {
    @Bindable var model: DockModel

    var body: some View {
        let all = DockCatalog.all
        let footer = String(localized: "Щелчок по виджету — быстрое действие, нажать и подержать — карточка. Виджеты встают в порядке включения, переставить можно перетаскиванием прямо в Доке.")
        SettingsSection(String(localized: "Виджеты"), footer: footer) {
            Row(String(localized: "Что не поместилось"),
                subtitle: model.overflow == .pages ? String(localized: "По несколько, кнопка в конце ряда листает дальше")
                                                   : String(localized: "В стопке над Доком; перетащите виджет, чтобы поменять местами")) { EmptyView() } trailing: {
                Picker("", selection: $model.overflow) {
                    Text(String(localized: "Страницами")).tag(DockModel.Overflow.pages)
                    Text(String(localized: "В стопке")).tag(DockModel.Overflow.stack)
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
            ForEach(DockExtras.Group.allCases, id: \.self) { g in
                let list = all.filter { $0.group == g }
                if !list.isEmpty {
                    Text(g.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.top, 6)
                    ForEach(list) { w in
                        let n = model.widgetIDs.firstIndex(of: w.id)
                        Row(w.title, subtitle: n.map { String(localized: "\($0 + 1)-й") }) {
                            IconTile(w.symbol, color: w.tint, size: 26)
                        } trailing: {
                            Toggle("", isOn: Binding(get: { n != nil }, set: { _ in model.toggleWidget(w.id) }))
                                .toggleStyle(TintedToggleStyle()).labelsHidden()
                        }
                    }
                }
            }
        }
    }
}
