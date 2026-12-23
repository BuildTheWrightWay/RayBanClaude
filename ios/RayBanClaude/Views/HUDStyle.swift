import SwiftUI

// Shared look of the app: Apple's own colors, type and spacing, so it reads like a normal iPhone app,
// follows light and dark mode and respects the text size set in iOS.

extension Color {
    /// Screen background
    static let appBackground = Color(uiColor: .systemBackground)
    /// Cards, bubbles and round buttons on the background
    static let appSurface = Color(uiColor: .secondarySystemBackground)
    /// Fields inside cards
    static let appField = Color(uiColor: .tertiarySystemBackground)
    /// The one accent color
    static let appAccent = Color.blue
}

enum AppMetrics {
    static let cardRadius: CGFloat = 20
    static let fieldRadius: CGFloat = 12
    static let sideButton: CGFloat = 52
    static let micButton: CGFloat = 84
    static let screenPadding: CGFloat = 20
}

extension View {
    /// Rounded card for questions and messages from the app
    func appCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous))
    }
}

/// Number of a step in a guide
struct StepBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Color.appAccent, in: Circle())
            .accessibilityLabel("Step \(number)")
    }
}

/// White symbol on a colored square, like the rows in the iPhone's Settings app
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Full-width button on a card: filled for the main choice, plain for the other
struct CardButtonStyle: ButtonStyle {
    var color: Color = .appAccent
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(filled ? Color.white : color)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(filled ? color : color.opacity(0.12), in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
