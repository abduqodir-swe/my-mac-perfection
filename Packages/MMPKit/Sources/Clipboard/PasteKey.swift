import Carbon

/// Код клавиши, которая с ⌘ даёт «v» в текущей раскладке: на Dvorak и AZERTY это не 9 (на Dvorak — ⌘K).
/// Свой маленький поиск через UCKeyTranslate: Буфер не зависит от Mac Fixes.
enum PasteKey {
    /// Привычное место «V» на ANSI-клавиатуре — если раскладку прочитать не удалось.
    private static let ansi: CGKeyCode = 9
    private static var cachedID = ""
    private static var cachedCode: CGKeyCode = ansi

    static var code: CGKeyCode {
        guard let cur = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return cachedCode }
        let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        let id = (property(cur, kTISPropertyInputSourceID) as String?  ?? "-") + "|" + (latin.flatMap { property($0, kTISPropertyInputSourceID) as String? } ?? "-")
        guard id != cachedID else { return cachedCode }
        cachedID = id
        cachedCode = find(in: cur) ?? latin.flatMap(find(in:)) ?? ansi
        return cachedCode
    }

    private static func property(_ src: TISInputSource, _ key: CFString) -> String? {
        TISGetInputSourceProperty(src, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }

    /// Первая клавиша, которая с ⌘ даёт «v» в этой раскладке.
    private static func find(in src: TISInputSource) -> CGKeyCode? {
        guard let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let cmd = UInt32(cmdKey >> 8) & 0xFF
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in UInt16(0)..<50 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let st = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), cmd, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &len, &chars)
                if st == noErr, len == 1, chars[0] == 0x76 { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
