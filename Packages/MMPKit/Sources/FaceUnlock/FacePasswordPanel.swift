import Core
import SwiftUI

/// Окно, где пользователь вводит пароль от Mac. Проверяем его у системы и только потом сохраняем.
struct FacePasswordPanel: View {
    let save: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var wrong = false
    @State private var checking = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Пароль от Mac").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.textPrimary)
            SecureField("Пароль", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(check)
                .onChange(of: text) { if !text.isEmpty { wrong = false } }
            // Это согласие, а не подсказка: человек решает, менять ли безопасность на удобство.
            Text(wrong ? String(localized: "Пароль не подошёл")
                 : String(localized: "Face Unlock слабее Touch ID: видео с тобой может его обмануть."))
                .font(Typo.caption)
                .foregroundStyle(wrong ? Palette.danger : Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                Button("Включить", action: check).buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(text.isEmpty || checking)
            }
        }
        .padding(Spacing.xxl)
        .frame(width: 340)
        .background(Palette.window)
        .onAppear { focused = true }
        .onDisappear { text = "" }
    }

    private func check() {
        guard !text.isEmpty, !checking else { return }
        checking = true
        let p = text
        Task {
            let ok = await FaceLock.verify(p)
            checking = false
            if ok { save(Data(p.utf8)); dismiss() } else { text = ""; wrong = true }
        }
    }
}
