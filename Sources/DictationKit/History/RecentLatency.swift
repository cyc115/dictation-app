import SwiftUI

/// Your recent dictations' waits (stop → text) one by one, and which models gave them: for finding
/// a slow model or a slow spell. Home shows it when Settings → Show detailed analytics is on.
struct RecentLatency {
    enum Window: String, CaseIterable, Identifiable {
        case tenMinutes, thirtyMinutes, last25

        var id: String { rawValue }

        var title: String {
            switch self {
            case .tenMinutes: return "10 min"
            case .thirtyMinutes: return "30 min"
            case .last25: return "Last 25"
            }
        }

        /// How far back the window reaches; nil when it's the last 25 dictations instead.
        var seconds: TimeInterval? {
            switch self {
            case .tenMinutes: return 10 * 60
            case .thirtyMinutes: return 30 * 60
            case .last25: return nil
            }
        }
    }

    struct Row: Identifiable {
        let id: UUID
        let date: Date
        let speaking: TimeInterval
        let transcribing: TimeInterval
        let polishing: TimeInterval?
        var transcribedBy: ModelAnswer?
        var polishedBy: ModelAnswer?
        /// What went wrong, one line per failed request (the hover card's red lines); nil: nothing did.
        var errors: String?
        /// It never became text (`FailedDictation`).
        var noText = false

        var transcribedByBackup: Bool { transcribedBy?.byBackup == true }
        var polishedByBackup: Bool { polishedBy?.byBackup == true }
        /// Stop → text: what you waited for.
        var wait: TimeInterval { transcribing + (polishing ?? 0) }

        /// The wait's parts for the hover card: how long, which model, and what the backup did.
        var parts: [Part] {
            var parts = [Part(phase: .speech, seconds: transcribing, answer: transcribedBy, noText: noText)]
            if let polishing { parts.append(Part(phase: .polish, seconds: polishing, answer: polishedBy, noText: false)) }
            return parts
        }

        /// Everything the hover card says, as text (VoiceOver reads it; tests check it).
        var details: String {
            var lines = ["Spoke \(spoke), waited \(Self.seconds(wait))" + (noText ? ", no text" : "")]
            for part in parts {
                lines.append("\(part.title) \(Self.seconds(part.seconds))" + (part.model.map { ", " + $0 } ?? "")
                    + (part.note.map { " (\($0))" } ?? ""))
            }
            if let errors { lines.append(errors) }
            return lines.joined(separator: "\n")
        }

        static func seconds(_ value: TimeInterval) -> String { TimeBreakdownView.number(value) + " s" }
        /// How long you spoke: whole seconds under a minute ("8 s"), else "1:05".
        var spoke: String { speaking < 59.5 ? "\(Int(speaking.rounded())) s" : TimeBreakdownView.number(speaking) }
    }

    /// One part of a dictation's wait, as the hover card shows it.
    struct Part: Equatable {
        let phase: Phase
        let seconds: TimeInterval
        /// The model whose answer was used, for display; nil when none was recorded or none answered.
        let model: String?
        /// What the backup did, or that no answer came; nil when the main model just answered.
        let note: String?

        var title: String { phase == .speech ? "Transcribing" : "Polishing" }

        init(phase: Phase, seconds: TimeInterval, answer: ModelAnswer?, noText: Bool) {
            self.phase = phase
            self.seconds = seconds
            let name = { (id: String?) in id.map(ModelAnswer.displayName) }
            if answer?.failed == true || noText {
                model = nil
                note = phase == .speech ? "no text" : "gave up, pasted unpolished"
            } else if let answer, answer.byBackup {
                model = name(answer.model)
                note = "the backup; \(name(answer.main) ?? "the main model") was late"
            } else if let answer, let backup = answer.backup {
                model = name(answer.main)
                let failed = answer.failures?.contains { $0.model == backup } == true
                note = "backup \(name(backup) ?? "") asked too" + (failed ? ", failed" : "")
            } else if let answer, let first = answer.routedFrom {
                model = name(answer.main)
                note = "routed from \(name(first) ?? first): heard Chinese"
            } else {
                model = name(answer?.main)
                note = nil
            }
        }
    }

    /// A wait over `slow` seconds is slow, over `verySlow` very slow.
    static let slow: TimeInterval = 3
    static let verySlow: TimeInterval = 8
    enum Severity {
        case normal, slow, verySlow
        init(_ wait: TimeInterval) {
            self = wait > RecentLatency.verySlow ? .verySlow : wait > RecentLatency.slow ? .slow : .normal
        }
    }

    enum Phase: String {
        case speech = "Speech"
        case polish = "Polish"
    }

    /// One model's share of a phase in the window.
    struct ModelStats: Identifiable {
        let phase: Phase
        let model: String
        let isBackup: Bool
        /// A main model: the dictations it was asked for. A backup: the times it was asked.
        let asked: Int
        /// The times its answer was used.
        let answered: Int
        /// The times its request failed (an error, or out of time).
        var failed = 0
        /// Of the answers used.
        let typical: TimeInterval?
        let slowest: TimeInterval?

        var id: String { "\(phase.rawValue)|\(model)|\(isBackup)" }

        /// "8 of 11 (73%)" for a main model; "Asked 8, first 3" for a backup.
        var answeredLabel: String {
            guard !isBackup else { return "Asked \(asked), first \(answered)" }
            let percent = Int((Double(answered) / Double(max(asked, 1)) * 100).rounded())
            return "\(answered) of \(asked) (\(percent)%)"
        }
        /// "2 failed"; nil when none did.
        var failedLabel: String? { failed > 0 ? "\(failed) failed" : nil }
    }

    /// A dictation's failed requests, one line each: "Speech · voxtral-mini-transcribe: No endpoints
    /// found …"; with polish that gave up, a line saying the raw text was pasted. nil: none.
    static func errors(speech: ModelAnswer?, polish: ModelAnswer?) -> String? {
        var lines: [String] = []
        for (phase, answer) in [(Phase.speech, speech), (.polish, polish)] {
            for failure in answer?.failures ?? [] {
                lines.append("\(phase.rawValue) · \(ModelAnswer.displayName(failure.model)): \(failure.message)")
            }
        }
        if polish?.failed == true { lines.append("Polish gave up: your words were pasted unpolished.") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Newest first.
    let rows: [Row]
    let models: [ModelStats]

    /// Timed dictations and those that never became text (`failed`), newest first.
    init(_ entries: [HistoryEntry], failed: [FailedDictation] = [], window: Window, now: Date) {
        let timed = entries.filter { $0.transcribeSeconds != nil }.map(Self.row)
            + failed.map { f in
                Row(id: f.id, date: f.date, speaking: f.duration, transcribing: f.seconds, polishing: nil,
                    transcribedBy: f.transcribedBy, errors: Self.errors(failed: f), noText: true)
            }
        let all = timed.sorted { $0.date > $1.date }
        rows = window.seconds.map { seconds in all.filter { now.timeIntervalSince($0.date) <= seconds } } ?? Array(all.prefix(25))
        let shown = Set(rows.map(\.id))
        let answers = entries.filter { shown.contains($0.id) }
        models = Self.stats(.speech, answers.compactMap { e in e.transcribedBy.map { ($0, e.transcribeSeconds ?? 0) } }
                                + failed.filter { shown.contains($0.id) }.compactMap { f in f.transcribedBy.map { ($0, f.seconds) } })
            + Self.stats(.polish, answers.compactMap { e in e.polishedBy.flatMap { by in e.polishSeconds.map { (by, $0) } } })
    }

    private static func row(_ e: HistoryEntry) -> Row {
        Row(id: e.id, date: e.date, speaking: e.duration, transcribing: e.transcribeSeconds ?? 0,
            polishing: e.polishSeconds, transcribedBy: e.transcribedBy, polishedBy: e.polishedBy,
            errors: errors(speech: e.transcribedBy, polish: e.polishedBy))
    }

    /// A failed dictation's hover: each model's failure (or what you were told, when no model was
    /// asked), then that nothing was typed.
    static func errors(failed: FailedDictation) -> String {
        (errors(speech: failed.transcribedBy, polish: nil) ?? failed.error) + "\nNothing was typed."
    }

    /// The lines that became text: the waits are "stop to text", so a failure isn't one.
    var texted: [Row] { rows.filter { !$0.noText } }
    var typicalWait: TimeInterval? { TimeBreakdown.median(texted.map(\.wait)) }
    var slowestWait: TimeInterval? { texted.map(\.wait).max() }
    var typicalTranscribing: TimeInterval? { TimeBreakdown.median(texted.map(\.transcribing)) }
    var typicalPolishing: TimeInterval? { TimeBreakdown.median(texted.compactMap(\.polishing)) }

    func count(slowerThan seconds: TimeInterval) -> Int { texted.filter { $0.wait > seconds }.count }

    /// A phase's main models, then its backups; the most asked first.
    static func stats(_ phase: Phase, _ answers: [(by: ModelAnswer, seconds: TimeInterval)]) -> [ModelStats] {
        func group(backup: Bool) -> [ModelStats] {
            let key: (ModelAnswer) -> String? = { backup ? $0.backup : $0.main }
            return Dictionary(grouping: answers.filter { key($0.by) != nil }, by: { key($0.by)! })
                .map { model, list in
                    let used = list.filter { $0.by.byBackup == backup && $0.by.failed != true }.map(\.seconds)
                    let failed = list.filter { $0.by.failures?.contains { $0.model == model } == true }.count
                    return ModelStats(phase: phase, model: model, isBackup: backup, asked: list.count, answered: used.count,
                                      failed: failed, typical: TimeBreakdown.median(used), slowest: used.max())
                }
                .sorted { $0.asked != $1.asked ? $0.asked > $1.asked : $0.model < $1.model }
        }
        return group(backup: false) + group(backup: true)
    }

    /// "3.1× slower than usual" from 1.5 times the usual, else "normal".
    static func comparison(_ recent: TimeInterval, usual: TimeInterval) -> String {
        let ratio = recent / max(usual, 0.01)
        return ratio >= 1.5 ? String(format: "%.1f× slower than usual", ratio) : "normal"
    }
}

// MARK: - View

struct RecentLatencyView: View {
    let entries: [HistoryEntry]
    /// Dictations that never became text: lines with a red dot and "no text".
    var failed: [FailedDictation] = []
    /// Your typical dictation over the last 100, to compare with.
    var usual: TimeBreakdown?
    /// Seconds before the speech backup is asked, marked on the bars; nil when there's no backup.
    var backupWait: TimeInterval?
    /// Fixed in tests; otherwise the window follows the clock.
    var now: Date?
    @State var window: RecentLatency.Window = .thirtyMinutes
    @Environment(\.dateContext) private var dates

    /// Slow waits in orange, very slow in red (`RecentLatency.Severity`).
    fileprivate static func color(_ severity: RecentLatency.Severity) -> Color {
        switch severity {
        case .normal: .primary
        case .slow: .orange
        case .verySlow: .red
        }
    }
    /// A bar's full width; longer waits are cut off there (their number still shows).
    static let scale: TimeInterval = 10

    fileprivate static let transcribing = Color(nsColor: .systemPurple)
    fileprivate static let polishing = Color(nsColor: .systemOrange)

    var body: some View {
        if let now { content(now) } else { TimelineView(.everyMinute) { content($0.date) } }
    }

    private func content(_ now: Date) -> some View {
        let latency = RecentLatency(entries, failed: failed, window: window, now: now)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent dictations").font(.title2.bold())
                    Text(subtitle(latency.rows.count)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Picker("Window", selection: $window) {
                    ForEach(RecentLatency.Window.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("recent.window")
            }
            .padding(.top, 8)
            if latency.rows.isEmpty {
                Text("No dictations in this time. Pick a longer window, or dictate something.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileBackground()
                    .accessibilityIdentifier("recent.empty")
            } else {
                Grid(horizontalSpacing: 10) {
                    GridRow {
                        stat(TimeBreakdownView.number(latency.typicalWait ?? 0), "sec", "Typical wait, stop to text", id: "typical")
                        stat(TimeBreakdownView.number(latency.slowestWait ?? 0), "sec", "Slowest wait", id: "slowest")
                        stat(String(latency.count(slowerThan: RecentLatency.slow)), "of \(latency.texted.count)",
                             "Waited over \(Int(RecentLatency.slow)) seconds", id: "slow")
                    }
                }
                waits(latency)
                if !latency.models.isEmpty { models(latency.models) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent")
    }

    private func subtitle(_ count: Int) -> String {
        let dictations = count == 1 ? "1 dictation" : "\(count) dictations"
        switch window {
        case .last25: return "Your last \(dictations), newest first"
        default: return "\(dictations) in the last \(window.title), newest first"
        }
    }

    private func stat(_ value: String, _ unit: String, _ caption: String, id: String) -> some View {
        StatTile(value, unit, caption: caption, id: "recent." + id)
    }

    // MARK: Waits

    private func waits(_ latency: RecentLatency) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let usual {
                VStack(alignment: .leading, spacing: 5) {
                    if let recent = latency.typicalTranscribing {
                        comparison("Transcribing", recent, usual: usual.transcribing, color: Self.transcribing)
                    }
                    if let recent = latency.typicalPolishing, let usualPolish = usual.polishing {
                        comparison("Polishing", recent, usual: usualPolish, color: Self.polishing)
                    }
                }
                Divider()
            }
            legend(errors: latency.rows.contains { $0.errors != nil })
            HStack(spacing: 10) {
                Text("Stopped").frame(width: 64, alignment: .leading)
                HStack {
                    Text("0"); Spacer(); Text("5 s"); Spacer(); Text("\(Int(Self.scale)) s+")
                }
                Text("Wait").frame(width: 52, alignment: .trailing)
                Color.clear.frame(width: Self.dotSlot)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            VStack(spacing: 2) {
                ForEach(latency.rows) { row(_: $0) }
            }
            Text("Each line is one dictation: the wait after you stopped, split into its parts. Hover a line for how long you spoke, which models answered, the backup and any error.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileBackground()
    }

    private func comparison(_ part: String, _ recent: TimeInterval, usual: TimeInterval, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(part) \(RecentLatency.comparison(recent, usual: usual))").fontWeight(.semibold)
            Text("\(TimeBreakdownView.number(recent)) s here, \(TimeBreakdownView.number(usual)) s over your last 100")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recent.compare." + part)
    }

    private func legend(errors: Bool) -> some View {
        HStack(spacing: 16) {
            swatch(Self.transcribing, "Transcribing")
            swatch(Self.polishing, "Polishing")
            HStack(spacing: 6) {
                Rectangle().fill(Color.secondary).overlay(BackupStripes()).frame(width: 16, height: 8)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                Text("Answered by the backup")
            }
            if let backupWait {
                HStack(spacing: 6) {
                    DashedLine().stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 1, height: 12)
                    Text("\(TimeBreakdownView.number(backupWait)) s: speech backup asked")
                }
            }
            // Only when there's one to explain: most windows have none.
            if errors {
                HStack(spacing: 6) {
                    ErrorDot()
                    Text("Error")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func swatch(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }

    private func row(_ row: RecentLatency.Row) -> some View {
        let wait = row.wait
        let severity = RecentLatency.Severity(wait)
        let time = dates.string(row.date, .dateTime.hour().minute())
        return HStack(spacing: 10) {
            Text(time).frame(width: 64, alignment: .leading)
            bar(row)
            Text(TimeBreakdownView.number(wait) + " s")
                .fontWeight(.bold)
                .foregroundStyle(Self.color(severity))
                .frame(width: 52, alignment: .trailing)
            // The rest (spoke, models, backup, the error itself) is in the hover card.
            Group { if row.errors != nil { ErrorDot().accessibilityLabel("error") } else { Color.clear } }
                .frame(width: Self.dotSlot)
        }
        .font(.callout.monospacedDigit())
        .frame(height: 26)
        .padding(.horizontal, 6)
        .background(severity == .verySlow ? Color.red.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, -6)
        .contentShape(Rectangle())  // the whole line hovers, gaps included
        .modifier(HoverCard { LineCard(row: row, time: time) })
        .accessibilityElement(children: .combine)
        .accessibilityHint(row.details)  // after combining: once for the line, not once per cell
        .accessibilityIdentifier("recent.row")
    }

    /// Room after the wait for a line's red dot, kept on every line so the waits line up.
    static let dotSlot: CGFloat = 8

    private func bar(_ row: RecentLatency.Row) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let transcribing = min(row.transcribing, Self.scale)
            let polishing = min(row.polishing ?? 0, Self.scale - transcribing)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.1))
                HStack(spacing: 2) {
                    segment(Self.transcribing, width: width * transcribing / Self.scale, byBackup: row.transcribedByBackup)
                    if polishing > 0 {
                        segment(Self.polishing, width: width * polishing / Self.scale, byBackup: row.polishedByBackup)
                    }
                }
                if let backupWait, backupWait < Self.scale {
                    DashedLine()
                        .stroke(Color.primary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: 1)
                        .offset(x: width * backupWait / Self.scale)
                }
            }
        }
        .frame(height: 12)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func segment(_ color: Color, width: CGFloat, byBackup: Bool) -> some View {
        Rectangle().fill(color)
            .overlay { if byBackup { BackupStripes() } }
            .frame(width: max(width, 3))
            .clipped()
    }

    // MARK: Models

    private func models(_ models: [RecentLatency.ModelStats]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Models").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Model")
                    Text("Answered")
                    Text("Typical").gridColumnAlignment(.trailing)
                    Text("Slowest").gridColumnAlignment(.trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider()
                ForEach(models) { model in
                    GridRow {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(model.phase == .speech ? Self.transcribing : Self.polishing).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ModelAnswer.displayName(model.model)).fontWeight(.semibold)
                                Text("\(model.phase.rawValue) · \(model.isBackup ? "backup" : "main")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("recent.model")  // on one cell: a GridRow's modifiers go to each
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(model.answeredLabel)
                                if let failed = model.failedLabel { Text("· " + failed).foregroundStyle(.red) }
                            }
                            .font(.callout)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.1))
                                    Capsule().fill(model.phase == .speech ? Self.transcribing : Self.polishing)
                                        .frame(width: geo.size.width * CGFloat(model.answered) / CGFloat(max(model.asked, 1)))
                                }
                            }
                            .frame(width: 150, height: 5)
                        }
                        Text(model.typical.map { TimeBreakdownView.number($0) + " s" } ?? "–").fontWeight(.bold)
                        Text(model.slowest.map { TimeBreakdownView.number($0) + " s" } ?? "–").fontWeight(.bold)
                            .foregroundStyle(Self.color(RecentLatency.Severity(model.slowest ?? 0)))
                    }
                    .font(.callout.monospacedDigit())
                }
            }
            Text("When the main model hasn't answered in time, the backup is asked too and the first answer is used. Typical is the middle value of the answers each model gave.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileBackground()
    }

}

/// Shows `card` in a popover while the pointer rests on the view: after a moment, so sweeping
/// across the lines doesn't flash a card for each; gone as soon as the pointer leaves.
private struct HoverCard<Card: View>: ViewModifier {
    @ViewBuilder let card: () -> Card
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                guard inside else { shown = false; return }
                pending = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled { shown = true }
                }
            }
            .popover(isPresented: $shown, attachmentAnchor: .point(.trailing), arrowEdge: .trailing) { card() }
    }
}

/// A line's details: when, how long you spoke, each part of the wait with its model and what the
/// backup did, and any error. The line itself shows only the bar and the wait.
struct LineCard: View {
    let row: RecentLatency.Row
    let time: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(time).font(.headline)
                Spacer()
                Text("spoke \(row.spoke)").foregroundStyle(.secondary)
            }
            ForEach(row.parts, id: \.phase) { part in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(part.phase == .speech ? RecentLatencyView.transcribing : RecentLatencyView.polishing)
                            .frame(width: 8, height: 8)
                        Text(part.title)
                        Spacer()
                        Text(RecentLatency.Row.seconds(part.seconds)).fontWeight(.semibold)
                    }
                    Group {
                        if let model = part.model { Text(model).foregroundStyle(.secondary) }
                        if let note = part.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(.leading, 16)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Wait").fontWeight(.semibold)
                Text(row.noText ? "nothing was typed" : "stop to text").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(RecentLatency.Row.seconds(row.wait)).fontWeight(.bold)
                    .foregroundStyle(RecentLatencyView.color(RecentLatency.Severity(row.wait)))
            }
            if let errors = row.errors {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(errors.components(separatedBy: "\n").filter { $0 != "Nothing was typed." }, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            ErrorDot()
                            Text(line).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .font(.callout.monospacedDigit())
        .padding(14)
        .frame(width: 360, alignment: .leading)
    }
}

/// A dictation with a failed request (`RecentLatency.Row.errors`): small, so a clean window stays clean.
private struct ErrorDot: View {
    var body: some View { Circle().fill(Color.red).frame(width: 6, height: 6) }
}

/// Diagonal stripes over a bar segment the backup model answered.
private struct BackupStripes: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 5
            }
            context.stroke(path, with: .color(.black.opacity(0.4)), lineWidth: 1.5)
        }
    }
}

/// A vertical line, stroked dashed: where the speech backup is asked.
private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.minX, y: rect.minY)); $0.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)) }
    }
}
