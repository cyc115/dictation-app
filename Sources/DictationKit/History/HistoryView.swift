import AppKit
import SwiftUI

struct HistoryView: View {
    @Environment(\.dateContext) private var dates
    @ObservedObject var store: HistoryStore
    /// Opens a dictation in Corrections (after its pencil makes a correction).
    var onCorrect: (UUID) -> Void = { _ in }
    /// Prefills a new correction with a cloud model's polish (`CorrectionSuggester`) (nil: keeps what the app wrote).
    var suggester: CorrectionSuggester?
    /// What's typed in the toolbar's search field (MainView).
    var search = ""
    /// Runs a command again from its row (nil: no ↻ button).
    var commandMode: CommandMode?
    @State private var confirmClear = false
    @State var shown = Shown.dictations

    enum Shown: String, CaseIterable {
        case dictations = "Dictations", commands = "Commands"
    }

    /// The Commands list, once there are any; until then the page is just dictations.
    private var showingCommands: Bool { shown == .commands && !store.commands.isEmpty }

    /// Each list's page (`Pager`); back to the first when the search changes.
    @State private var dictationPager = Pager()
    @State private var commandPager = Pager()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if showingCommands { commands(Self.filtered(store.commands, search)) } else { dictations(Self.filtered(store.entries, search)) }
        }
        .padding(24)
        .onChange(of: search) {
            dictationPager.page = 0
            commandPager.page = 0
        }
    }

    @ViewBuilder private func dictations(_ found: [HistoryEntry]) -> some View {
        if found.isEmpty {
            empty(!store.entries.isEmpty ? "No matches."
                  : store.retention == .off ? "History is off. Turn it on in Settings › Keep history."
                  : "No dictations yet. Hold your hotkey and start talking.")
        } else {
            groupedList(found, pager: $dictationPager, by: \.date) { entry in
                HistoryRow(entry: entry, onDelete: { store.delete(entry) }, onCorrect: {
                    // A captured edit waiting for you opens as it is, for Accept or Dismiss.
                    if entry.correction == nil && !entry.isWaiting {
                        store.setCorrection(entry.text, for: entry.id)
                        suggester?.suggest(for: entry, in: store)
                    }
                    onCorrect(entry.id)
                })
            }
        }
    }

    @ViewBuilder private func commands(_ found: [CommandRun]) -> some View {
        if found.isEmpty {
            empty("No matches.")
        } else {
            groupedList(found, pager: $commandPager, by: \.date) { run in
                CommandRow(run: run, onDelete: { store.deleteCommand(run) },
                           onRunAgain: commandMode.map { mode in { Task { @MainActor in _ = await mode.again(run) } } })
            }
        }
    }

    /// The page of `items` `pager` is on, under a heading per day ("Today", "Yesterday", then the date),
    /// newest first, with the page bar under it. Grouped after paging, so a day can run onto the next page.
    @ViewBuilder private func groupedList<Item: Identifiable, Row: View>(_ items: [Item], pager: Binding<Pager>, by date: (Item) -> Date,
                                                                         @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        List {
            ForEach(Self.grouped(pager.wrappedValue.slice(items), by: date, dates), id: \.title) { group in
                Section(group.title) {
                    ForEach(group.items, content: row)
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .id(pager.wrappedValue.current(items.count))  // a new page starts at its top
        PageBar(pager: pager, total: items.count, id: "history")
    }

    private func empty(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("history.empty")
                .frame(maxWidth: .infinity)
            Spacer()
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("History").font(.largeTitle.bold())
            Spacer()
            if !store.commands.isEmpty {
                Picker("Show", selection: $shown) {
                    ForEach(Shown.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("history.list")
                Spacer()
            }
            Button("Clear All…") { confirmClear = true }
                .disabled(showingCommands ? store.commands.isEmpty : store.entries.isEmpty)
                .confirmationDialog(showingCommands ? "Delete all command history?" : Self.clearTitle(corrections: store.corrections.count),
                                    isPresented: $confirmClear) {
                    Button("Delete All", role: .destructive) { showingCommands ? store.clearCommands() : store.clear() }
                }
        }
    }

    static func clearTitle(corrections: Int) -> String {
        switch corrections {
        case 0: return "Delete all dictation history?"
        case 1: return "Delete all dictation history, including 1 correction?"
        case let n: return "Delete all dictation history, including \(n) corrections?"
        }
    }

    /// The dictations with `search` in them; all while nothing is typed.
    static func filtered(_ entries: [HistoryEntry], _ search: String) -> [HistoryEntry] {
        entries.searched(search) { $0.text }
    }

    /// The command runs whose words or label have `search` in them.
    static func filtered(_ runs: [CommandRun], _ search: String) -> [CommandRun] {
        runs.searched(search) { [$0.said, $0.label] }
    }

    /// Newest first, by day: "Today", "Yesterday", then dates.
    static func grouped<Item>(_ items: some Sequence<Item>, by date: (Item) -> Date, _ dates: DateContext) -> [(title: String, items: [Item])] {
        let calendar = dates.calendar
        var result: [(title: String, items: [Item])] = []
        for item in items {
            let day = date(item)
            let title: String
            if calendar.isDateInToday(day) { title = "Today" }
            else if calendar.isDateInYesterday(day) { title = "Yesterday" }
            else { title = dates.string(day, .dateTime.weekday(.wide).month(.abbreviated).day().year()) }
            if result.last?.title == title { result[result.count - 1].items.append(item) }
            else { result.append((title, [item])) }
        }
        return result
    }
}

struct HistoryRow: View {
    /// Where "Copy" writes; tests swap in a private pasteboard.
    static var pasteboard: NSPasteboard = .general

    let entry: HistoryEntry
    let onDelete: () -> Void
    var onCorrect: () -> Void = {}
    @Environment(\.dateContext) private var dates
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            RowTime(date: entry.date)
            Text(entry.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            RowIconButton(symbol: entry.correction == nil ? "pencil" : "pencil.circle.fill",
                          help: entry.correction == nil ? "Correct this dictation" : "Corrected — open in Corrections",
                          label: entry.correction == nil ? "Correct this dictation" : "Open correction",
                          id: "history.correct", opacity: hovering || entry.correction != nil ? 1 : 0.3, action: onCorrect)
                .foregroundStyle(entry.correction == nil ? Color.secondary : Color.accentColor)
            RowIconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy transcript",
                          id: "history.copy", opacity: hovering || copied ? 1 : 0.3, action: copy)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.row")
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { copy() }
            Button("Delete", role: .destructive, action: onDelete)
        }
    }

    private func copy() {
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(entry.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}
