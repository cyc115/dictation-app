import AVFoundation
import XCTest
@testable import DictationKit

/// "Keep recordings": finished dictations are kept with what was heard; everything else is deleted.
final class RecordingArchiveTests: XCTestCase {
    private func archive() -> RecordingArchive {
        RecordingArchive(directory: makeTempURL(self, "Recordings"))
    }

    private func wav(seconds: Double) throws -> URL {
        let url = makeTempURL(self, "\(UUID().uuidString).wav")
        let recorder = try WAVRecorder(url: url)
        for _ in 0..<Int(seconds * 48_000 / 1024) { recorder.append(makeBuffer(amplitude: 0.2)) }
        recorder.finish()
        return url
    }

    private func info(_ url: URL) throws -> RecordingInfo {
        try JSONFile.decoder.decode(RecordingInfo.self, from: Data(contentsOf: url.deletingPathExtension().appendingPathExtension("json")))
    }

    func testKeepMovesTheWAVAndWritesWhatWasHeard() throws {
        let archive = archive()
        let source = try wav(seconds: 1)
        let date = fixedDate(2026, 10, 8, 22, 57)
        let kept = try XCTUnwrap(archive.keep(wav: source, info: RecordingInfo(
            date: date, model: "apple:en-US", transcript: "hello there", seconds: 1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path), "moved, not copied")
        XCTAssertEqual(kept.deletingLastPathComponent().lastPathComponent, "Recordings")
        // Named in this Mac's time zone, whichever it is.
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyyMMdd-HHmmss-"
        XCTAssertTrue(kept.lastPathComponent.hasPrefix(local.string(from: date)), kept.lastPathComponent)
        let saved = try info(kept)
        XCTAssertEqual(saved.transcript, "hello there")
        XCTAssertEqual(saved.model, "apple:en-US")
        XCTAssertEqual(saved.date, date)
        XCTAssertEqual(archive.recordings.map(\.lastPathComponent), [kept.lastPathComponent])
    }

    func testSameMomentDoesNotOverwrite() throws {
        let archive = archive()
        let info = RecordingInfo(date: fixedDate(2026, 10, 8, 9, 0), model: "m", transcript: "", seconds: 1)
        let first = try XCTUnwrap(archive.keep(wav: try wav(seconds: 0.5), info: info))
        let second = try XCTUnwrap(archive.keep(wav: try wav(seconds: 0.5), info: info))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(archive.recordings.count, 2)
    }
}

final class KeepRecordingsEngineTests: XCTestCase {
    private func cloudDictation(archive: RecordingArchive?, client: FakeTranscriptionClient, note: RecordingNote? = nil) {
        let engine = CloudEngine()
        engine.client = client
        engine.model = SpeechRoute(id: "qwen/qwen3-asr-1.7b")
        engine.archive = archive
        engine.note = note
        XCTAssertTrue(engine.beginRecording())
        feedSpeech(engine)
        _ = stopAndWait(engine, timeout: 2)
    }

    func testCloudDictationIsKeptWithItsTranscript() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        let client = FakeTranscriptionClient(text: "帮我 build 一下")
        cloudDictation(archive: archive, client: client)
        let kept = try XCTUnwrap(archive.recordings.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(client.uploaded).path))
        let json = try String(contentsOf: kept.deletingPathExtension().appendingPathExtension("json"), encoding: .utf8)
        XCTAssertTrue(json.contains("帮我 build 一下"))
        XCTAssertTrue(json.contains("openrouter:qwen\\/qwen3-asr-1.7b") || json.contains("openrouter:qwen/qwen3-asr-1.7b"))
        XCTAssertEqual(try AVAudioFile(forReading: kept).fileFormat.sampleRate, 16_000)
    }

    func testFailedCloudDictationIsKeptWithTheError() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        let client = FakeTranscriptionClient(text: "帮我 build 一下")
        client.answer = .init(result: FakeTranscriptionClient.error("Provider could not process the audio input"))
        cloudDictation(archive: archive, client: client)
        let kept = try XCTUnwrap(archive.recordings.first)
        let json = try String(contentsOf: kept.deletingPathExtension().appendingPathExtension("json"), encoding: .utf8)
        XCTAssertTrue(json.contains("Provider could not process"))
    }

    func testCloudRecordingIsDeletedWhenNotKeeping() throws {
        let client = FakeTranscriptionClient(text: "帮我 build 一下")
        cloudDictation(archive: nil, client: client)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(client.uploaded).path))
    }

    /// An on-device engine with a fake model that hears "帮我 build 一下".
    @MainActor private func onDeviceEngine() -> LocalEngine {
        let runtime = FakeSpeechRuntime()
        runtime.directory = URL(fileURLWithPath: "/tmp/fake-model")
        let model = LocalSpeechModel(repo: "test/qwen", runtime: runtime)
        model.onBattery = { false }
        return LocalEngine(model: model)
    }

    @MainActor func testOnDeviceDictationIsKeptOnlyWhenFinished() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        let engine = onDeviceEngine()
        engine.archive = archive
        XCTAssertTrue(engine.beginRecording())
        feedSpeech(engine)  // what the mic tap does
        XCTAssertNil(stopAndWait(engine).error)
        waitUntil { archive.recordings.count == 1 }
        let saved = try info(archive.recordings[0])
        XCTAssertEqual(saved.model, "local:test/qwen")
        XCTAssertEqual(saved.transcript, "帮我 build 一下")

        XCTAssertTrue(engine.beginRecording())
        feedSpeech(engine)
        engine.cancel()
        XCTAssertEqual(archive.recordings.count, 1, "cancelled dictations are thrown away")

        XCTAssertTrue(engine.beginRecording())
        engine.record(makeBuffer(amplitude: 0.2))  // a tap of the key
        XCTAssertEqual(stopAndWait(engine).text, "")
        XCTAssertEqual(archive.recordings.count, 1, "too short to keep")
    }

    private func info(_ wav: URL) throws -> RecordingInfo {
        try JSONFile.decoder.decode(RecordingInfo.self, from: Data(contentsOf: wav.deletingPathExtension().appendingPathExtension("json")))
    }

    func testCloudDictationKeepsRawAndPolishedTranscript() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        let note = RecordingNote(polishModel: "openrouter:openai/gpt-oss-120b@Groq")
        cloudDictation(archive: archive, client: FakeTranscriptionClient(text: "帮我 build 一下"), note: note)
        let kept = try XCTUnwrap(archive.recordings.first)
        var saved = try info(kept)
        XCTAssertEqual(saved.transcript, "帮我 build 一下")
        XCTAssertEqual(saved.polishEnabled, true)
        XCTAssertEqual(saved.polishModel, "openrouter:openai/gpt-oss-120b@Groq")
        XCTAssertNil(saved.polished, "polish hasn't finished yet")

        note.transcribed(seconds: 1.2)  // cloud: noted after the engine kept it
        XCTAssertEqual(try info(kept).transcribeSeconds, 1.2)
        note.polished("帮我 build 一下。", seconds: 0.4, error: nil)  // polish finishes after the recording is kept
        saved = try info(kept)
        XCTAssertEqual(saved.transcript, "帮我 build 一下", "the raw transcript stays")
        XCTAssertEqual(saved.polished, "帮我 build 一下。")
        XCTAssertEqual(saved.polishSeconds, 0.4)
        XCTAssertEqual(saved.transcribeSeconds, 1.2, "polish doesn't wipe the transcribe time")
        XCTAssertNil(saved.polishError)
        XCTAssertEqual(saved.model, "openrouter:qwen/qwen3-asr-1.7b")
    }

    @MainActor func testPolishFinishingBeforeTheRecordingIsKeptIsStillSaved() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        let note = RecordingNote(polishModel: "apple:on-device")
        note.transcribed(seconds: 0.35)  // on-device: noted before the engine keeps it
        note.polished("hello", seconds: 1, error: "Apple Intelligence isn't available on this Mac.")
        let engine = onDeviceEngine()
        engine.archive = archive
        engine.note = note
        XCTAssertTrue(engine.beginRecording())
        engine.note = RecordingNote(polishModel: nil)  // the next dictation starts first
        feedSpeech(engine)
        XCTAssertNil(stopAndWait(engine).error)
        waitUntil { archive.recordings.count == 1 }
        let saved = try info(try XCTUnwrap(archive.recordings.first))
        XCTAssertEqual(saved.polishEnabled, true, "uses the note from when this recording started")
        XCTAssertEqual(saved.polished, "hello")
        XCTAssertEqual(saved.polishError, "Apple Intelligence isn't available on this Mac.")
        XCTAssertEqual(saved.transcribeSeconds, 0.35)
        XCTAssertEqual(saved.polishSeconds, 1)
    }

    func testPolishOffIsRecorded() throws {
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        cloudDictation(archive: archive, client: FakeTranscriptionClient(text: "帮我 build 一下"),
                       note: RecordingNote(polishModel: nil))
        let saved = try info(try XCTUnwrap(archive.recordings.first))
        XCTAssertEqual(saved.polishEnabled, false)
        XCTAssertNil(saved.polishModel, "no model when polish didn't run")
        XCTAssertNil(saved.polished)
    }

    func testOldRecordingsWithoutPolishStillDecode() throws {
        let json = #"{"date":"2026-10-08T22:57:00Z","model":"apple:en-US","seconds":1,"transcript":"hi"}"#
        let saved = try JSONFile.decoder.decode(RecordingInfo.self, from: Data(json.utf8))
        XCTAssertEqual(saved.transcript, "hi")
        XCTAssertNil(saved.polishEnabled)
    }

    func testKeepRecordingsIsOffByDefaultAndPersists() {
        let defaults = makeDefaults(self)
        XCTAssertFalse(makeSettings(self, defaults: defaults).keepRecordings)
        makeSettings(self, defaults: defaults).keepRecordings = true
        XCTAssertTrue(makeSettings(self, defaults: defaults).keepRecordings)
    }
}
