import SwiftUI

/// Warm darkroom neutrals, matching the web app's palette.
enum Theme {
    static let bg = Color(red: 0.075, green: 0.067, blue: 0.063)
    static let panel = Color(red: 0.106, green: 0.094, blue: 0.086)
    static let raise = Color(red: 0.153, green: 0.137, blue: 0.125)
    static let line = Color(red: 0.2, green: 0.18, blue: 0.165)
    static let text = Color(red: 0.925, green: 0.894, blue: 0.839)
    static let muted = Color(red: 0.627, green: 0.588, blue: 0.541)
    static let accent = Color(red: 0.878, green: 0.408, blue: 0.235)
    static let accentInk = Color(red: 0.165, green: 0.078, blue: 0.031)

    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }
}
