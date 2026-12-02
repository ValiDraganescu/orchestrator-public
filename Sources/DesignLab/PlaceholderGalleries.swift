import SwiftUI
import OrchestratorUI

struct ButtonsGallery: View {
    var body: some View {
        EmptyState(
            icon: "rectangle.and.hand.point.up.left",
            iconSize: 48,
            iconColor: Color.secondary.opacity(0.5),
            title: "Buttons",
            message: "Empty section. Add components here as the design system grows."
        )
    }
}

struct TypographyGallery: View {
    var body: some View {
        EmptyState(
            icon: "textformat",
            iconSize: 48,
            iconColor: Color.secondary.opacity(0.5),
            title: "Typography",
            message: "Empty section. Add components here as the design system grows."
        )
    }
}

struct ColorsGallery: View {
    var body: some View {
        EmptyState(
            icon: "paintpalette",
            iconSize: 48,
            iconColor: Color.secondary.opacity(0.5),
            title: "Colors",
            message: "Empty section. Add components here as the design system grows."
        )
    }
}
