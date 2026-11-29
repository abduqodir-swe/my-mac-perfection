import AppKit
import Core
import SwiftUI

/// Уведомление в острове: значок приложения, «Приложение · заголовок», текст в две строки.
/// Клик — открыть приложение.
struct NotificationBanner: View {
    let note: MirroredNote
    let notchHeight: CGFloat

    var body: some View {
        Button { NotificationMirror.open(note) } label: {
            HStack(alignment: .center, spacing: Spacing.m) {
                Group {
                    if let icon = note.icon {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "bell.fill").font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(note.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                        if note.appName != note.title {
                            Text("· \(note.appName)").font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                    }
                    if let line = [note.subtitle, note.body].compactMap({ $0 }).joined(separator: " — ").nilIfEmpty {
                        Text(line).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: IslandModel.noteBand)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
