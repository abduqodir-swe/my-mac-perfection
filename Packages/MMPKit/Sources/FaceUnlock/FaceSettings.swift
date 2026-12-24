import Core
import SwiftUI

struct FaceSettings: View {
    let store: FaceStore
    @State private var scan: FaceScan?
    @State private var askErase = false
    @State private var renaming: FaceLook?
    @State private var newName = ""

    /// Камера включается только у работающего модуля.
    private var on: Bool { ModuleRegistry.shared?.status(FaceUnlockModule.id) == .running }

    var body: some View {
        Group {
            SettingsSection(String(localized: "Лицо"), footer: String(localized: "Фото не сохраняются: остаётся только зашифрованный числовой отпечаток, и открывается он по Touch ID на этом Mac.")) {
                switch store.state {
                case .empty:
                    Row(String(localized: "Лицо не записано"), subtitle: String(localized: "Посмотри в камеру и немного поверни голову")) {
                        EmptyView()
                    } trailing: {
                        Button("Записать лицо") { enroll() }.buttonStyle(.primary).off(!on || store.asking)
                    }
                case .locked(let n):
                    Row(String(localized: "Лицо записано"), subtitle: String(localized: "\(n) обликов", comment: "plural")) {
                        EmptyView()
                    } trailing: {
                        Button("Показать") { Task { _ = await store.unlock(String(localized: "показать записанные лица")) } }
                            .buttonStyle(.secondary).off(!on || store.asking)
                    }
                case .open:
                    ForEach(store.looks) { look in row(look) }
                    Row(String(localized: "Другой облик"), subtitle: String(localized: "Если в очках или с бородой узнаёт хуже")) {
                        EmptyView()
                    } trailing: {
                        Button("Добавить") { enroll() }.buttonStyle(.secondary).off(!on)
                    }
                }
                if let p = store.problem {
                    Row(p) { StatusDot(Palette.danger) }
                }
            }
            SettingsSection(String(localized: "Проверка"), footer: String(localized: "Mac лицом пока не открывается: сначала проверяем, что приложение не путает людей.")) {
                Row(String(localized: "Проверить узнавание"), subtitle: String(localized: "Попробуй при разном свете и попроси посмотреть кого-нибудь ещё")) {
                    EmptyView()
                } trailing: {
                    Button("Начать") { test() }.buttonStyle(.secondary).off(!on || !store.canTest || store.asking)
                }
            }
            if store.state != .empty {
                SettingsSection {
                    Row(String(localized: "Удалить данные лица"), subtitle: String(localized: "Сразу и насовсем")) {
                        EmptyView()
                    } trailing: {
                        Button("Удалить") { askErase = true }.buttonStyle(.danger)
                            .alert("Удалить данные лица?", isPresented: $askErase) {
                                Button("Удалить", role: .destructive) { store.eraseAll() }
                                Button("Отмена", role: .cancel) {}
                            } message: {
                                Text("Сотрутся все облики. Вернуть их нельзя, только записать заново.")
                            }
                    }
                }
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
                Button("Переименовать…") { newName = look.name; renaming = look }
                Button("Удалить", role: .destructive) { store.remove(look.id) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(String(localized: "Действия"))
            Toggle("", isOn: Binding(get: { look.enabled }, set: { store.setEnabled(look.id, $0) }))
                .toggleStyle(TintedToggleStyle()).labelsHidden()
                .accessibilityLabel(look.name)
        }
    }

    private func enroll() {
        Task {
            guard await store.unlock(String(localized: "записать лицо")) else { return }
            // Второй облик обязан быть похож на человека, а не на первый облик: сравнение здесь не нужно.
            scan = FaceScan(mode: .enroll, looks: []) { store.add($0) }
        }
    }

    private func test() {
        Task {
            guard await store.unlock(String(localized: "проверить узнавание")) else { return }
            scan = FaceScan(mode: .test, looks: store.looks)
        }
    }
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
