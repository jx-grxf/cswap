import SwiftUI

extension View {
    /// Liquid Glass for a control that floats above content, a system
    /// material before macOS 26 and an opaque fill with Reduce Transparency.
    func floatingSurface<S: InsettableShape>(in shape: S) -> some View {
        modifier(FloatingSurface(shape: shape))
    }

    /// The one main action of a surface.
    func mainActionStyle() -> some View {
        modifier(ActionStyle(isMain: true))
    }

    func actionStyle() -> some View {
        modifier(ActionStyle(isMain: false))
    }
}

private struct FloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.hairline))
        }
    }
}

private struct ActionStyle: ViewModifier {
    let isMain: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            if isMain {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else if isMain {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
