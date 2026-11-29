import SwiftUI

/// The Read Aloud tab: the last 7 days' readings, newest first, each with ▶ (the pill, from the saved
/// audio) and delete; a row opens to show what was said. Searched from the toolbar, as History is.
/// Shown while `read-aloud` is on or there are readings (`MainView`).
struct ReadAloudView: View {
    @ObservedObject var store: ReadingStore
    let readAloud: ReadAloud
    var search = ""
    @State private var expanded: Set<UUID> = []
    /// The readings' page (`Pager`); back to the first when the search changes.
    @State private var pager = Pager()

    var body: some View {
        let shown = matching(store.readings)
        Form {
            Section {
                if shown.isEmpty {
                    Text(search.isEmpty ? "None yet. Select text in any app, then say “read this” in command mode."
                                        : "No reading matches “\(search)”.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("readAloud.empty")
                }
                ForEach(pager.slice(shown)) { reading in
                    ReadingRow(reading: reading, expanded: expanded.contains(reading.id),
                               onExpand: { expanded.formSymmetricDifference([reading.id]) },
                               onReplay: { _ = readAloud.replay(reading.id) },
                               onDelete: { readAloud.delete(reading.id) })
                }
            } header: {
                Text("Readings (\(shown.count))")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    PageBar(pager: $pager, total: shown.count, id: "readAloud")
                    Text("Every reading's audio is kept for 7 days. ▶ plays the saved audio: it doesn't ask the voice again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onTabShown { readAloud.prune() }
        .onChange(of: search) { pager.page = 0 }
    }

    /// Readings whose text, app or voice has `search` in it.
    private func matching(_ readings: [Reading]) -> [Reading] {
        readings.searched(search) { [$0.selection, $0.app ?? "", $0.language] + $0.cleaned }
    }
}

/// One reading: its first line, when, where from, how long and which voice; opened, all it said.
private struct ReadingRow: View {
    let reading: Reading
    let expanded: Bool
    let onExpand: () -> Void
    let onReplay: () -> Void
    let onDelete: () -> Void
    @Environment(\.dateContext) private var dates

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: onExpand) {
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                    .frame(width: 14)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(expanded ? "Hide the text" : "Show the text")
            .accessibilityIdentifier("readAloud.row.expand")
            VStack(alignment: .leading, spacing: 3) {
                Text(reading.firstLine).lineLimit(1).truncationMode(.tail)
                Text(details).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("readAloud.row.details")
                if expanded {
                    Text((reading.cleaned.isEmpty ? reading.chunks : reading.cleaned).joined(separator: "\n\n"))
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                        .accessibilityIdentifier("readAloud.row.text")
                }
            }
            Spacer()
            Button(action: onReplay) { Image(systemName: "play.fill") }
                .buttonStyle(.borderless)
                .disabled(reading.ready == 0)
                .help("Play it again")
                .accessibilityLabel("Replay")
                .accessibilityIdentifier("readAloud.row.replay")
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Delete")
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("readAloud.row.delete")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readAloud.row")
    }

    /// "Nov 29, 2026 at 2:05 PM · Safari · 1:05 · Simba 3.5 · beatrice · $0.0123", with how far it got
    /// if it stopped early before the cost.
    private var details: String {
        let seconds = Int(reading.duration.rounded())
        var parts = [dates.string(reading.date, Date.FormatStyle(date: .abbreviated, time: .shortened))]
        if let app = reading.app { parts.append(app) }
        parts.append(String(format: "%d:%02d", seconds / 60, seconds % 60))
        parts.append(ReadAloudConfig.display(model: reading.model, voice: reading.voice))
        if reading.stoppedEarly { parts.append("stopped early, \(reading.ready) of \(reading.chunks.count)") }
        parts.append(reading.cost.label)
        return parts.joined(separator: " · ")
    }
}
