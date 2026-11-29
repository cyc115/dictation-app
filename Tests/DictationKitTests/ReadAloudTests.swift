import AVFoundation
import XCTest
@testable import DictationKit

/// Read Aloud's pure pieces: chunking, the voice choice, the pill's state and look.
final class ReadAloudPiecesTests: XCTestCase {
    // MARK: ReadingChunker

    private func sentences(_ n: Int, _ sentence: String = "This sentence is about forty characters.") -> String {
        Array(repeating: sentence, count: n).joined(separator: " ")
    }

    func testEnglishParagraphsBecomeChunksWithASmallFirstOne() {
        let text = [sentences(5), sentences(8), sentences(12)].joined(separator: "\n\n")
        let chunks = ReadingChunker.chunks(text)
        XCTAssertEqual(chunks.first, sentences(2), "the first: two sentences")
        XCTAssertLessThanOrEqual(chunks[0].count, ReadAloudConfig.firstEnglishChunk)
        for chunk in chunks.dropFirst() { XCTAssertLessThanOrEqual(chunk.count, ReadAloudConfig.englishChunk.upperBound, chunk) }
        for chunk in chunks.dropFirst().dropLast() { XCTAssertGreaterThanOrEqual(chunk.count, ReadAloudConfig.englishChunk.lowerBound, chunk) }
        XCTAssertEqual(chunks.joined(separator: " ").filter(\.isLetter), text.filter(\.isLetter), "every word, once, in order")
    }

    func testAFirstSentenceTooLongForTheFirstChunkIsCutAtAWord() {
        let long = Array(repeating: "word", count: 100).joined(separator: " ") + "."
        let chunks = ReadingChunker.chunks(long)
        XCTAssertLessThanOrEqual(chunks[0].count, ReadAloudConfig.firstEnglishChunk)
        XCTAssertTrue(chunks[0].hasSuffix("word"), "at a word, not mid-word")
        XCTAssertEqual(chunks.joined(separator: " "), long)
    }

    func testOneHugeParagraphSplitsAtSentenceEnds() {
        let huge = sentences(60)  // ~2.5k chars, one line
        let chunks = ReadingChunker.chunks(huge)
        XCTAssertGreaterThan(chunks.count, 3)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, ReadAloudConfig.englishChunk.upperBound)
            XCTAssertTrue(chunk.hasSuffix("."), "ends at a sentence end: \(chunk.suffix(20))")
        }
    }

    func testManyTinyParagraphsAreJoined() {
        let text = (1...40).map { "Line number \($0) is short." }.joined(separator: "\n")
        let chunks = ReadingChunker.chunks(text)
        XCTAssertLessThan(chunks.count, 8)
        for chunk in chunks.dropFirst().dropLast() { XCTAssertGreaterThanOrEqual(chunk.count, ReadAloudConfig.englishChunk.lowerBound) }
        XCTAssertTrue(chunks[1].contains("\n"), "joined paragraphs keep their line breaks")
    }

    func testBulletsAndBlankLinesAreDropped() {
        let text = "Shopping list:\n\n- eggs and milk\n• bread\n* 2 apples\n  \n---\n"
        XCTAssertEqual(ReadingChunker.paragraphs(text), ["Shopping list:", "eggs and milk", "bread", "2 apples"])
    }

    func testChineseUsesTheChineseSizes() {
        let sentence = "今天的天气非常好，我们一起去公园散步吧。"  // 20 chars
        let text = [String(repeating: sentence, count: 3), String(repeating: sentence, count: 12)].joined(separator: "\n")
        let chunks = ReadingChunker.chunks(text)
        let limits = ReadingChunker.Limits.chinese
        XCTAssertLessThanOrEqual(limits.size(chunks[0]), Double(ReadAloudConfig.firstChineseChunk))
        XCTAssertEqual(chunks[0], sentence + " " + sentence, "two sentences first")
        for chunk in chunks { XCTAssertLessThanOrEqual(limits.size(chunk), Double(ReadAloudConfig.chineseChunk.upperBound)) }
        XCTAssertEqual(chunks.joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace })
    }

    func testMixedTextCountsChineseCharactersAsChinese() {
        let limits = ReadingChunker.Limits.chinese
        XCTAssertEqual(limits.size("中文"), 2)
        XCTAssertEqual(limits.size(String(repeating: "a", count: 650)), 180, accuracy: 0.001)
        let mixed = (1...20).map { "第\($0)段: we shipped the build cache today, 速度快了很多。" }.joined(separator: "\n")
        let chunks = ReadingChunker.chunks(mixed)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(limits.size(chunk), 180)
            XCTAssertLessThanOrEqual(chunk.filter(ReadingChunker.isChinese).count, 187, "inside what Gemini reads every word of")
        }
    }

    func testDecimalsAndAbbreviationsDontEndASentence() {
        XCTAssertEqual(ReadingChunker.sentences("Version 3.5 is out, e.g. today. It works!", limits: .english),
                       ["Version 3.5 is out, e.g. today.", "It works!"])
        XCTAssertEqual(ReadingChunker.sentences("He said “go.” Then left.", limits: .english), ["He said “go.”", "Then left."])
        XCTAssertEqual(ReadingChunker.sentences("Ask Dr. Lee and J. R. Smith about the U.S. office. Done.", limits: .english),
                       ["Ask Dr. Lee and J. R. Smith about the U.S. office.", "Done."])
    }

    func testNothingToReadIsNoChunks() {
        XCTAssertEqual(ReadingChunker.chunks(" \n- \n•\n"), [])
    }

    // MARK: VoiceRouter

    func testAnyChineseCharacterPicksTheChineseVoice() {
        XCTAssertEqual(VoiceRouter.voice(for: "Plain English, with numbers 3.5 and émigré."), ReadAloudConfig.english)
        XCTAssertEqual(VoiceRouter.voice(for: "Mostly English but one 字."), ReadAloudConfig.chinese)
        XCTAssertEqual(VoiceRouter.voice(for: "全部是中文。"), ReadAloudConfig.chinese)
        XCTAssertEqual(ReadAloudConfig.english.model, "speechify/simba-3.5")
        XCTAssertEqual(ReadAloudConfig.english.voice, "beatrice_32")
        XCTAssertEqual(ReadAloudConfig.chinese.model, "google/gemini-3.8-flash-lite-tts")
        XCTAssertEqual(ReadAloudConfig.chinese.voice, "Kore")
        XCTAssertTrue(ReadAloudConfig.english.streams)
        XCTAssertFalse(ReadAloudConfig.chinese.streams)
    }

    // MARK: Speed

    func testTheSpeedChipCyclesThroughItsStepsAndWraps() {
        var speed = 1.0, seen: [Double] = []
        for _ in ReadAloudConfig.speeds {
            speed = ReadAloudConfig.nextSpeed(after: speed)
            seen.append(speed)
        }
        XCTAssertEqual(seen, [1.1, 1.2, 1.3, 1.5, 1.7, 2, 1], "after 2× back to 1×")
        XCTAssertEqual(ReadAloudConfig.speeds.map(ReadAloudConfig.speedLabel), ["1×", "1.1×", "1.2×", "1.3×", "1.5×", "1.7×", "2×"])
        XCTAssertEqual(ReadAloudConfig.snapSpeed(1.45), 1.5)
        XCTAssertEqual(ReadAloudConfig.snapSpeed(9), 2)
        XCTAssertEqual(ReadAloudConfig.snapSpeed(.nan), 1)
        XCTAssertEqual(ReadAloudConfig.nextSpeed(after: 1.62), 2, "off-step: from its nearest (1.7)")
        XCTAssertLessThanOrEqual(SpeedChip.neededWidth, ReaderLook.speedChipWidth, "every label fits the chip's fixed width")
    }

    func testTheSpeedIsSavedAcrossLaunchesAndSnapsToAStep() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertEqual(settings.readAloudSpeed, 1, "1× until you change it")
        settings.readAloudSpeed = 1.5
        XCTAssertEqual(makeSettings(self, defaults: defaults).readAloudSpeed, 1.5, "a new launch reads it back")
        defaults.set(1.62, forKey: "readAloudSpeed")
        XCTAssertEqual(makeSettings(self, defaults: defaults).readAloudSpeed, 1.7)
    }

    // MARK: ReaderState

    func testAReadingGoesFromPreparingToPlayingToDone() {
        var state = ReaderState(count: 3, at: 0)
        XCTAssertEqual(state.phase, .preparing)
        XCTAssertTrue(state.isActive)
        XCTAssertEqual(state.look(at: 0.5, level: 0, progress: 0, reduceMotion: false).width, ReaderLook.preparingWidth)
        state.audioStarted(at: 1)
        XCTAssertEqual(state.phase, .playing)
        XCTAssertEqual(state.look(at: 1 + ReaderLook.openDuration, level: 0.5, progress: 0.1, reduceMotion: false).width, ReaderLook.width)
        XCTAssertLessThan(state.look(at: 1.1, level: 0.5, progress: 0.1, reduceMotion: false).width, ReaderLook.width, "opening out")
        XCTAssertEqual(state.look(at: 1.1, level: 0.5, progress: 0.1, reduceMotion: true).width, ReaderLook.width, "Reduce Motion: no animation")
        XCTAssertEqual(state.look(at: 2, level: 0.5, progress: 0.1, reduceMotion: false).caption, "1 of 3")
        state.chunkChanged(to: 1)
        state.bufferingStarted(at: 3)
        XCTAssertEqual(state.phase, .buffering)
        XCTAssertTrue(state.look(at: 3.2, level: 0, progress: 0.4, reduceMotion: false).sweeping)
        XCTAssertEqual(state.look(at: 3.2, level: 0, progress: 0.4, reduceMotion: false).caption, "2 of 3")
        state.audioStarted(at: 4)
        XCTAssertEqual(state.phase, .playing)
        state.chunkChanged(to: 2)
        state.finished()
        XCTAssertEqual(state.phase, .done)
        XCTAssertFalse(state.isActive, "done isn't busy: a relaunch may go ahead")
        let done = state.look(at: 9, level: 0, progress: 1, reduceMotion: false)
        XCTAssertEqual(done.caption, "Done · 3 of 3")
        XCTAssertEqual(done.toggle, .replay)
        XCTAssertFalse(done.nextEnabled)
        XCTAssertEqual(done.progress, 1)
        XCTAssertTrue(state.isOpen, "the pill stays until ✕")
        state.closed()
        XCTAssertFalse(state.isOpen)
    }

    func testPauseAndResume() {
        var state = ReaderState(count: 5, at: 0)
        state.audioStarted(at: 0)
        state.chunkChanged(to: 1)
        state.pause()
        XCTAssertEqual(state.phase, .paused)
        XCTAssertFalse(state.isActive)
        let paused = state.look(at: 5, level: 0.9, progress: 0.3, reduceMotion: false)
        XCTAssertEqual(paused.caption, "Paused · 2 of 5")
        XCTAssertEqual(paused.toggle, .play)
        XCTAssertEqual(paused.barAlphas, Array(repeating: 0.42, count: ReaderLook.barCount))
        XCTAssertEqual(paused.edgeWidth, 0.5, "the plain edge")
        state.resume(at: 6)
        XCTAssertEqual(state.phase, .playing)
        let playing = state.look(at: 6, level: 0.9, progress: 0.3, reduceMotion: false)
        XCTAssertEqual(playing.toggle, .pause)
        XCTAssertEqual(playing.edgeWidth, 1.2)
        XCTAssertEqual(playing.edgeColor, ReaderLook.violet(alpha: 0.8))
    }

    func testPausingWhilePreparingShowsThePausedPill() {
        var state = ReaderState(count: 2, at: 0)
        state.pause()
        XCTAssertEqual(state.phase, .paused)
        XCTAssertEqual(state.look(at: 0, level: 0, progress: 0, reduceMotion: false).width, ReaderLook.width)
        state.resume(at: 1)
        XCTAssertEqual(state.phase, .buffering, "still no audio: the sweep, not idle bars")
        state.audioStarted(at: 2)
        XCTAssertEqual(state.phase, .playing)
    }

    func testBackRestartsTheChunkAfterTwoSecondsElseGoesBackOne() {
        var state = ReaderState(count: 5, at: 0)
        state.audioStarted(at: 0)
        state.chunkChanged(to: 2)
        XCTAssertEqual(state.backTarget(elapsed: 2.5), 2, "restarts this one")
        XCTAssertEqual(state.backTarget(elapsed: 1.5), 1, "the one before")
        state.chunkChanged(to: 0)
        XCTAssertEqual(state.backTarget(elapsed: 0.5), 0, "the first just restarts")
        state.chunkChanged(to: 4)
        XCTAssertNil(state.nextTarget, "the last: ⏭ ends it")
        state.finished()
        XCTAssertEqual(state.backTarget(elapsed: 0), 4, "at the end: the last chunk again")
        state.chunkChanged(to: 4)
        XCTAssertEqual(state.phase, .playing)
    }

    func testReplayingFromTheEndStartsOver() {
        var state = ReaderState(count: 3, at: 0)
        state.audioStarted(at: 0)
        state.chunkChanged(to: 2)
        state.finished()
        state.resume(at: 10)
        XCTAssertEqual(state.phase, .playing)
        XCTAssertEqual(state.chunk, 0)
    }

    func testStoppedEarlySaysSo() {
        var state = ReaderState(count: 5, at: 0)
        state.audioStarted(at: 0)
        state.chunkChanged(to: 2)
        state.voiceStopped()
        state.finished()
        let look = state.look(at: 1, level: 0, progress: 1, reduceMotion: false)
        XCTAssertEqual(look.caption, "Stopped early · 3 of 5")
        XCTAssertEqual(look.progress, 0.6, accuracy: 0.001)
    }

    func testAReplayOpensAtOnce() {
        let state = ReaderState.replaying(count: 4, at: 100)
        XCTAssertEqual(state.phase, .playing)
        XCTAssertEqual(state.look(at: 100, level: 0, progress: 0, reduceMotion: false).width, ReaderLook.width)
        XCTAssertEqual(state.look(at: 100, level: 0, progress: 0, reduceMotion: false).controlsAlpha, 1)
    }

    func testTheSweepHoldsStillWithReduceMotion() {
        let state = ReaderState(count: 2, at: 0)
        let a = state.look(at: 0.2, level: 0, progress: 0, reduceMotion: true), b = state.look(at: 0.7, level: 0, progress: 0, reduceMotion: true)
        XCTAssertEqual(a.barAlphas, b.barAlphas)
        XCTAssertNotEqual(state.look(at: 0.2, level: 0, progress: 0, reduceMotion: false).barAlphas,
                          state.look(at: 0.7, level: 0, progress: 0, reduceMotion: false).barAlphas)
    }

    func testBarsFollowTheLevel() {
        var state = ReaderState(count: 2, at: 0)
        state.audioStarted(at: 0)
        let quiet = state.look(at: 1, level: 0.1, progress: 0, reduceMotion: false).levels.reduce(0, +)
        let loud = state.look(at: 1, level: 0.9, progress: 0, reduceMotion: false).levels.reduce(0, +)
        XCTAssertGreaterThan(loud, quiet * 3)
    }
}

/// The player, with speakers that never make a sound (`FakeOutput`).
final class ReaderPlayerTests: XCTestCase {
    private func buffer(_ seconds: Double = 0.2) -> AVAudioPCMBuffer { PCM.buffer(FakeVoice.pcm(seconds: seconds), sampleRate: 24000)! }

    func testChunksPlayBackToBackAndWaitForAudioNotHereYet() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        var events: [ReaderEvent] = []
        player.onEvent = { events.append($0) }
        player.load(count: 2)
        player.play()
        XCTAssertEqual(events, [], "nothing to play yet: still preparing")
        player.append(buffer(), chunk: 0)
        XCTAssertEqual(events, [.audioStarted])
        player.append(buffer(), chunk: 0)
        output.finish(2)
        XCTAssertEqual(events.last, .bufferingStarted, "caught up with the voice")
        XCTAssertEqual(player.time, 0.4, accuracy: 0.001)
        player.finishChunk(0)
        XCTAssertEqual(events.suffix(1), [.chunkChanged(1)])
        XCTAssertEqual(player.duration(of: 0) ?? 0, 0.4, accuracy: 0.001)
        XCTAssertNil(player.duration(of: 1))
        player.append(buffer(), chunk: 1)
        XCTAssertEqual(events.last, .audioStarted, "buffering over")
        player.finishChunk(1)
        output.finishAll()
        XCTAssertEqual(events.last, .finished)
        XCTAssertTrue(player.isFinished)
        XCTAssertEqual(player.level, 0)
    }

    func testPauseStopsSchedulingAndSeekStartsAChunkOver() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        var events: [ReaderEvent] = []
        player.onEvent = { events.append($0) }
        player.load(count: 3)
        for chunk in 0..<3 {
            for _ in 0..<3 { player.append(buffer(), chunk: chunk) }
            player.finishChunk(chunk)
        }
        player.pause()
        XCTAssertEqual(output.scheduled.count, 0, "paused: nothing goes to the speakers")
        player.play()
        XCTAssertEqual(output.scheduled.count, 9)
        XCTAssertEqual(player.level, 0.5)
        output.finish(4)
        XCTAssertEqual(player.chunk, 1)
        XCTAssertEqual(player.time, 0.2, accuracy: 0.001)
        player.play(from: 0)
        XCTAssertEqual(player.chunk, 0)
        XCTAssertEqual(player.time, 0)
        XCTAssertEqual(events.last, .audioStarted)
        XCTAssertEqual(output.events.suffix(2), ["stop", "play"])
        player.skipToEnd()
        XCTAssertEqual(events.last, .finished)
        player.play()  // after the end: from the start
        XCTAssertEqual(player.chunk, 0)
        XCTAssertFalse(player.isFinished)
    }

    /// Headphones plugged in mid-reading: the output drops what it had, and the chunk starts over
    /// instead of waiting forever (which would also hold off a relaunch for good).
    func testAnOutputThatDropsItsBuffersRestartsTheChunk() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        var events: [ReaderEvent] = []
        player.onEvent = { events.append($0) }
        player.load(count: 2)
        for chunk in 0..<2 {
            for _ in 0..<3 { player.append(buffer(), chunk: chunk) }
            player.finishChunk(chunk)
        }
        player.play()
        output.finish(4)
        XCTAssertEqual(player.chunk, 1)
        output.drop()
        output.onReset?()
        XCTAssertEqual(player.chunk, 1)
        XCTAssertEqual(player.time, 0, "chunk 2 from its start")
        XCTAssertEqual(output.scheduled.count, 3)
        output.finishAll()
        XCTAssertEqual(events.last, .finished)
    }

    /// A chunk with no audio (its file missing on a replay) is skipped, never waited for.
    func testAChunkWithNoAudioIsSkipped() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        var events: [ReaderEvent] = []
        player.onEvent = { events.append($0) }
        player.load(count: 3)
        player.finishChunk(0)
        player.append(buffer(), chunk: 1)
        player.finishChunk(1)
        player.finishChunk(2)
        player.end(after: 3)
        player.play()
        output.finishAll()
        XCTAssertEqual(events.last, .finished)
        player.play(from: 0)
        XCTAssertEqual(player.chunk, 1, "chunk 1 skipped on the way")
        output.finishAll()
        XCTAssertTrue(player.isFinished)
    }

    func testOnlyAFewSecondsAreQueuedAtATime() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        player.load(count: 1)
        for _ in 0..<100 { player.append(buffer(), chunk: 0) }
        player.finishChunk(0)
        player.play()
        XCTAssertEqual(output.scheduled.count, ReaderPlayer.ahead)
        output.finish(1)
        XCTAssertEqual(output.scheduled.count, ReaderPlayer.ahead, "topped up as it plays")
        var finished = false
        player.onEvent = { if $0 == .finished { finished = true } }
        output.finishAll()
        XCTAssertTrue(finished)
    }

    func testTheVoiceStoppingEarlyEndsAfterWhatWasRead() {
        let output = FakeOutput()
        let player = ReaderPlayer(output: output)
        var events: [ReaderEvent] = []
        player.onEvent = { events.append($0) }
        player.load(count: 4)
        player.play()
        player.append(buffer(), chunk: 0)
        player.finishChunk(0)
        output.finishAll()
        XCTAssertEqual(events.suffix(2), [.chunkChanged(1), .bufferingStarted])
        player.end(after: 1)
        XCTAssertEqual(events.suffix(2), [.chunkChanged(0), .finished], "back to the last one read, not the one waited for")
        XCTAssertEqual(player.chunk, 0)
        XCTAssertEqual(player.playable, 1)
        player.play(from: 3)
        XCTAssertTrue(player.isFinished, "nothing past what was read")
        player.play(from: 0)
        XCTAssertFalse(player.isFinished)
    }

    /// At 2× the audio plays in half the time, but where it is (progress, the 2 s rule) counts the
    /// audio's own seconds: they come from the buffers that played, not the clock.
    func testPositionCountsAudioTimeWhateverTheSpeed() {
        let output = FakeOutput()
        output.rate = 2
        let player = ReaderPlayer(output: output)
        player.load(count: 1)
        for _ in 0..<5 { player.append(buffer(), chunk: 0) }
        player.finishChunk(0)
        player.play()
        output.finish(3)
        XCTAssertEqual(player.time, 0.6, accuracy: 0.001)
        XCTAssertEqual(player.duration(of: 0) ?? 0, 1, accuracy: 0.001)
    }

    func testTheLevelIsTheBuffersLoudness() {
        XCTAssertEqual(ReaderLevel.level(PCM.buffer(Data(count: 4800), sampleRate: 24000)!), 0, "silence")
        let loud = ReaderLevel.level(PCM.buffer(FakeVoice.pcm(seconds: 0.1, amplitude: 0.9), sampleRate: 24000)!)
        let quiet = ReaderLevel.level(PCM.buffer(FakeVoice.pcm(seconds: 0.1, amplitude: 0.01), sampleRate: 24000)!)
        XCTAssertGreaterThan(loud, 0.9)
        XCTAssertLessThan(quiet, loud)
        XCTAssertGreaterThan(quiet, 0)
    }

    func testPCMIsSixteenBitLittleEndian() {
        let data = Data([0x00, 0x40, 0x00, 0xC0, 0x7F])  // +0.5, -0.5, and half a sample (dropped)
        let buffer = PCM.buffer(data, sampleRate: 24000)!
        XCTAssertEqual(buffer.frameLength, 2)
        XCTAssertEqual(buffer.floatChannelData![0][0], 0.5)
        XCTAssertEqual(buffer.floatChannelData![0][1], -0.5)
        XCTAssertEqual(buffer.format.sampleRate, 24000)
    }
}

/// Saved readings, in a temporary folder.
final class ReadingStoreTests: XCTestCase {
    private func reading(_ date: Date = Date(), chunks: Int = 2) -> Reading {
        Reading(id: UUID(), date: date, app: "Safari", selection: "A selection.", chunks: (1...chunks).map { "Chunk \($0)." },
                model: ReadAloudConfig.english.model, voice: ReadAloudConfig.english.voice)
    }

    func testReadingsAreSavedAndListedNewestFirst() {
        let dir = makeTempURL(self, "Readings")
        let store = ReadingStore(directory: dir)
        let old = reading(Date().addingTimeInterval(-3600)), new = reading()
        store.save(old)
        store.save(new)
        XCTAssertEqual(store.readings.map(\.id), [new.id, old.id])
        XCTAssertEqual(store.last?.id, new.id)
        XCTAssertEqual(ReadingStore(directory: dir).readings.map(\.id), store.readings.map(\.id), "read back from the files")
        store.delete(new.id)
        XCTAssertEqual(store.readings.map(\.id), [old.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(new.id).path))
    }

    func testReadingsOlderThanSevenDaysAreDeleted() {
        let dir = makeTempURL(self, "Readings")
        let now = Date()
        let store = ReadingStore(directory: dir, now: { now })
        let stale = reading(now.addingTimeInterval(-8 * 24 * 3600)), fresh = reading(now.addingTimeInterval(-6 * 24 * 3600))
        store.save(stale)
        store.save(fresh)
        let reopened = ReadingStore(directory: dir, now: { now })  // at launch
        XCTAssertEqual(reopened.readings.map(\.id), [fresh.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.folder(stale.id).path))
    }

    func testThePruneSparesTheReadingOpenInThePill() {
        let dir = makeTempURL(self, "Readings")
        let now = Date()
        let store = ReadingStore(directory: dir, now: { now })
        let open = reading(now.addingTimeInterval(-8 * 24 * 3600))
        store.save(open)
        store.prune(keeping: open.id)
        XCTAssertEqual(store.readings.map(\.id), [open.id])
        store.prune()
        XCTAssertEqual(store.readings, [])
    }

    func testAudioIsSavedAsAACAndReadBack() throws {
        let store = ReadingStore(directory: makeTempURL(self, "Readings"))
        let saved = reading()
        let writer = try store.writer(for: saved.id, chunk: 0, sampleRate: 24000)
        for _ in 0..<10 { try writer.write(PCM.buffer(FakeVoice.pcm(seconds: 0.2), sampleRate: 24000)!) }
        writer.close()
        XCTAssertEqual(writer.seconds, 2, accuracy: 0.001)
        let url = store.audioURL(saved.id, chunk: 0)
        XCTAssertEqual(url.lastPathComponent, "chunk-1.m4a")
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatMPEG4AAC)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertLessThan(size, 2 * 24000 * 2 / 2, "compressed: under half of the PCM")
        let buffers = store.audio(saved.id, chunk: 0)
        let seconds = Double(buffers.reduce(0) { $0 + Int($1.frameLength) }) / 24000
        XCTAssertEqual(seconds, 2, accuracy: 0.1)
        XCTAssertEqual(store.audio(saved.id, chunk: 1), [], "a chunk never generated has none")
    }

    func testTheCostLineSaysRealEstimatedOrPending() {
        XCTAssertEqual(Reading.Cost(total: 0.01234).label, "$0.0123")
        XCTAssertEqual(Reading.Cost(total: 0.01236, estimated: true).label, "~$0.0124")
        XCTAssertEqual(Reading.Cost(total: 0.01, estimated: true, pending: true).label, "…")
        XCTAssertEqual(ReadAloudConfig.display(model: "speechify/simba-3.5", voice: "beatrice_32"), "Simba 3.5 · beatrice")
        XCTAssertEqual(ReadAloudConfig.display(model: "google/gemini-3.8-flash-lite-tts", voice: "Kore"), "Gemini Flash-Lite · Kore")
        XCTAssertEqual(ReadAloudConfig.display(model: "acme/tts-9", voice: "nova"), "acme/tts-9", "an unknown model: its id")
        XCTAssertEqual(ReadAloudConfig.english.estimate(chars: 1_000_000, seconds: 0), 11.25, accuracy: 1e-9)
        XCTAssertEqual(ReadAloudConfig.chinese.estimate(chars: 0, seconds: 3600), 0.54, accuracy: 1e-9, "25 tokens/s at $6/1M")
    }

    /// reading.json from before costs were kept still loads, and shows the estimate.
    func testAReadingSavedBeforeCostsLoadsWithAnEstimate() throws {
        let dir = makeTempURL(self, "Readings")
        let id = UUID()
        let folder = dir.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = """
            {"id":"\(id.uuidString)","date":"\(ISO8601DateFormatter().string(from: Date()))","app":"Safari","selection":"Hi there.",
             "chunks":["Hi there."],"cleaned":["Hi there."],"model":"speechify/simba-3.5","voice":"beatrice_32",
             "durations":[1.2],"generationIDs":["gen-1"],"stoppedEarly":false}
            """
        try old.write(to: folder.appendingPathComponent("reading.json"), atomically: true, encoding: .utf8)
        let reading = try XCTUnwrap(ReadingStore(directory: dir).reading(id))
        XCTAssertNil(reading.voiceCost)
        XCTAssertEqual(reading.cost.total, 9 * 11.25 / 1_000_000, accuracy: 1e-12)
        XCTAssertTrue(reading.cost.estimated)
        XCTAssertEqual(reading.cost.label, "~$0.0001")
    }

    /// A lookup out when the app quit never lands: at launch it's the estimate, not "…" for good.
    func testALookupLeftOutAtQuitIsEstimatedAtLaunch() {
        let dir = makeTempURL(self, "Readings")
        var pending = reading(chunks: 1)
        pending.cleaned = ["Chunk 1."]
        pending.durations = [1]
        pending.addCosts(cleanup: nil, voice: nil, estimated: false)
        let store = ReadingStore(directory: dir)
        store.save(pending)
        XCTAssertTrue(store.reading(pending.id)?.cost.pending ?? false)
        let relaunched = ReadingStore(directory: dir)
        relaunched.prune()  // the tab shown: the files read again, and the estimate kept
        let settled = relaunched.reading(pending.id)?.cost
        XCTAssertEqual(settled?.total ?? 0, 8 * 11.25 / 1_000_000, accuracy: 1e-12)
        XCTAssertEqual(settled?.estimated, true)
        XCTAssertEqual(settled?.pending, false)
    }

    /// A cleanup OpenRouter didn't price (it timed out) isn't counted, so the total is marked ~.
    func testAnUnpricedCleanupMarksTheTotalAsNotExact() {
        var partial = reading(chunks: 1)
        partial.cleaned = ["Chunk 1."]
        partial.durations = [1]
        partial.addCosts(cleanup: nil, voice: 0.001, estimated: false)
        XCTAssertEqual(partial.cost.label, "~$0.0010")
    }

    func testAReadingStoppedPartWayKnowsHowFarItGot() {
        var partial = reading(chunks: 5)
        partial.cleaned = ["Chunk 1.", "Chunk 2."]
        partial.durations = [1.5, 2]
        partial.stoppedEarly = true
        XCTAssertEqual(partial.ready, 2)
        XCTAssertEqual(partial.duration, 3.5)
        XCTAssertEqual(partial.language, "English")
        XCTAssertEqual(partial.firstLine, "Chunk 1.")
    }
}
