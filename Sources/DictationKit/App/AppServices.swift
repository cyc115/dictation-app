import Foundation

/// What the app's features share: your settings, History, Insights, kept recordings, learned
/// prompts, vocabulary, the edit watcher, commands and Read Aloud, one of each. `live()` makes the real ones once, at launch; everything else
/// is handed what it needs from here, so nothing reaches for a global. Tests make their own with
/// temporary files and defaults (`makeServices` in TestSupport), so they can't touch yours.
final class AppServices {
    let settings: AppSettings
    let history: HistoryStore
    let insights: Insights
    let archive: RecordingArchive
    let commands: CommandMode
    /// Corrections' suggested text, from a cloud model with your API key, on a cloud setup only.
    let suggester: CorrectionSuggester
    /// Corrections' Learn tile.
    let learn: LearnController
    /// App updates from GitHub Releases: the menu and Settings › Updates.
    let updates: Updates
    /// Your terms: applied to every dictation, told to polish, used by Learn.
    let vocabulary: VocabularyStore
    /// The idle pass that learns vocabulary from your corrections, and asks the judge about them
    /// (`judge`: the real one only in `live()`, so no test can reach a model).
    let intake: VocabularyIntake
    /// *Learn from my edits*: captures how you edit a dictation after it's pasted.
    let editWatcher: EditWatcher
    /// "read this" and "replay last reading", and the readings they keep (`readAloud.store`).
    let readAloud: ReadAloud
    /// Whether the internet is there: modes that need it fall back to Offline without it.
    let network: NetworkWatch
    /// The usage log (`UsageLog`): settings changes, dictations, commands and fixes, no text. The
    /// real file only in `live()`; tests get the off one unless they pass theirs.
    let usage: UsageLog

    init(settings: AppSettings, history: HistoryStore, insights: Insights, archive: RecordingArchive,
         commands: CommandMode, vocabulary: VocabularyStore, editStats: EditWatchStats, readAloud: ReadAloud,
         updates: Updates = Updates(backend: nil), network: NetworkPathSource = FixedNetworkPath(),
         general: [GeneralCase] = GeneralCase.app ?? [], usage: UsageLog = .off,
         judge: @escaping (AppSettings) -> FixJudgeBackend? = { _ in nil },
         suggestionCloud: @escaping CorrectionSuggester.Cloud = CorrectionSuggester.cloud) {
        self.settings = settings
        self.usage = usage
        settings.usage = usage
        history.usage = usage
        self.vocabulary = vocabulary
        self.updates = updates
        self.history = history
        self.insights = insights
        self.archive = archive
        self.commands = commands
        commands.isOn = { [weak settings] in settings?.isOn($0) ?? $0.defaultOn }
        self.readAloud = readAloud
        self.network = NetworkWatch(settings: settings, source: network)
        commands.system.merge(SystemCommands.readAloud(readAloud)) { _, new in new }
        intake = VocabularyIntake(history: history, vocabulary: vocabulary, settings: settings)
        intake.judgeBackend = { [weak settings] in settings.flatMap(judge) }
        editWatcher = EditWatcher(settings: settings, history: history, stats: editStats)
        suggester = CorrectionSuggester(backend: { [weak settings] in
            settings.flatMap { s in
                s.openRouterKey.flatMap { key in
                    vocabulary.reloadIfChanged()
                    return CorrectionSuggester.backend(apiKey: key, setup: s.setup, model: s.correctionModel,
                                                       vocabulary: vocabulary.vocabulary(enabled: s.vocabularyEnabled), cloud: suggestionCloud)
                }
            }
        }, modelName: { [weak settings] in CorrectionSuggester.modelID(settings?.correctionModel ?? "") })
        // Made on the main thread, like every other user of these (launch, tests).
        learn = MainActor.assumeIsolated {
            LearnController(settings: settings, history: history, store: settings.learned, vocabulary: vocabulary, general: general)
        }
    }

    /// Yours: the files in `AppPaths`, the standard UserDefaults, secrets.json.
    static func live() -> AppServices {
        let history = HistoryStore(), settings = AppSettings(learned: LearnedPromptStore())
        let readAloud = ReadAloud.live(store: ReadingStore(), settings: settings)
        return AppServices(settings: settings, history: history, insights: Insights(),
                           archive: RecordingArchive(), commands: CommandMode(history: history), vocabulary: VocabularyStore(),
                           editStats: EditWatchStats(), readAloud: readAloud, updates: .live(), network: SystemNetworkPath(),
                           usage: .live(), judge: { FixJudge.backend(settings: $0) })
    }
}
