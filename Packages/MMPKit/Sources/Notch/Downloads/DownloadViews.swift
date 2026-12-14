import AppKit
import Core
import SwiftUI

extension DownloadWatcher {
    static let tint = Color(hex: 0x4C9DFF)
}

/// Загрузка в покое: слева кольцо со стрелкой (проценты или вращение, если размер неизвестен),
/// справа проценты или скачанный объём; несколько загрузок — их число.
struct DownloadLiveView: View {
    let watcher: DownloadWatcher
    let notch: CGSize

    var body: some View {
        let items = watcher.active
        let known = items.compactMap(\.total).reduce(Int64(0), +)
        let got = items.reduce(Int64(0)) { $0 + $1.bytes }
        // Целые проценты: кольцо и подпись меняются (и анимируются) только при новом проценте.
        // Процент считаем один раз из сырой доли — подпись берёт его же (иначе двойное округление вниз).
        let percent: Int? = items.allSatisfy({ $0.total != nil }) && known > 0
            ? Int((min(Double(got) / Double(known), 1) * 100).rounded(.down)) : nil
        let progress = percent.map { Double($0) / 100 }
        HStack(spacing: 0) {
            DownloadRing(progress: progress, size: 16, lineWidth: 2.5)
                .frame(width: IslandModel.downloadSide)
            Spacer(minLength: notch.width)
            Text(label(percent: percent, got: got, count: items.count))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .frame(width: IslandModel.downloadSide)
        }
        .frame(height: notch.height)
        .animation(Springs.control, value: progress)
    }

    private func label(percent: Int?, got: Int64, count: Int) -> String {
        let main = percent.map { "\($0)%" } ?? got.humanBytes
        return count > 1 ? "\(count) · \(main)" : main
    }
}

/// Кольцо загрузки: заполняется по процентам; без полного размера — бегущая дуга.
struct DownloadRing: View {
    let progress: Double?
    let size: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: lineWidth)
            if let progress {
                Circle().trim(from: 0, to: max(progress, 0.02))
                    .stroke(DownloadWatcher.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                // Загрузка без размера идёт минутами: дугу крутит Core Animation, остров кадров не считает.
                SpinningArc(color: DownloadWatcher.tint, trim: 0.28, lineWidth: lineWidth, speed: 360)
            }
            Image(systemName: "arrow.down").font(.system(size: size * 0.45, weight: .heavy))
                .foregroundStyle(DownloadWatcher.tint)
        }
        .frame(width: size, height: size)
    }
}

/// Скачалось: строка под вырезом — значок и имя файла, «На полку» и «Показать».
/// Саму строку можно утащить в любое окно.
struct DownloadedBanner: View {
    let url: URL
    let notchHeight: CGFloat
    let shelf: ShelfStore?
    @State private var shelved = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Скачано").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Text(url.lastPathComponent).font(Typo.body).foregroundStyle(Palette.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .contentShape(Rectangle())
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            Spacer(minLength: Spacing.s)
            if let shelf {
                Button(shelved ? String(localized: "На полке") : String(localized: "На полку")) {
                    shelf.add([url])
                    shelved = true
                    Haptics.tap()
                }
                .buttonStyle(.secondary)
                .disabled(shelved)
            }
            Button("Показать") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(.secondary)
        }
        .padding(.horizontal, Spacing.l)
        .frame(height: IslandModel.downloadedBand)
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
        .animation(Springs.control, value: shelved)
    }
}
