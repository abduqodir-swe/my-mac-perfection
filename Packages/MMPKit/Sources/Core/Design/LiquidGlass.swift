import SwiftUI

/// Вид стекла: обычное, прозрачное или с оттенком.
public enum GlassKind {
    case regular, clear
    case tinted(Color)
}

extension View {
    /// Жидкое стекло macOS 26+; на macOS 15 — системный матовый материал той же формы.
    @ViewBuilder
    public func liquidGlass<S: Shape>(_ kind: GlassKind = .regular, in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            switch kind {
            case .regular: glassEffect(.regular, in: shape)
            case .clear: glassEffect(.clear, in: shape)
            case .tinted(let c): glassEffect(.regular.tint(c), in: shape)
            }
        } else {
            switch kind {
            case .regular: background(.regularMaterial, in: shape)
            case .clear: background(.ultraThinMaterial, in: shape)
            case .tinted(let c): background { shape.fill(.regularMaterial).overlay(shape.fill(c)) }
            }
        }
    }
}
