import AppKit
import XCTest
@testable import DictationKit

/// `ReadAloud` itself, with every part faked (`makeReadAloud`): the command, the pipeline, the pill,
/// replays, the dictation hook and relaunch's busy check. No clipboard, network, model or sound.
@MainActor
final class ReadAloudControllerTests: XCTestCase {
    private let threeChunks = (1...3).map { n in
        Array(repeating: "Paragraph \(n) has a sentence of about forty characters.", count: 8).joined(separator: " ")
    }.joined(separator: "\n\n")

    /// Waits for `done` (awaited, so the main actor runs the reading meanwhile); fails after 5 s.
    private func until(file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "timed out", file: file, line: line)
    }

    /// Saved chunks are decoded off the main thread: give them a moment to land.
    /// Saved chunks are decoded off the main thread: waits until the chunk playing has its audio
    /// (or the reading is done), not a fixed time.
    private func settle(_ fakes: ReadAloudFakes, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        func ready() -> Bool {
            let player = fakes.readAloud.player
            return fakes.readAloud.state?.phase == .done || player.isLoaded(player.chunk)
        }
        while !ready(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(5))  // the events it sends, handled
        XCTAssertTrue(ready(), "the chunk playing was never decoded", file: file, line: line)
    }

    /// Plays everything, waiting for each chunk's audio as it's decoded, to the end.
    private func playToEnd(_ fakes: ReadAloudFakes, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while fakes.readAloud.state?.phase != .done, Date() < end {
            fakes.output.finishAll()
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(fakes.readAloud.state?.phase, .done, "didn't reach the end", file: file, line: line)
    }

    /// Every chunk generated (or the reading stopped early). Awaited, not spun: generation runs on
    /// the main actor, which a spinning run loop inside this test would keep it off.
    private func waitForGeneration(_ fakes: ReadAloudFakes, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        func done() -> Bool {
            guard let reading = fakes.store.last else { return false }
            return reading.ready == reading.chunks.count || reading.stoppedEarly
        }
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), "generation timed out", file: file, line: line)
    }

    func testReadThisReadsTheSelectionAndSavesIt() async throws {
        let lines = CloudLogTests.Lines()
        let fakes = makeReadAloud(self, selection: .text(threeChunks), log: lines.log)
        fakes.cleaner.transform = { "Cleaned: " + $0 }
        var idle = 0
        fakes.readAloud.onIdle = { idle += 1 }
        let result = await fakes.readAloud.readSelection()
        XCTAssertEqual(result, CommandResult(ok: true, message: "Reading"))
        XCTAssertTrue(fakes.readAloud.isBusy)
        XCTAssertTrue(fakes.readAloud.pill.isVisible)
        await waitForGeneration(fakes)
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertEqual(reading.app, "Notes")
        XCTAssertEqual(reading.selection, threeChunks)
        XCTAssertEqual(reading.model, ReadAloudConfig.english.model)
        XCTAssertEqual(reading.cleaned, reading.chunks.map { "Cleaned: " + $0 })
        XCTAssertEqual(fakes.voice.spoken, reading.cleaned, "the voice reads the cleaned text")
        XCTAssertEqual(reading.generationIDs, Array(repeating: "gen-test", count: reading.chunks.count))
        for chunk in reading.chunks.indices {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fakes.store.audioURL(reading.id, chunk: chunk).path))
            XCTAssertGreaterThan(reading.durations[chunk], ReadAloud.minimumSeconds(reading.cleaned[chunk]))
        }
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        await playToEnd(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .done)
        XCTAssertEqual(fakes.readAloud.pill.view.caption.stringValue, "Done · \(reading.chunks.count) of \(reading.chunks.count)")
        XCTAssertTrue(fakes.readAloud.pill.isVisible, "no finish message: the pill stays")
        XCTAssertFalse(fakes.readAloud.isBusy)
        XCTAssertEqual(idle, 1, "a waiting relaunch may go ahead")
        fakes.readAloud.close()
        XCTAssertFalse(fakes.readAloud.pill.isVisible)
        XCTAssertNil(fakes.readAloud.state)
        XCTAssertFalse(lines.all.contains { $0.text.contains("Paragraph") }, "never the text")
    }

    func testWhatYouSeeWhenItCantRead() async {
        let noKey = await makeReadAloud(self, key: nil, selection: .text("Hello there.")).readAloud.readSelection()
        XCTAssertEqual(noKey, CommandResult(ok: false, message: "Add your OpenRouter key in Settings to read aloud"))
        let nothing = await makeReadAloud(self, selection: .empty).readAloud.readSelection()
        XCTAssertEqual(nothing, CommandResult(ok: false, message: "Select some text first"))
        let noAX = await makeReadAloud(self, selection: .noAccessibility).readAloud.readSelection()
        XCTAssertEqual(noAX, CommandResult(ok: false, message: "Needs Accessibility permission to read the selection"))
    }

    func testTheFirstVoiceCallFailingClosesThePillAndKeepsNothing() async {
        let voice = FakeVoice { _, _ in .failure(VoiceError(message: "HTTP 502")) }
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        let result = await fakes.readAloud.readSelection()
        XCTAssertEqual(result.ok, false)
        XCTAssertEqual(result.message, "Couldn't reach the voice")
        XCTAssertEqual(result.details, "speechify/simba-3.5 (beatrice_32): HTTP 502", "for errors.log")
        XCTAssertEqual(voice.spoken.count, 1, "the first isn't asked again: you see why at once")
        XCTAssertFalse(fakes.readAloud.pill.isVisible)
        XCTAssertNil(fakes.readAloud.state)
        XCTAssertEqual(fakes.store.readings, [])
    }

    func testALaterChunkIsAskedAgainOnceThenTheReadingStopsEarly() async throws {
        let voice = FakeVoice { call, text in
            call == 0 ? .success(FakeVoice.audio(seconds: Double(text.count) / 12)) : .failure(VoiceError(message: "timed out"))
        }
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertTrue(reading.stoppedEarly)
        XCTAssertEqual(reading.ready, 1)
        XCTAssertEqual(voice.spoken.count, 3, "chunk 2 asked twice")
        await playToEnd(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .done)
        XCTAssertEqual(fakes.readAloud.pill.view.caption.stringValue, "Stopped early · 1 of \(reading.chunks.count)")
    }

    /// Usually playback has caught up and is waiting on the chunk that fails (a timeout is 30 s, twice).
    func testAReadingThatStopsWhilePlaybackWaitsEndsAtTheLastChunkRead() async throws {
        let voice = FakeVoice { call, text in
            call == 0 ? .success(FakeVoice.audio(seconds: Double(text.count) / 12)) : .failure(VoiceError(message: "timed out"))
        }
        voice.delayFor = { $0 == 0 ? 0 : 0.5 }
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        _ = await fakes.readAloud.readSelection()
        try await until { fakes.store.last?.ready == 1 }  // chunk 1 saved; chunk 2 failing slowly
        fakes.output.finishAll()
        XCTAssertEqual(fakes.readAloud.state?.phase, .buffering, "waiting on chunk 2")
        XCTAssertEqual(fakes.readAloud.state?.chunk, 1)
        await waitForGeneration(fakes)
        let count = try XCTUnwrap(fakes.store.last?.chunks.count)
        XCTAssertEqual(fakes.readAloud.state?.phase, .done)
        XCTAssertEqual(fakes.readAloud.pill.view.caption.stringValue, "Stopped early · 1 of \(count)")
        XCTAssertEqual(fakes.readAloud.pill.view.look?.progress ?? 0, 1 / CGFloat(count), accuracy: 0.001)
        fakes.readAloud.back()
        await settle(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing, "⏮ at a stopped-early end: the last chunk read")
        XCTAssertEqual(fakes.readAloud.state?.chunk, 0)
    }

    /// A stream that breaks after the first audio played: what came stays, and the reading ends there.
    func testAFirstChunkThatBreaksOffPartWayIsKept() async throws {
        let voice = FakeVoice { _, _ in .success(Array(FakeVoice.audio(seconds: 1).prefix(3))) }  // the format, then 0.4 s
        voice.breakAfter = { _ in VoiceError(message: "connection lost") }
        let fakes = makeReadAloud(self, selection: .text("A short paragraph to read. And another sentence."), voice: voice)
        let result = await fakes.readAloud.readSelection()
        XCTAssertEqual(result.message, "Reading")
        await waitForGeneration(fakes)
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertTrue(reading.stoppedEarly)
        XCTAssertEqual(reading.ready, 1)
        XCTAssertEqual(reading.durations.first ?? 0, 0.4, accuracy: 0.01)
        XCTAssertEqual(voice.spoken.count, 1, "not asked again: some of it already played")
        await playToEnd(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .done)
        XCTAssertTrue(fakes.readAloud.pill.isVisible)
    }

    func testALaterChunkThatWorksTheSecondTimeCarriesOn() async throws {
        let voice = FakeVoice { call, text in
            call == 1 ? .failure(VoiceError(message: "HTTP 500")) : .success(FakeVoice.audio(seconds: Double(text.count) / 12))
        }
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertFalse(reading.stoppedEarly)
        XCTAssertEqual(reading.ready, reading.chunks.count)
    }

    func testImplausiblyShortWholeChunkAudioIsAskedForAgain() async throws {
        let lines = CloudLogTests.Lines()
        // Gemini: whole chunks. The first answer skips most of it.
        let voice = FakeVoice(ReadAloudConfig.chinese) { call, text in
            .success(FakeVoice.audio(seconds: call == 0 ? 0.4 : Double(text.count) / 4))
        }
        let fakes = makeReadAloud(self, selection: .text("今天的天气非常好，我们一起去公园散步吧。"), voice: voice, log: lines.log)
        let result = await fakes.readAloud.readSelection()
        XCTAssertTrue(result.ok)
        await waitForGeneration(fakes)
        XCTAssertEqual(voice.spoken.count, 2)
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertEqual(reading.model, ReadAloudConfig.chinese.model)
        XCTAssertGreaterThan(reading.durations[0], 4)
        XCTAssertEqual(lines.at(.notice).count, 1)
        XCTAssertTrue(lines.at(.notice)[0].hasSuffix("; asking again"), lines.at(.notice)[0])
    }

    func testControlsPauseSkipAndGoBack() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        var idle = 0
        fakes.readAloud.onIdle = { idle += 1 }
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        let readAloud = fakes.readAloud
        readAloud.toggle()
        XCTAssertEqual(readAloud.state?.phase, .paused)
        XCTAssertFalse(readAloud.isBusy, "paused: a new build may relaunch")
        XCTAssertEqual(idle, 1)
        readAloud.toggle()
        XCTAssertEqual(readAloud.state?.phase, .playing)
        XCTAssertTrue(readAloud.isBusy)
        readAloud.next()
        XCTAssertEqual(readAloud.state?.chunk, 1)
        readAloud.back()
        await settle(fakes)
        XCTAssertEqual(readAloud.state?.chunk, 0, "under 2 s in: the one before")
        let last = try XCTUnwrap(readAloud.state?.count) - 1
        while (readAloud.state?.chunk ?? last) < last { readAloud.next() }
        await settle(fakes)
        XCTAssertEqual(readAloud.state?.phase, .playing)
        readAloud.next()
        XCTAssertEqual(readAloud.state?.phase, .done, "⏭ on the last: the end")
        readAloud.back()
        await settle(fakes)
        XCTAssertEqual(readAloud.state?.phase, .playing, "⏮ at the end: the last again")
        XCTAssertEqual(readAloud.state?.chunk, last)
    }

    func testADictationPausesAnOpenReading() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        _ = await fakes.readAloud.readSelection()
        XCTAssertTrue(fakes.readAloud.isBusy)
        fakes.readAloud.dictationStarted()
        XCTAssertEqual(fakes.readAloud.state?.phase, .paused)
        XCTAssertTrue(fakes.readAloud.pill.isVisible, "the pill stays, paused")
        XCTAssertFalse(fakes.readAloud.isBusy)
        fakes.readAloud.dictationStarted()
        XCTAssertEqual(fakes.readAloud.state?.phase, .paused, "nothing when nothing's playing")
    }

    func testReplayPlaysTheSavedAudioWithoutTheVoice() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        XCTAssertEqual(fakes.readAloud.replay(), CommandResult(ok: false, message: "No reading saved in the last 7 days"))
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        fakes.readAloud.close()
        let asked = fakes.voice.spoken.count
        let result = fakes.readAloud.replay()
        await settle(fakes)
        XCTAssertEqual(result, CommandResult(ok: true, message: "Replaying"))
        XCTAssertEqual(fakes.voice.spoken.count, asked, "never the API")
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        XCTAssertGreaterThan(fakes.output.scheduled.count, 0)
        XCTAssertTrue(fakes.readAloud.pill.isVisible)
        await playToEnd(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .done)
        fakes.readAloud.toggle()
        await settle(fakes)  // chunk 1 was let go at the end; read back from its file
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing, "⏯ at the end: again from the start")
        XCTAssertEqual(fakes.readAloud.state?.chunk, 0)
    }

    /// A replay starts once its first chunk is decoded; the rest are decoded as it gets near them, and only the
    /// chunk playing and the next one are kept in memory.
    /// Audio that couldn't be saved (here, a readings folder that can't be made) stays in memory and
    /// plays; it isn't let go of and read back as nothing.
    func testAChunkThatCouldntBeSavedStaysInMemory() async throws {
        let blocker = makeTempURL(self, "not-a-folder")
        try Data().write(to: blocker)
        let store = ReadingStore(directory: blocker.appendingPathComponent("Readings"))
        let lines = CloudLogTests.Lines()
        let fakes = makeReadAloud(self, selection: .text(threeChunks), store: store, log: lines.log)
        _ = await fakes.readAloud.readSelection()
        // Nothing reaches disk, so the store's list can't show it: watch the open reading instead.
        let end = Date().addingTimeInterval(5)
        func done() -> Bool { fakes.readAloud.reading.map { $0.ready == $0.chunks.count } ?? false }
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
        let player = fakes.readAloud.player
        XCTAssertEqual((0..<player.count).filter(player.isLoaded).count, player.count, "none let go of")
        XCTAssertFalse(lines.at(.error).isEmpty)
        await playToEnd(fakes)
    }

    func testReplayDecodesAChunkAheadAndKeepsOnlyTwo() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        fakes.readAloud.close()
        let count = try XCTUnwrap(fakes.store.last?.ready)
        XCTAssertGreaterThanOrEqual(count, 4)
        var asked: [Int] = []
        var held: [Int: CheckedContinuation<Void, Never>] = [:]
        fakes.readAloud.decode = { store, id, chunk in
            asked.append(chunk)
            if chunk > 0 { await withCheckedContinuation { held[chunk] = $0 } }  // later chunks wait until let go
            return store.audio(id, chunk: chunk)
        }
        XCTAssertEqual(fakes.readAloud.replay().message, "Replaying")
        await settle(fakes)
        XCTAssertEqual(asked, [0, 1], "the chunk playing and one ahead, nothing more")
        XCTAssertGreaterThan(fakes.output.scheduled.count, 0, "playing before chunk 2 is decoded")
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        fakes.output.finishAll()
        XCTAssertEqual(fakes.readAloud.state?.phase, .buffering, "caught up with the decoding")
        XCTAssertEqual(fakes.readAloud.state?.chunk, 1)
        held.removeValue(forKey: 1)?.resume()
        await settle(fakes)
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        XCTAssertEqual(asked, [0, 1, 2])
        let player = fakes.readAloud.player
        XCTAssertEqual((0..<player.count).filter(player.isLoaded), [1], "the first let go of (0-based: 0); 2 still decoding")
        held.removeValue(forKey: 2)?.resume()
        let end = Date().addingTimeInterval(5)
        while !player.isLoaded(2), Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual((0..<player.count).filter(player.isLoaded), [1, 2])
        for (_, wait) in held { wait.resume() }
    }

    func testANewReadingReplacesTheOpenOne() async throws {
        let voice = FakeVoice()
        voice.delayFor = { $0 == 0 ? 0 : 5 }  // the second chunk never comes before the replacement
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        _ = await fakes.readAloud.readSelection()
        let first = try XCTUnwrap(fakes.readAloud.reading?.id)
        let end = Date().addingTimeInterval(5)
        while fakes.store.reading(first)?.ready != 1, Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(fakes.store.reading(first)?.ready, 1, "its first chunk saved, the second on the way")
        voice.delayFor = nil
        _ = await fakes.readAloud.start(selection: "Something else to read.", app: nil)
        XCTAssertNotEqual(fakes.readAloud.reading?.id, first)
        try await Task.sleep(for: .milliseconds(100))
        let old = try XCTUnwrap(fakes.store.reading(first))
        XCTAssertLessThan(old.ready, old.chunks.count, "its generation stopped; what was saved stays")
    }

    func testReplayWithoutAnIdSkipsAReadingClosedBeforeAnyAudio() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        let good = try XCTUnwrap(fakes.store.last)
        fakes.readAloud.close()
        var empty = Reading(id: UUID(), date: Date().addingTimeInterval(60), selection: "x", chunks: ["x"], model: "m", voice: "v")
        empty.cleaned = []
        fakes.store.save(empty)  // newer, no audio
        XCTAssertEqual(fakes.readAloud.replay().message, "Replaying")
        XCTAssertEqual(fakes.readAloud.reading?.id, good.id)
        XCTAssertFalse(fakes.readAloud.replay(UUID()).ok, "a reading that's gone isn't swapped for another")
    }

    func testClosingBeforeAnyAudioKeepsNothing() async throws {
        let voice = FakeVoice()
        voice.delay = 5
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        let reading = Task { await fakes.readAloud.readSelection() }
        try await until { fakes.store.readings.count == 1 }
        fakes.readAloud.close()
        let result = await reading.value
        XCTAssertEqual(result.message, "Stopped reading")
        XCTAssertEqual(fakes.store.readings, [])
    }

    func testDeletingTheOpenReadingClosesItSoItIsntSavedBack() async throws {
        let voice = FakeVoice()
        voice.delayFor = { $0 == 0 ? 0 : 0.2 }
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voice: voice)
        _ = await fakes.readAloud.readSelection()
        let id = try XCTUnwrap(fakes.readAloud.reading?.id)
        fakes.readAloud.delete(id)
        XCTAssertNil(fakes.readAloud.state)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(fakes.store.reading(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakes.store.folder(id).path))
    }

    /// The speed you chose last is where every reading (and replay) starts; the chip moves it at once.
    func testAReadingStartsAtTheSavedSpeed() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks))
        fakes.speed.value = 1.5
        _ = await fakes.readAloud.readSelection()
        XCTAssertEqual(fakes.output.rate, 1.5)
        XCTAssertEqual(fakes.readAloud.state?.speed, 1.5)
        XCTAssertEqual(fakes.readAloud.pill.view.speedChip.text, "1.5×")
        fakes.readAloud.nextSpeed()
        XCTAssertEqual(fakes.output.rate, 1.7, "at once, on the audio playing")
        XCTAssertEqual(fakes.speed.value, 1.7, "saved")
        await waitForGeneration(fakes)
        fakes.readAloud.close()
        fakes.output.rate = 1
        XCTAssertEqual(fakes.readAloud.replay().message, "Replaying")
        XCTAssertEqual(fakes.output.rate, 1.7, "replays too")
        XCTAssertEqual(fakes.readAloud.pill.view.speedChip.text, "1.7×")
    }

    /// Each chunk's cleanup cost comes from usage, its voice cost from the lookup, saved as they land.
    func testEachChunksCostIsSaved() async throws {
        let fakes = makeReadAloud(self, selection: .text(threeChunks), voiceCost: { key, id in
            XCTAssertEqual(key, "test-key")
            XCTAssertEqual(id, "gen-test")
            return 0.002
        })
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        try await until { fakes.store.last.map { !$0.cost.pending } ?? false }
        let reading = try XCTUnwrap(fakes.store.last)
        let count = Double(reading.chunks.count)
        XCTAssertEqual(reading.cleanupCost?.compactMap { $0 }, Array(repeating: 0.0001, count: reading.chunks.count))
        XCTAssertEqual(reading.estimated, Array(repeating: false, count: reading.chunks.count))
        XCTAssertEqual(reading.cost.total, count * 0.0021, accuracy: 1e-9)
        XCTAssertEqual(reading.cost.label, String(format: "$%.4f", count * 0.0021))
        fakes.readAloud.close()
        _ = fakes.readAloud.replay()
        XCTAssertEqual(fakes.store.last?.cost, reading.cost, "a replay calls nothing and adds nothing")
    }

    /// Gemini answered too short and was asked again: both calls are paid for, so both are looked up.
    func testATooShortAnswerAskedAgainCountsBothCalls() async throws {
        let voice = FakeVoice(ReadAloudConfig.chinese) { call, text in
            var parts = FakeVoice.audio(seconds: call == 0 ? 0.4 : Double(text.count) / 4)
            parts[0] = .format(sampleRate: 24000, generationID: "gen-\(call)")
            return .success(parts)
        }
        var asked: [String] = []
        let fakes = makeReadAloud(self, selection: .text("今天的天气非常好，我们一起去公园散步吧。"), voice: voice,
                                  voiceCost: { _, id in asked.append(id); return id == "gen-0" ? 0.001 : 0.002 })
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        try await until { fakes.store.last.map { !$0.cost.pending } ?? false }
        XCTAssertEqual(asked, ["gen-0", "gen-1"])
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertEqual(reading.voiceCost?.first ?? nil, 0.003)
        XCTAssertEqual(reading.generationIDs, ["gen-1"], "the answer read")
    }

    func testAVoiceCostOpenRouterNeverGivesIsEstimated() async throws {
        let fakes = makeReadAloud(self, selection: .text("A short paragraph to read. And another sentence."), voiceCost: { _, _ in nil })
        _ = await fakes.readAloud.readSelection()
        await waitForGeneration(fakes)
        try await until { fakes.store.last.map { !$0.cost.pending } ?? false }
        let reading = try XCTUnwrap(fakes.store.last)
        XCTAssertEqual(reading.estimated, [true])
        XCTAssertTrue(reading.cost.label.hasPrefix("~$"))
    }

    func testTheCommandsRunThroughCommandMode() async throws {
        let fakes = makeReadAloud(self, selection: .text("Read me, please."))
        let services = makeServices(self, readAloud: fakes.readAloud)
        let read = try XCTUnwrap(services.commands.system[Command.readAloud.name])
        let result = await read(nil, "read this")
        XCTAssertEqual(result.message, "Reading")
        await waitForGeneration(fakes)
        let replay = try XCTUnwrap(services.commands.system[Command.replayReading.name])
        let again = await replay(nil, "replay last reading")
        XCTAssertEqual(again.message, "Replaying")
    }
}
