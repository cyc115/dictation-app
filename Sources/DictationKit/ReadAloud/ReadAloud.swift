import AppKit
import AVFoundation

extension CloudLog {
    /// Read Aloud's selection, cleanup and voice calls: `log show … category == "readaloud"`.
    static let readAloud = system("readaloud")
}

/// Read Aloud: "read this" reads the front app's selection aloud, "replay last reading" plays a saved one.
///
///     selection → ReadingChunker → for each chunk, in order, ahead of playback:
///         SpeechCleaner → the voice (VoiceRouter) → ReadingStore (saved as it arrives) + ReaderPlayer
///     ReaderPlayer → ReaderState → ReaderLook → ReaderPill
///
/// One reading at a time: a new one replaces the open one (its generation stops; what was saved stays).
/// The pill closes only on ✕. A dictation starting pauses it (`dictationStarted`), since the output is
/// muted then anyway.
@MainActor
final class ReadAloud {
    /// What it's made of, so each piece can be swapped (tests fake every one of them: no clipboard,
    /// no network, no sound).
    struct Parts {
        var selection: () async -> SelectionReader.Outcome
        var apiKey: () -> String?
        /// The front app's name, saved with the reading.
        var frontApp: () -> String?
        var voice: (ReadAloudConfig.Voice, String) -> ReadAloudVoice
        var cleaner: (String) -> SpeechCleaning
        var output: ReaderOutput
        /// The saved speed (`AppSettings.readAloudSpeed`), and saving a new one.
        var speed: () -> Double = { 1 }
        var setSpeed: (Double) -> Void = { _ in }
        /// (API key, generation id) → what that voice call cost, nil when OpenRouter never says (`GenerationCost`).
        var voiceCost: (String, String) async -> Double? = { _, _ in nil }
    }

    nonisolated(unsafe) let store: ReadingStore
    nonisolated(unsafe) let player: ReaderPlayer
    private(set) lazy var pill = ReaderPill(onClose: { [weak self] in self?.close() }, onBack: { [weak self] in self?.back() },
                                            onToggle: { [weak self] in self?.toggle() }, onNext: { [weak self] in self?.next() },
                                            onSpeed: { [weak self] in self?.nextSpeed() })
    private nonisolated(unsafe) let parts: Parts
    private let log: CloudLog
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Playback paused, ended or closed: a relaunch waiting for a new build may go ahead (`AppDelegate`).
    var onIdle: () -> Void = {}
    /// A saved chunk's audio, decoded off the main thread (tests hold it back to see what waits for it).
    var decode: (ReadingStore, UUID, Int) async -> [AVAudioPCMBuffer] = { store, id, chunk in
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: store.audio(id, chunk: chunk)) }
        }
    }

    /// The pill's state; nil when there's no pill.
    private(set) var state: ReaderState?
    /// The reading open in the pill.
    private(set) var reading: Reading?
    private var generation: Task<Void, Never>?
    /// The "read this" command waiting for the first audio (or the first failure).
    private var starting: CheckedContinuation<CommandResult, Never>?
    private var timer: Timer?
    /// Saved chunks being decoded, and a count bumped for each new reading so a decode for the last
    /// one is dropped.
    private var decoding: Set<Int> = []
    private var opened = 0
    /// Chunks whose file didn't save (a full disk, the encoder failing): kept in memory, never read back.
    private var unsaved: Set<Int> = []

    /// Not tied to the main actor, so `AppServices` (and tests) can make it anywhere; everything else runs on main.
    nonisolated init(store: ReadingStore, parts: Parts, log: CloudLog = .readAloud) {
        self.store = store
        self.parts = parts
        self.log = log
        player = ReaderPlayer(output: parts.output)
        player.onEvent = { [weak self] event in MainActor.assumeIsolated { self?.handle(event) } }
    }

    /// The app's: the real selection, voices, cleanup and speakers.
    nonisolated static func live(store: ReadingStore, settings: AppSettings) -> ReadAloud {
        let log = CloudLog.readAloud
        return ReadAloud(store: store, parts: Parts(
            selection: { await SelectionReader(pasteboard: .general, log: log).read() },
            apiKey: { [weak settings] in settings?.openRouterKey },
            frontApp: { NSWorkspace.shared.frontmostApplication?.localizedName },
            voice: { OpenRouterVoice(voice: $0, apiKey: $1, log: log) },
            cleaner: { SpeechCleaner(apiKey: $0, log: log) },
            output: EngineOutput(),
            speed: { [weak settings] in settings?.readAloudSpeed ?? 1 }, setSpeed: { [weak settings] in settings?.readAloudSpeed = $0 },
            voiceCost: { await GenerationCost(apiKey: $0, log: log).cost(of: $1) }),
            log: log)
    }

    /// Audio is coming out (or about to): a relaunch now would cut it off. Paused or done isn't.
    var isBusy: Bool { state?.isActive ?? false }

    // MARK: Commands

    /// "read this": the selection, read aloud. Returns once its first audio is here, or why not.
    func readSelection() async -> CommandResult {
        guard let key = parts.apiKey(), !key.isEmpty else { return Self.noKey }
        switch await parts.selection() {
        case .noAccessibility: return CommandResult(ok: false, message: "Needs Accessibility permission to read the selection")
        case .empty: return CommandResult(ok: false, message: "Select some text first")
        case .text(let text): return await start(selection: text, app: parts.frontApp())
        }
    }

    static let noKey = CommandResult(ok: false, message: "Add your OpenRouter key in Settings to read aloud")

    /// Reads `selection` aloud, replacing any open reading; returns once its first audio is here (or
    /// the first voice call failed: then the pill closes and nothing is kept).
    func start(selection: String, app: String?) async -> CommandResult {
        guard let key = parts.apiKey(), !key.isEmpty else { return Self.noKey }
        let chunks = ReadingChunker.chunks(selection)
        guard !chunks.isEmpty else { return CommandResult(ok: false, message: "Select some text first") }
        replaceOpenReading()
        let voice = VoiceRouter.voice(for: selection)
        let reading = Reading(id: UUID(), date: Date(), app: app, selection: selection, chunks: chunks, model: voice.model, voice: voice.voice)
        self.reading = reading
        store.save(reading)
        player.load(count: chunks.count)
        player.play()  // plays as soon as the first audio arrives
        open(ReaderState(count: chunks.count, at: now()))
        return await withCheckedContinuation { continuation in
            starting = continuation
            generation = Task { [weak self] in await self?.generate(reading, voice: voice, apiKey: key) }
        }
    }

    /// "replay last reading" (or the tab's ▶): a saved reading from its audio, never the API. A reading
    /// stopped part-way plays what's there.
    func replay(_ id: UUID? = nil) -> CommandResult {
        // Without an id, the newest reading with audio (one closed before any came has none).
        let found = id.map { id in store.reading(id) } ?? store.readings.first { $0.ready > 0 }
        guard let saved = found, saved.ready > 0 else { return CommandResult(ok: false, message: "No reading saved in the last 7 days") }
        replaceOpenReading()
        reading = saved
        open(.replaying(count: saved.ready, at: now()))  // first, so the player's events reach it
        player.load(count: saved.ready)
        player.end(after: saved.ready)
        player.play()  // plays as soon as the first chunk is decoded
        keepInMemory(around: 0)
        return CommandResult(ok: true, message: "Replaying")
    }

    /// The tab's prune: never the reading open in the pill, whose files a replay is still reading.
    func prune() { store.prune(keeping: reading?.id) }

    /// The tab's delete: an open reading closes first, so its generation can't save it back.
    func delete(_ id: UUID) {
        if reading?.id == id { close() }
        store.delete(id)
    }

    // MARK: Controls

    /// ⏯: pause, carry on, or at the end play it again.
    func toggle() {
        guard let phase = state?.phase else { return }
        switch phase {
        case .playing, .buffering, .preparing: pause()
        case .paused, .done: resume()
        case .closed: break
        }
    }

    func pause() {
        guard state?.isActive == true else { return }
        player.pause()
        update { $0.pause() }
        onIdle()
    }

    func resume() {
        guard let phase = state?.phase, phase == .paused || phase == .done else { return }
        let time = now()
        update { $0.resume(at: time) }
        player.play()
    }

    /// ⏮: restarts the chunk if more than 2 s in, else the one before; at the end, the last again.
    func back() {
        guard let state, state.phase != .preparing, state.phase != .closed, player.playable > 0 else { return }
        play(from: min(state.backTarget(elapsed: player.time), player.playable - 1))  // a reading stopped early ends sooner
    }

    /// ⏭: the next chunk; from the last one, the end.
    func next() {
        guard let state, state.phase != .preparing, state.phase != .done, state.phase != .closed else { return }
        if let target = state.nextTarget, target < player.playable {
            play(from: target)
        } else {
            player.skipToEnd()
        }
    }

    private func play(from chunk: Int) {
        let time = now()
        if state?.phase == .paused { update { $0.resume(at: time) } }
        player.play(from: chunk)
    }

    /// The speed chip: the next step, at once, pitch kept; saved for the next reading.
    func nextSpeed() {
        let speed = ReadAloudConfig.nextSpeed(after: parts.speed())
        parts.setSpeed(speed)
        player.output.rate = Float(speed)
        update { $0.setSpeed(speed) }
    }

    /// ✕: the pill goes; any generation stops; what was saved stays (the Read Aloud tab has it).
    func close() {
        replaceOpenReading()
        onIdle()
    }

    /// A dictation started: an open reading pauses, and stays paused until you resume it.
    func dictationStarted() { pause() }

    // MARK: Generation

    /// Each chunk in order, ahead of playback: cleaned, spoken, saved as it arrives.
    private func generate(_ start: Reading, voice choice: ReadAloudConfig.Voice, apiKey: String) async {
        let voice = parts.voice(choice, apiKey), cleaner = parts.cleaner(apiKey)
        var reading = start
        for index in start.chunks.indices {
            let cleaned = await cleaner.clean(start.chunks[index]), text = cleaned.text
            guard !Task.isCancelled else { return }
            var spoken = await speak(text, chunk: index, reading: reading, voice: voice)
            if case .failed(_, let played) = spoken, index > 0, played == 0, !Task.isCancelled {
                log.notice("chunk \(index + 1) of \(start.chunks.count) failed; trying it again")
                spoken = await speak(text, chunk: index, reading: reading, voice: voice)
            }
            guard !Task.isCancelled else { return }
            switch spoken {
            case .failed(let error, let played) where played > 0:
                // A stream that broke part-way: what came has played (or will); the reading stops after it.
                log.error("chunk \(index + 1) of \(start.chunks.count) broke off after \(String(format: "%.1f", played)) s: \(error.localizedDescription)")
                reading.cleaned.append(text)
                reading.durations.append(played)
                reading.generationIDs.append("")
                reading.addCosts(cleanup: cleaned.cost, voice: reading.estimate(index), estimated: true)
                player.finishChunk(index)
                return stopEarly(after: index + 1, reading: &reading)
            case .failed(let error, _):
                return voiceFailed(error, chunk: index, reading: &reading)
            case .spoken(let seconds, let generationIDs, let saved):
                if !saved {
                    unsaved.insert(index)
                    log.error("chunk \(index + 1): its audio couldn't be saved; kept in memory, so it won't replay")
                }
                reading.cleaned.append(text)
                reading.durations.append(seconds)
                reading.generationIDs.append(generationIDs.last ?? "")
                if !generationIDs.isEmpty {
                    reading.addCosts(cleanup: cleaned.cost, voice: nil, estimated: false)
                    lookUpCost(of: reading.id, chunk: index, generationIDs: generationIDs, apiKey: apiKey)
                } else {
                    reading.addCosts(cleanup: cleaned.cost, voice: reading.estimate(index), estimated: true)
                }
                save(&reading)
                player.finishChunk(index)
                keepInMemory(around: player.chunk)  // a chunk generated well ahead goes back to disk until it's near
            }
        }
        store.prune(keeping: self.reading?.id)
    }

    private enum Spoken {
        /// `saved`: its file has every frame, so it can be let go of and read back.
        /// `generationIDs`: every call it took (a too-short answer asked again is paid for too).
        case spoken(seconds: TimeInterval, generationIDs: [String], saved: Bool)
        /// `played`: seconds of it already handed to the player (a stream that broke part-way), so it isn't asked again.
        case failed(Error, played: TimeInterval)
    }

    /// One chunk through the voice: a streaming voice's audio plays as it arrives; a whole-chunk
    /// voice's is checked first, and asked again once if it's implausibly short (Gemini once skipped a
    /// repeated passage). The audio is saved either way.
    private func speak(_ text: String, chunk: Int, reading: Reading, voice: ReadAloudVoice, retry: Bool = true) async -> Spoken {
        let streams = voice.voice.streams
        var rate = OpenRouterVoice.defaultSampleRate, generationID: String?
        var writer: ChunkWriter?, held: [AVAudioPCMBuffer] = [], frames = 0
        var saveFailed = false
        func save(_ buffer: AVAudioPCMBuffer) {
            if writer == nil { writer = try? store.writer(for: reading.id, chunk: chunk, sampleRate: rate) }
            do { try writer?.write(buffer) } catch { saveFailed = true }
            if writer == nil { saveFailed = true }
        }
        do {
            for try await part in voice.speak(text) {
                guard !Task.isCancelled else { break }
                switch part {
                case .format(let sampleRate, let id):
                    rate = sampleRate
                    generationID = id
                case .pcm(let data):
                    guard let buffer = PCM.buffer(data, sampleRate: rate) else { continue }
                    frames += Int(buffer.frameLength)
                    guard streams else { held.append(buffer); continue }
                    save(buffer)
                    player.append(buffer, chunk: chunk)
                    if chunk == 0 { firstAudioArrived() }
                }
            }
        } catch {
            writer?.close()
            return .failed(error, played: streams ? Double(frames) / rate : 0)
        }
        // Cancelled (✕, or a new reading): the player may hold another reading by now.
        guard !Task.isCancelled else { writer?.close(); return .failed(CancellationError(), played: 0) }
        let seconds = Double(frames) / rate, expected = Self.minimumSeconds(text)
        if seconds < expected {
            log.notice("chunk \(chunk + 1): \(String(format: "%.1f", seconds)) s of audio for \(text.count) chars, expected at least "
                       + String(format: "%.1f s", expected) + (!streams && retry ? "; asking again" : ""))
            if !streams, retry {
                let again = await speak(text, chunk: chunk, reading: reading, voice: voice, retry: false)
                if case .spoken(let seconds, let ids, let saved) = again {
                    return .spoken(seconds: seconds, generationIDs: [generationID].compactMap { $0 }.filter { !$0.isEmpty } + ids, saved: saved)
                }
                guard !Task.isCancelled else { return again }
            }
        }
        for buffer in held {
            save(buffer)
            player.append(buffer, chunk: chunk)
        }
        writer?.close()
        guard frames > 0 else { return .failed(VoiceError(message: "no audio"), played: 0) }
        if chunk == 0 { firstAudioArrived() }
        return .spoken(seconds: seconds, generationIDs: [generationID].compactMap { $0 }.filter { !$0.isEmpty },
                       saved: !saveFailed && writer?.frames == AVAudioFramePosition(frames))
    }

    /// Fewer seconds than this for `text` looks like a skipped passage: 1 s per 25 English / 7 Chinese chars.
    static func minimumSeconds(_ text: String) -> TimeInterval {
        let chinese = text.filter(ReadingChunker.isChinese).count
        return Double(chinese) / ReadAloudConfig.chineseCharsPerSecond + Double(text.count - chinese) / ReadAloudConfig.englishCharsPerSecond
    }

    /// The voice failed on `chunk`: on the first, the pill closes and the command says so; later,
    /// the reading ends after what was read ("Stopped early · 3 of 5"), which stays saved.
    private func voiceFailed(_ error: Error, chunk: Int, reading: inout Reading) {
        if chunk == 0 {
            let details = "\(reading.model) (\(reading.voice)): \(error.localizedDescription)"
            store.delete(reading.id)
            replaceOpenReading(result: CommandResult(ok: false, message: "Couldn't reach the voice", details: details))
            onIdle()
            return
        }
        log.error("chunk \(chunk + 1) of \(reading.chunks.count) failed again; the reading stops after \(chunk)")
        stopEarly(after: chunk, reading: &reading)
    }

    /// The reading ends after its first `count` chunks, which stay saved ("Stopped early · 3 of 5").
    private func stopEarly(after count: Int, reading: inout Reading) {
        reading.stoppedEarly = true
        save(&reading)
        update { $0.voiceStopped() }
        player.end(after: count)
    }

    /// Saves the generation's copy of `reading`, with any cost a lookup saved meanwhile.
    private func save(_ reading: inout Reading) {
        reading.takeCosts(from: store.reading(reading.id))
        store.save(reading)
        if self.reading?.id == reading.id { self.reading = reading }
    }

    /// Asks OpenRouter what chunk `chunk`'s voice call cost, in the background (never on the playback
    /// path; its record lags, so `GenerationCost` waits and retries), and saves it, or the estimate.
    /// It carries on if the pill closes; a deleted reading isn't brought back.
    private func lookUpCost(of id: UUID, chunk: Int, generationIDs: [String], apiKey: String) {
        let lookUp = parts.voiceCost
        Task { [weak self] in
            var found: [Double?] = []
            for generationID in generationIDs { found.append(await lookUp(apiKey, generationID)) }
            guard let self, var saved = self.store.reading(id) else { return }
            saved.setVoiceCost(chunk, calls: found)
            self.store.save(saved)
            if self.reading?.id == id { self.reading?.takeCosts(from: saved) }
        }
    }

    private func firstAudioArrived() {
        starting?.resume(returning: CommandResult(ok: true, message: "Reading"))
        starting = nil
    }

    // MARK: Memory

    /// Only the chunk playing and the next one are kept decoded: saved chunks outside them are let go,
    /// and the two are read back from their files (off the main thread) when they aren't in memory.
    /// A 20,000-character reading is about 20 minutes, ~115 MB as float audio; this holds two chunks.
    private func keepInMemory(around chunk: Int) {
        guard let reading else { return }
        let saved = min(reading.ready, player.count), keep = [chunk, chunk + 1]
        for index in 0..<saved where !keep.contains(index) && !unsaved.contains(index) && player.isLoaded(index) { player.release(index) }
        for index in keep where index < saved && !player.isLoaded(index) && !decoding.contains(index) {
            decoding.insert(index)
            let id = reading.id, opened = self.opened, store = self.store, decode = self.decode
            Task { [weak self] in
                let buffers = await decode(store, id, index)
                guard let self, self.opened == opened else { return }  // closed, or another reading since
                self.decoding.remove(index)
                // Playback moved on meanwhile (quick ⏭/⏮): not needed now; the next move decodes it again.
                guard index == self.player.chunk || index == self.player.chunk + 1, !self.player.isLoaded(index) else { return }
                for buffer in buffers { self.player.append(buffer, chunk: index) }
                self.player.finishChunk(index)
            }
        }
    }

    // MARK: The pill

    private func handle(_ event: ReaderEvent) {
        let time = now()
        switch event {
        case .audioStarted: update { $0.audioStarted(at: time) }
        case .chunkChanged(let chunk):
            update { $0.chunkChanged(to: chunk) }
            keepInMemory(around: chunk)
        case .bufferingStarted: update { $0.bufferingStarted(at: time) }
        case .finished:
            update { $0.finished(stoppedEarly: reading?.stoppedEarly ?? false) }
            onIdle()
        }
    }

    /// Stops the open reading, if any: the pill goes, generation stops, the player lets go of the speakers.
    private func replaceOpenReading(result: CommandResult = CommandResult(ok: true, message: "Stopped reading")) {
        generation?.cancel()
        generation = nil
        starting?.resume(returning: result)
        starting = nil
        // Closed before any audio came: nothing to replay, so nothing kept.
        if let id = reading?.id, store.reading(id)?.ready == 0 { store.delete(id) }
        opened += 1
        decoding = []
        unsaved = []
        player.close()
        state?.closed()
        state = nil
        reading = nil
        stopTimer()
        pill.hide()
    }

    private func open(_ state: ReaderState) {
        var state = state
        let speed = ReadAloudConfig.snapSpeed(parts.speed())  // the last one you chose, every reading and replay
        state.setSpeed(speed)
        player.output.rate = Float(speed)
        self.state = state
        tick()
        pill.show()
    }

    private func update(_ change: (inout ReaderState) -> Void) {
        guard var state else { return }
        change(&state)
        self.state = state
        tick()
    }

    /// How far through the reading: chunks done, plus this one's share (its length once it's all
    /// here, else guessed from its characters).
    var progress: Double {
        guard let state, state.count > 0 else { return 0 }
        let chunk = min(player.chunk, state.count - 1)
        let chars = reading.flatMap { $0.chunks.indices.contains(chunk) ? $0.chunks[chunk].count : nil } ?? 200
        let saved = reading.flatMap { $0.durations.indices.contains(chunk) ? $0.durations[chunk] : nil }
        let length = player.duration(of: chunk) ?? saved ?? max(Double(chars) / 15, 1)  // ~15 chars a second
        return (Double(chunk) + min(player.time / length, 1)) / Double(state.count)
    }

    /// Draws the look for now; keeps a frame timer running while something moves.
    func tick() {
        guard let state else { return stopTimer() }
        let time = now()
        pill.apply(state.look(at: time, level: player.level, progress: progress, reduceMotion: reduceMotion()))
        if state.isAnimating(at: time) { startTimer() } else { stopTimer() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

extension SystemCommands {
    /// read-aloud and replay-reading, calling `reader` (`AppServices` adds them to command mode's).
    static func readAloud(_ reader: ReadAloud) -> [String: Action] {
        [Command.readAloud.name: { _, _ in await reader.readSelection() },
         Command.replayReading.name: { _, _ in reader.replay() }]
    }
}
