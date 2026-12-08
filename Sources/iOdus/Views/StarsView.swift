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

    static func color(_ score: Double?) -> Color {
        guard let score else { return Theme.textSecondary }
        return score >= 4 ? Theme.buttonA : score >= 3 ? Theme.buttonY : Theme.buttonB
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
