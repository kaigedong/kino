import SwiftUI

/// The app's only feedback surface. Every write reports through `AppModel.toast`
/// — a failed favourite or a failed album add used to look exactly like a
/// no-op. It sits above the content and never takes a click, so a toast cannot
/// block the grid it is reporting on.
struct ToastOverlay: View {
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(Theme.body)
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .kinoGlassCapsule()
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.20), radius: 14, y: 4)
            .frame(maxWidth: 420)
            // Reduce Motion keeps the fade but drops the slide: the message
            // still arrives, it just does not travel across the screen.
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isStaticText)
    }
}
