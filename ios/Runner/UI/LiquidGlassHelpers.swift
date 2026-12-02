import SwiftUI

private struct AdaptiveGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let clear: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(resolvedGlass, in: shape)
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                        .opacity(clear ? 0.48 : 0.92)
                        .overlay {
                            if let tint {
                                shape.fill(tint.opacity(0.18))
                            }
                        }
                }
                .overlay {
                    shape.stroke(Color.white.opacity(clear ? 0.22 : 0.16), lineWidth: 0.75)
                }
        }
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        var glass: Glass = clear ? .clear : .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

extension View {
    func adaptiveGlass<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        modifier(AdaptiveGlassModifier(shape: shape, tint: tint, interactive: interactive, clear: clear))
    }

    func adaptiveGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        modifier(AdaptiveGlassModifier(shape: Capsule(), tint: tint, interactive: interactive, clear: clear))
    }
}
