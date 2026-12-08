import SwiftUI

/// A compatibility score as five stars, with half stars. Nil: five empty stars.
struct StarsView: View {
    let score: Double?
    let size: CGFloat
    var color: Color?       // Nil: the color of the score

    /// The SF Symbol of each star. A score goes to the nearest half star.
    static func symbols(_ score: Double?) -> [String] {
        let halves = Int(((score ?? 0) * 2).rounded())
        return (0..<5).map { halves >= $0 * 2 + 2 ? "star.fill" : halves == $0 * 2 + 1 ? "star.leadinghalf.filled" : "star" }
    }

    /// From green (5) to red (1). A score between two steps has the color of the lower one.
    static func color(_ score: Double?) -> Color {
        guard let score else { return Theme.textSecondary }
        switch score {
        case 5...: return Theme.buttonA
        case 4...: return Color(red: 0.70, green: 0.80, blue: 0.22)
        case 3...: return Theme.buttonY
        case 2...: return Color(red: 0.96, green: 0.52, blue: 0.16)
        default: return Theme.buttonB
        }
    }

    var body: some View {
        HStack(spacing: size * 0.12) {
            ForEach(Array(Self.symbols(score).enumerated()), id: \.offset) { _, symbol in
                Image(systemName: symbol).opacity(symbol == "star" ? 0.45 : 1)
            }
        }
        .font(.system(size: size))
        .foregroundStyle(color ?? Self.color(score))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.map { "\($0.formatted()) of 5 stars" } ?? "No score")
    }
}

/// A compatibility score as a number, for the corner of a game tile. The pointer shows what it means.
struct ScoreBadge: View {
    let score: CompatibilityScores.Score
    let scale: CGFloat

    var body: some View {
        let s = scale
        Text(score.number)
            .font(.system(size: 17 * s, weight: .heavy))
            .monospacedDigit()
            .foregroundStyle(.black)
            .padding(.horizontal, 8 * s)
            .frame(minWidth: 32 * s, minHeight: 32 * s)
            .background(StarsView.color(score.score), in: Capsule())
            .shadow(color: .black.opacity(0.5), radius: 4 * s, y: 1 * s)
            .contentShape(Capsule())
            .hoverHint(score.hint)
            .accessibilityLabel("Compatibility \(score.number) of 5")
            .padding(10 * s)
    }
}
