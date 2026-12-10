import SwiftUI

/// Settings › History & recordings: how long History is kept, and kept recordings (with their
/// folder). Home always shows the detailed waits (`RecentLatencyView`).
struct HistorySection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var history: HistoryStore
    let archive: RecordingArchive

    var body: some View {
        Section {
            SettingRow("Keep history", "Stored only on this Mac. Nothing is uploaded.") {
                Picker("Keep history", selection: $history.retention) {
                    ForEach(HistoryRetention.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow("Keep recordings", "Save each dictation's audio and what was heard on this Mac (Application Support › DictationApp › Recordings), to build a test set for comparing speech models. When off, audio is deleted once it's transcribed; cancelled dictations are never kept.") {
                HStack(spacing: 10) {
                    if settings.keepRecordings {
                        Button("Show in Finder") { archive.showInFinder() }
                            .accessibilityIdentifier("settings.recordingsFolder")
                    }
                    Toggle("Keep recordings", isOn: $settings.keepRecordings)
                        .accessibilityIdentifier("settings.keepRecordings")
                }
                .accessibilityElement(children: .contain)  // the switch and the button keep their own ids
            }
        } header: {
            Label("History & recordings", systemImage: "internaldrive")
        }
    }
}
