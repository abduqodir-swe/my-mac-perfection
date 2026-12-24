import Core
import SwiftUI

struct FaceSettings: View {
    let store: FaceStore
    var island: FaceIsland?
    /// Пароль записали заново.
    var onPassword: () -> Void = {}
    @State private var scan: FaceScan?
    @State private var askErase = false
    @State private var renaming: FaceLook?
    @State private var newName = ""
    @State private var askPassword = false

    /// Камера включается только у работающего модуля.
    private var on: Bool { ModuleRegistry.shared?.status(FaceUnlockModule.id) == .running }

    var body: some View {
        Group {
            SettingsSection {
                switch store.hasFace ? store.state : .empty {
                case .empty:
                    Row(String(localized: "Лицо")) { EmptyView() } trailing: {
                        Button("Записать") { enroll() }.buttonStyle(.primary).off(!on || store.asking)
                    }
                case .locked:
                    Row(String(localized: "Лицо записано")) { EmptyView() } trailing: {
                        Button("Показать") { Task { _ = await store.unlock(String(localized: "показать записанные лица")) } }
                            .buttonStyle(.secondary).off(!on || store.asking)
                    }
                case .open:
                    ForEach(store.looks) { look in row(look) }
                    Row(String(localized: "Другой облик")) { EmptyView() } trailing: {
                        Button("Добавить") { enroll() }.buttonStyle(.secondary).off(!on)
                    }
                }
                if let p = store.problem {
                    Row(p) { StatusDot(Palette.danger) }
                }
                if store.hasFace {
                    Row(String(localized: "Удалить данные лица")) { EmptyView() } trailing: {
                        Button("Удалить") { askErase = true }.buttonStyle(.danger)
                            .alert("Удалить данные лица?", isPresented: $askErase) {
                                Button("Удалить", role: .destructive) { store.eraseAll() }
                                Button("Отмена", role: .cancel) {}
                            }
                    }
                }
            }
            if store.hasFace {
                SettingsSection {
                    Row(String(localized: "Разблокировать Mac")) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { store.unlocks }, set: { $0 ? startUnlocking() : stopUnlocking() }))
                            .toggleStyle(TintedToggleStyle()).labelsHidden()
                            .accessibilityLabel(String(localized: "Разблокировать Mac"))
                            .off(!on || store.asking)
                    }
                    Row(String(localized: "Требовать внимание"),
                        info: String(localized: "Открывает, только если глаза открыты и ты смотришь на экран.\nБез этого Mac можно открыть твоим лицом, пока ты спишь.\nМоргнуть или повернуть голову нужно в любом случае.")) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { store.attention }, set: { on in Task { await store.setAttention(on) } }))
                            .toggleStyle(TintedToggleStyle()).labelsHidden()
                            .accessibilityLabel(String(localized: "Требовать внимание"))
                            .off(!on || store.asking)
                    }
                }
            }
            #if DEBUG
            SettingsSection("Dev") {
                Row("Проверить узнавание") { EmptyView() } trailing: {
                    Button { test() } label: { Text(verbatim: "Начать") }.buttonStyle(.secondary).off(!on || !store.hasFace || store.asking)
                }
                Row("Анимация") { EmptyView() } trailing: {
                    Button { island?.demo(true) } label: { Text(verbatim: "Узнал") }.buttonStyle(.secondary).off(!on)
                    Button { island?.demoBlink() } label: { Text(verbatim: "Ждёт") }.buttonStyle(.secondary).off(!on)
                    Button { island?.demo(false) } label: { Text(verbatim: "Не узнал") }.buttonStyle(.secondary).off(!on)
                }
            }
            #endif
        }
        .sheet(isPresented: $askPassword) {
            FacePasswordPanel { p in
                store.setPassword(p)
                onPassword()
            }
        }
        .sheet(item: $scan) { s in FacePanel(scan: s) { scan = nil } }
        .alert("Название облика", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Название", text: $newName)
            Button("Готово") { if let r = renaming { store.rename(r.id, newName) } }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func row(_ look: FaceLook) -> some View {
        Row(look.name, subtitle: look.created.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: AppLocale.current))) {
            EmptyView()
        } trailing: {
            Menu {
                Button("Записать заново") { enroll(look.id) }.disabled(!on)
                Button("Переименовать…") { newName = look.name; renaming = look }
                Button("Удалить", role: .destructive) { store.remove(look.id) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(String(localized: "Действия"))
            Toggle("", isOn: Binding(get: { look.enabled }, set: { on in Task { await store.setEnabled(look.id, on) } }))
                .toggleStyle(TintedToggleStyle()).labelsHidden()
                .accessibilityLabel(look.name)
        }
    }

    private func startUnlocking() {
        // Пароль вводится событиями клавиатуры, а их macOS разрешает только с «Универсальным доступом».
        guard PermissionCenter.shared.isGranted(.accessibility) else {
            PermissionCenter.shared.request(.accessibility)
            return
        }
        Task { if await store.confirm(String(localized: "включить разблокировку лицом")) { askPassword = true } }
    }

    private func stopUnlocking() { Task { await store.forgetPassword() } }

    /// Новый облик или, если указан `id`, прежний заново. Touch ID — каждый раз.
    private func enroll(_ id: UUID? = nil) {
        Task {
            guard await store.confirm(String(localized: "записать лицо")) else { return }
            scan = FaceScan(mode: .enroll, looks: []) { prints, eyes, camera in
                if let id { store.replace(id, prints, eyes: eyes, camera: camera) } else { store.add(prints, eyes: eyes, camera: camera) }
            }
        }
    }

    #if DEBUG
    private func test() {
        Task {
            guard await store.unlock("проверить узнавание") else { return }
            scan = FaceScan(mode: .test, looks: store.looks, attention: store.attention)
        }
    }
    #endif
}

/// Недоступная кнопка: в своих темах сама не бледнеет, в системных бледнеет.
private struct Off: ViewModifier {
    let off: Bool
    @Environment(\.themeStyle) private var style
    func body(content: Content) -> some View { content.disabled(off).opacity(off && !style.systemControls ? 0.45 : 1) }
}

extension View {
    fileprivate func off(_ off: Bool) -> some View { modifier(Off(off: off)) }
}
