import AppKit
import UniformTypeIdentifiers

/// Разбор брошенного на полку. Файл с диска — ссылкой на оригинал. Всё, у чего нет постоянного
/// места (вложение письма, картинка из браузера, ссылка, текст), копируется в папку полки сразу:
/// временный файл отправителя живёт только во время броска.
enum ShelfDrop {
    static let types: [UTType] = [.fileURL, .url, .image, .plainText, .data, .item]

    @discardableResult
    static func accept(_ providers: [NSItemProvider], into store: ShelfStore) -> Bool {
        var accepted = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { store.add([url]) } }
                }
            } else if let type = fileType(of: p) {
                accepted = true
                let suggested = p.suggestedName
                p.loadFileRepresentation(forTypeIdentifier: type) { tmp, _ in
                    guard let tmp else { return }
                    // Временный файл исчезнет после возврата — копируем здесь же, синхронно.
                    let name = suggested.map { n in
                        URL(fileURLWithPath: n).pathExtension.isEmpty && !tmp.pathExtension.isEmpty
                            ? n + "." + tmp.pathExtension : n
                    } ?? tmp.lastPathComponent
                    let staged = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString + "-" + name)
                    guard (try? FileManager.default.copyItem(at: tmp, to: staged)) != nil else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let dest = store.copyDestination(for: name)
                            if (try? FileManager.default.moveItem(at: staged, to: dest)) != nil { store.addCopy(dest) }
                        }
                    }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { saveLink(url, into: store) } }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                accepted = true
                _ = p.loadObject(ofClass: String.self) { text, _ in
                    guard let text, !text.isEmpty else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { saveText(text, into: store) } }
                }
            }
        }
        return accepted
    }

    /// Тип с файловым представлением: картинка, PDF, любой «контент» (в том числе обещанный файл из почты).
    private static func fileType(of p: NSItemProvider) -> String? {
        p.registeredTypeIdentifiers.first { id in
            guard let t = UTType(id) else { return false }
            return t.conforms(to: .image) || t.conforms(to: .pdf) || t.conforms(to: .movie) || t.conforms(to: .audio)
                || (t.conforms(to: .content) && !t.conforms(to: .text) && !t.conforms(to: .url))
                || t.conforms(to: .archive)
        }
    }

    /// Ссылка из браузера — файлом .webloc: его можно вытащить с полки и открыть.
    private static func saveLink(_ url: URL, into store: ShelfStore) {
        let name = (url.host() ?? "Ссылка").replacingOccurrences(of: "www.", with: "")
        let dest = store.copyDestination(for: name + ".webloc")
        let plist: [String: Any] = ["URL": url.absoluteString]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              (try? data.write(to: dest)) != nil else { return }
        store.addCopy(dest)
    }

    private static func saveText(_ text: String, into store: ShelfStore) {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Текст"
        let title = String(first.prefix(32)).replacingOccurrences(of: "/", with: "-")
        let dest = store.copyDestination(for: title + ".txt")
        guard (try? text.write(to: dest, atomically: true, encoding: .utf8)) != nil else { return }
        store.addCopy(dest)
    }
}
