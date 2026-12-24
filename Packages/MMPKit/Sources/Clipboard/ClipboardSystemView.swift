import AppKit
import Core
import SwiftUI

/// Системный вид панели буфера — как меню macOS: строки в одну линию, серые сочетания справа, выделение
/// акцентом системы, внизу действия. Клавиши и модель те же, что у вида «Остров» (`ClipboardPanelView`).
struct ClipboardSystemView: View {
    let model: ClipPanelModel
    let searchFocused: FocusState<Bool>.Binding
    let choose: (ClipItem, ClipPanelModel.Action) -> Void
    let pin: (ClipItem) -> Void
    let delete: (ClipItem) -> Void
    let clear: (ClipPanelModel.ClearScope) -> Void
    let openSettings: () -> Void
    /// Курсор на строке действий: выделение в списке тогда не рисуем, чтобы не горело два пункта.
    @State private var action: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .bottom) {
                list
                if let item = model.preview {
                    PreviewCard(item: item, store: model.store).transition(.opacity)
                }
                if let scope = model.confirmClear { confirm(scope) }
            }
            .animation(.easeOut(duration: 0.12), value: model.preview?.id)
            separator
            VStack(spacing: 0) {
                actionRow("clear", String(localized: "Очистить историю…"), keys: "⌥⌘", key: "⌫") { model.confirmClear = .unpinned }
                actionRow("settings", String(localized: "Настройки…"), keys: "⌘", key: ",", run: openSettings)
            }
            .padding(.horizontal, 5)
            .padding(.bottom, 5)
        }
        .onChange(of: model.selection) { _, _ in action = nil }
        .onChange(of: model.opened) { _, _ in action = nil }
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            Text("Буфер").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary).fixedSize()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("Поиск в истории", text: Bindable(model).query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused(searchFocused)
                if ClipPrefs.paused {
                    Image(systemName: "pause.circle.fill").foregroundStyle(Palette.warning).help("Пауза записи")
                        .accessibilityLabel("Пауза записи")
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.leading, 15)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var separator: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
            .padding(.horizontal, 15).padding(.vertical, 5)
    }

    private var list: some View {
        let results = model.results
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if results.isEmpty {
                        Text(model.query.isEmpty ? String(localized: "История пуста") : String(localized: "Ничего не найдено"))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 120)
                    }
                    let rest = results.filter { $0.item.pin == nil }.map(\.item.id)
                    ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                        if i > 0, (results[i - 1].item.pin == nil) != (r.item.pin == nil) { separator.padding(.horizontal, -5) }
                        let number = rest.firstIndex(of: r.item.id).map { $0 + 1 }
                        row(r, number: number, selected: i == model.selection && action == nil)
                            .id(r.id)
                            .onTapGesture {
                                model.selection = i
                                choose(r.item, model.action(for: NSEvent.modifierFlags.intersection([.option, .shift])))
                            }
                            .onHover { if $0 { model.selection = i; action = nil } }
                            .contextMenu { ClipMenu(item: r.item, choose: choose, pin: pin, delete: delete) }
                    }
                }
                .padding(.horizontal, 5)
            }
            .onChange(of: model.selection) { _, s in
                if results.indices.contains(s) { proxy.scrollTo(results[s].id) }
            }
        }
    }

    private func row(_ r: ClipSearch.Result, number: Int?, selected: Bool) -> some View {
        let item = r.item
        // Значки выключены — только то, что без картинки не понять.
        let thumb = ClipPrefs.showAppIcons || item.kind == .image || item.kind == .color
        return MenuRow(selected: selected) {
            if thumb { ClipThumb(item: item, store: model.store, size: 16) }
            Text(title(r)).lineLimit(1)
        } trailing: {
            if let pin = item.pin {
                shortcut("⌘", pin.uppercased(), selected: selected)
            } else if let number, number <= 9 {
                shortcut("⌘", "\(number)", selected: selected)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Одна строка с жирными совпадениями поиска (цветом не выделяем — в меню macOS так не делают).
    private func title(_ r: ClipSearch.Result) -> AttributedString {
        let line = r.item.title.replacingOccurrences(of: "\n", with: " ⏎ ")
        var a = AttributedString(line)
        guard line == r.item.title else { return a }
        for range in r.ranges {
            if let lower = AttributedString.Index(range.lowerBound, within: a), let upper = AttributedString.Index(range.upperBound, within: a) {
                a[lower..<upper].font = .system(size: 13, weight: .bold)
            }
        }
        return a
    }

    private func actionRow(_ id: String, _ text: String, keys: String, key: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            MenuRow(selected: action == id) {
                Text(text)
            } trailing: {
                shortcut(keys, key, selected: action == id)
            }
        }
        .buttonStyle(.plain)
        .onHover { if $0 { action = id } else if action == id { action = nil } }
    }

    /// Сочетание как в меню: модификаторы прижаты вправо, клавиша — в своей колонке.
    private func shortcut(_ modifiers: String, _ key: String, selected: Bool) -> some View {
        HStack(spacing: 2) {
            Text(modifiers)
            Text(key).frame(width: 14)
        }
        .foregroundStyle(selected ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        .fixedSize()
    }

    private func confirm(_ scope: ClipPanelModel.ClearScope) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: Spacing.s) {
            Text(scope == .all ? String(localized: "Очистить всю историю и закреплённое?") : String(localized: "Очистить историю, кроме закреплённого?"))
                .font(Typo.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.xs)
            Button("Отмена") { model.confirmClear = nil }
            Button("Очистить", role: .destructive) { clear(scope) }.buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(Spacing.m)
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(Palette.panelBorder))
        .shadow(color: .black.opacity(0.2), radius: 12, y: -4)
        .padding(Spacing.s)
    }
}

/// Пункт меню: 24 пт, выделенный — акцентом системы с белым текстом.
private struct MenuRow<Leading: View, Trailing: View>: View {
    let selected: Bool
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 7) {
            leading
            Spacer(minLength: Spacing.m)
            trailing
        }
        .font(.system(size: 13))
        .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }
}
