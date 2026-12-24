import AppKit
import SwiftUI

// Страница настроек из секций. Один и тот же код рисуется двумя способами:
// в своих темах — заголовок и карточки в прокрутке, в «Системном» — настоящая Form macOS
// (секции, разделители и отступы даёт система).
//
//   SettingsForm(String(localized: "Буфер")) {
//       SettingsSection(String(localized: "Панель")) { Row(…); Row(…) }
//       SettingsSection(String(localized: "История")) { … }
//   }
//
// Внутри SettingsForm — только секции (или Group из секций): в Form каждый вид верхнего уровня
// становится строкой, поэтому VStack-обёртки здесь не нужны.

/// Страница настроек.
public struct SettingsForm<Header: View, Content: View>: View {
    let title: String
    let header: Header
    let content: Content
    @Environment(\.themeStyle) private var style

    /// Страница со своим заголовком (например, модуль: значок, имя, тумблер).
    public init(_ title: String, @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.title = title; self.header = header(); self.content = content()
    }

    public var body: some View {
        if style == .native {
            Form {
                if Header.self != EmptyView.self { Section { header } }
                content
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .background(WindowTitle(title: title))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    header
                    content
                }
                .padding(.horizontal, Spacing.xxl)
                .padding(.top, 44)
                .padding(.bottom, Spacing.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension SettingsForm where Header == PageTitle {
    /// Обычная страница: заголовок и, если нужно, короткая строка состояния под ним.
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.header = PageTitle(title, subtitle); self.content = content()
    }
}

/// Заголовок страницы. В «Системном» заголовок показывает окно, а подзаголовок — первая секция формы.
public struct PageTitle: View {
    let title: String
    let subtitle: String?
    @Environment(\.themeStyle) private var style
    public init(_ title: String, _ subtitle: String? = nil) { self.title = title; self.subtitle = subtitle }

    public var body: some View {
        if style == .native {
            if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(style == .basic ? .system(size: 17, weight: .bold) : Typo.windowTitle)
                    .foregroundStyle(Palette.textPrimary)
                if let subtitle { Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary) }
            }
        }
    }
}

/// Секция страницы: заголовок над карточкой и, при необходимости, короткая сноска под ней.
public struct SettingsSection<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content
    @Environment(\.themeStyle) private var style

    public init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }

    public var body: some View {
        if style == .native {
            Section {
                content
            } header: {
                if let title { Text(title) }
            } footer: {
                if let footer { Text(footer).foregroundStyle(.secondary) }
            }
        } else {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let title { SectionLabel(title) }
                Card { content }
                if let footer {
                    Text(footer).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, Spacing.xs)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Значок ⓘ рядом с настройкой: подробности по нажатию, а не абзацем под строкой.
public struct InfoButton: View {
    let text: String
    @State private var shown = false
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Подробнее"))
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 260, alignment: .leading)
                .padding(12)
        }
    }
}

/// Заголовок окна в «Системном» виде: название открытой страницы, как в Системных настройках.
private struct WindowTitle: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.title = title
            w.titleVisibility = .visible
            w.titlebarAppearsTransparent = false
            w.toolbar?.isVisible = true
        }
    }
}

extension Notification.Name {
    /// Открыть настройки приложения; в `object` — id модуля, если нужна сразу его страница.
    public static let mmpOpenSettings = Notification.Name("mmp.openSettings")
}
