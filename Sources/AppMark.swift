import SwiftUI

/// The app's icon at the top of its first screens, light or dark with the device: drawn from the shapes and the colours of
/// AppIcon.icon, which iOS has no way to ask for. Shared by the Mac, iPhone and iPad.
struct AppMark: View {
    var size: CGFloat = 72
    @Environment(\.colorScheme) private var scheme

    /// Its three triangles, the one behind first: each by its corners before they are rounded, in the icon's 1,024 points.
    private static let fan: [(color: Color, corners: [CGPoint])] = [
        (Color(red: 0.46, green: 0.39, blue: 0.96), [CGPoint(x: 180, y: 291), CGPoint(x: 761, y: 205), CGPoint(x: 537, y: 748)]),
        (Color(red: 0.91, green: 0.36, blue: 0.49), [CGPoint(x: 266, y: 250), CGPoint(x: 843, y: 358), CGPoint(x: 455, y: 798)]),
        (Color(red: 0.95, green: 0.70, blue: 0.33), [CGPoint(x: 362, y: 239), CGPoint(x: 872, y: 529), CGPoint(x: 362, y: 819)]),
    ]

    var body: some View {
        let isDark = scheme == .dark
        let tile = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        let page = isDark ? [Color(red: 0.11, green: 0.13, blue: 0.28), Color(red: 0.03, green: 0.04, blue: 0.08)]
            : [Color(red: 0.97, green: 0.97, blue: 0.98), Color(red: 0.85, green: 0.855, blue: 0.9)]
        tile.fill(LinearGradient(colors: page, startPoint: .top, endPoint: .bottom))
            .overlay {
                ForEach(Self.fan.indices, id: \.self) { n in
                    triangle(Self.fan[n].corners)
                        .fill(Self.fan[n].color.opacity(0.94))
                        .shadow(color: .black.opacity(isDark ? 0.4 : 0.2), radius: size * 0.02, y: size * 0.012)
                }
            }
            .overlay { tile.strokeBorder(.white.opacity(isDark ? 0.14 : 0.9), lineWidth: 1) }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(isDark ? 0.5 : 0.22), radius: size * 0.14, y: size * 0.07)
            .accessibilityHidden(true)
    }

    private func triangle(_ corners: [CGPoint]) -> Path {
        Path { path in
            // From the middle of its last side, so the first corner is rounded as the others are.
            path.move(to: CGPoint(x: (corners[2].x + corners[0].x) / 2, y: (corners[2].y + corners[0].y) / 2))
            for n in 0..<3 { path.addArc(tangent1End: corners[n], tangent2End: corners[(n + 1) % 3], radius: 74) }
            path.closeSubpath()
        }
        .applying(CGAffineTransform(scaleX: size / 1024, y: size / 1024))
    }
}
