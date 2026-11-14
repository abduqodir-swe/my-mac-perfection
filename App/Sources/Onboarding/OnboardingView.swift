import AppKit
import Core
import SwiftUI

final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    static let doneKey = "internal.onboardingDone"

    private lazy var window = AppWindow(title: "Добро пожаловать", size: NSSize(width: 720, height: 480)) { [unowned self] in
        AnyView(OnboardingView(registry: AppDelegate.shared.registry) { self.finish() })
    }

    func show() { window.show() }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        window.close()
    }
}

/// Первый запуск: знакомство, разрешения, модули, перенос настроек.
struct OnboardingView: View {
    let registry: ModuleRegistry
    let finish: () -> Void
    @State private var step = 0
    private let steps = ["Знакомство", "Разрешения", "Модули", "Перенос"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepsBar.padding(.top, 40).padding(.horizontal, Spacing.xxl)
            Group {
                switch step {
                case 0: intro
                case 1: permissions
                case 2: modules
                default: transfer
                }
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.top, Spacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer.padding(Spacing.xxl)
        }
        .frame(width: 720, height: 480)
    }

    private var stepsBar: some View {
        HStack(spacing: Spacing.l) {
            ForEach(steps.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    if i < step {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
                    } else {
                        Text("\(i + 1)").font(Typo.keyHint)
                            .foregroundStyle(i == step ? Palette.onAccent : Palette.textSecondary)
                            .frame(width: 18, height: 18)
                            .background(i == step ? Palette.accent : Palette.fillStrong, in: Circle())
                    }
                    Text(steps[i]).font(Typo.body)
                        .foregroundStyle(i == step ? Palette.textPrimary : Palette.textSecondary)
                }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            IconTile("rectangle.topthird.inset.filled", color: Palette.accent, size: 46)
            Text("Одно приложение вместо пятнадцати").font(Typo.windowTitle).foregroundStyle(Palette.textPrimary)
            Text("Живёт в менюбаре и в челке. Каждая функция — отдельный модуль, который можно выключить. Сейчас готов каркас: модули появятся по фазам.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Text("Если перехват клавиш мешает, нажми").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                KeyHint(InputHub.panicTitle)
                Text("— все перехваты отключатся разом.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Разрешения").font(Typo.windowTitle).foregroundStyle(Palette.textPrimary)
            Text("Можно отложить: зависящие модули запустятся ограниченными и подскажут, чего не хватает.")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            PermissionsCard(registry: registry)
        }
    }

    private var modules: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Модули").font(Typo.windowTitle).foregroundStyle(Palette.textPrimary)
            Text("Включи нужные. Потом это меняется в главном меню или в настройках.")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            Card {
                ForEach(registry.modules, id: \.descriptor.id) { m in ModuleRow(module: m, registry: registry) }
            }
        }
    }

    private var transfer: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Перенос настроек").font(Typo.windowTitle).foregroundStyle(Palette.textPrimary)
            Text("Если приложение уже стояло на другом Mac, импортируй файл экспорта или автобэкапа.")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            TransferCard()
        }
    }

    private var footer: some View {
        HStack {
            Button("Перенести настройки с другого Mac") { Transfer.importFile() }
                .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.accent)
            Spacer()
            if step > 0 {
                Button("Назад") { step -= 1 }.buttonStyle(.secondary).keyboardShortcut(.leftArrow, modifiers: [])
            }
            if step < steps.count - 1 {
                Button("Далее") { step += 1 }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            } else {
                Button("Готово") { finish() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
    }
}
