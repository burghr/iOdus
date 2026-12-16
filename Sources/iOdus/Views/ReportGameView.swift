import SwiftUI

/// The report page of a game: the player's score for one runtime, and all the data that iOdus sends.
struct ReportGameView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        VStack(alignment: .leading, spacing: 18 * s) {
            VStack(alignment: .leading, spacing: 10 * s) {
                HStack(alignment: .firstTextBaseline, spacing: 20 * s) {
                    Text("Report how it runs")
                        .font(.system(size: 40 * s, weight: .semibold))
                    Text(game.title)
                        .font(.system(size: 20 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Text("Your score helps other players. A new report replaces your last one for the same runtime.")
                    .font(.system(size: 18 * s))
                    .foregroundStyle(Theme.textSecondary)
            }
            row(.runtime, "Runtime that you played with", s) { runtime(s) }
            row(.score, "Score", s) { scores(s) }
            row(.notes, "Notes (optional)", s) { notes(s) }
            sentData(s)
            send(s)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 1100 * s, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.sidePadding * s)
        .padding(.top, 150 * s)
        .foregroundStyle(Theme.textPrimary)
        .background(
            LinearGradient(colors: [Color(white: 0.10), Theme.background], startPoint: .top, endPoint: .bottom)
        )
    }

    private func row(_ row: GameReportRow, _ title: String, _ s: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10 * s) {
            Text(title)
                .font(.system(size: 18 * s, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 14 * s)
        .background(Theme.tile.opacity(0.9))
        .focusFrame(model.reportDraft.row == row, scale: s)
        .contentShape(Rectangle())
        .onTapGesture { model.reportDraft.row = row }
    }

    private func runtime(_ s: CGFloat) -> some View {
        let index = model.runtimes.firstIndex { $0.id == model.reportDraft.runtimeID }
        return HStack(spacing: 16 * s) {
            arrow("chevron.left", .left, enabled: (index ?? 0) > 0, s)
            Text(index.map { model.runtimes[$0].displayName } ?? model.reportDraft.runtimeID)
                .font(.system(size: 21 * s, weight: .semibold))
            arrow("chevron.right", .right, enabled: (index ?? 0) < model.runtimes.count - 1, s)
        }
    }

    private func arrow(_ symbol: String, _ direction: Direction, enabled: Bool, _ s: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18 * s, weight: .semibold))
            .opacity(enabled ? 1 : 0.25)
            .padding(6 * s)
            .contentShape(Rectangle())
            .onClick(enabled: enabled) {
                model.reportDraft.row = .runtime
                model.moveReport(direction)
            }
    }

    private func scores(_ s: CGFloat) -> some View {
        HStack(spacing: 12 * s) {
            ForEach(GameReport.scores, id: \.score) { item in
                let selected = model.reportDraft.score == item.score
                VStack(spacing: 8 * s) {
                    StarsView(score: Double(item.score), size: 20 * s, color: .white)
                    Text(item.meaning)
                        .font(.system(size: 15 * s))
                        .multilineTextAlignment(.center)
                        .lineLimit(2, reservesSpace: true)
                }
                .frame(maxWidth: .infinity)
                .padding(10 * s)
                .background(selected ? Theme.accent : Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8 * s))
                .contentShape(Rectangle())
                .onClick(enabled: !model.reportDraft.sending) {
                    guard !model.reportDraft.sending else { return }
                    model.reportDraft.row = .score
                    model.reportDraft.score = item.score
                }
            }
        }
    }

    private func notes(_ s: CGFloat) -> some View {
        let text = model.reportDraft.notes
        let typing = model.reportDraft.row == .notes
        return VStack(alignment: .leading, spacing: 6 * s) {
            Text((text.isEmpty && !typing ? "What works, and what does not? Type with the keyboard." : text) + (typing ? "|" : ""))
                .font(.system(size: 19 * s))
                .foregroundStyle(text.isEmpty && !typing ? Theme.textSecondary : Theme.textPrimary)
                .lineLimit(3, reservesSpace: true)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text("Do not write names, email addresses or other private data.")
                Spacer()
                Text("\(text.utf16.count)/\(GameReport.maxNotes)").monospacedDigit()
            }
            .font(.system(size: 14 * s))
            .foregroundStyle(Theme.textSecondary)
        }
    }

    private func sentData(_ s: CGFloat) -> some View {
        let facts = model.reportFacts(for: game)
        let parts = ["product ID \(game.id)", "iOdus \(facts.version)", facts.recipe.map { "recipe version \($0)" },
                     facts.chip, "macOS \(facts.macOS)", "an ID made from the hardware ID of this Mac"].compactMap { $0 }
        return Text("iOdus also sends: \(parts.joined(separator: ", ")). It sends no account data.")
            .font(.system(size: 16 * s))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func send(_ s: CGFloat) -> some View {
        HStack(spacing: 12 * s) {
            if model.reportDraft.sending {
                ProgressView().controlSize(.small).tint(.white)
            } else {
                Image(systemName: "paperplane.fill")
            }
            Text(model.reportDraft.sending ? "Sending…" : "Send report")
        }
        .font(.system(size: 21 * s, weight: .semibold))
        .padding(.horizontal, 28 * s)
        .frame(height: 56 * s)
        .background(model.reportDraft.score == nil ? Theme.tile : Theme.accent)
        .focusFrame(model.reportDraft.row == .send, scale: s)
        .contentShape(Rectangle())
        .onClick(enabled: model.reportDraft.score != nil && !model.reportDraft.sending) {
            model.reportDraft.row = .send
            model.confirm()
        }
    }
}
