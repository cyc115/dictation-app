import AVFoundation

/// Where the reader's audio goes: an `AVAudioPlayerNode` in the app (`EngineOutput`), a fake in tests,
/// so no test makes a sound or depends on this Mac's speakers.
protocol ReaderOutput: AnyObject {
    /// Plays `buffer` after what's already scheduled; `played` runs on the main queue once it has
    /// played (or was dropped by `stop`).
    func schedule(_ buffer: AVAudioPCMBuffer, played: @escaping () -> Void)
    func play()
    func pause()
    /// Drops everything scheduled.
    func stop()
    /// Lets go of the speakers until the next `play`.
    func close()
    /// How loud what's playing is, 0…1 (`ReaderLevel`).
    var level: Float { get }
    /// The output changed under it (headphones plugged in, a Bluetooth headset switching to call mode)
    /// and dropped what was scheduled: set by the player, called on the main queue.
    var onReset: (() -> Void)? { get set }
    /// Playback speed, pitch kept (1 = as recorded). Applies at once to what's playing.
    var rate: Float { get set }
}

/// What the player tells the reader pill.
enum ReaderEvent: Equatable {
    /// Audio is coming out (first time, or again after waiting for the next chunk).
    case audioStarted
    case chunkChanged(Int)
    /// Caught up with the voice: waiting for the next chunk's audio.
    case bufferingStarted
    /// The last chunk has played.
    case finished
}

/// Plays a reading's chunks back to back as their audio arrives: play/pause, seek to a chunk, where
/// it is (chunk, seconds into it) and how loud. A chunk not here yet means waiting (`bufferingStarted`),
/// and it carries on by itself when the audio comes. Main queue only.
final class ReaderPlayer {
    var onEvent: (ReaderEvent) -> Void = { _ in }
    let output: ReaderOutput

    private var chunks: [[AVAudioPCMBuffer]] = []
    private var complete: [Bool] = []
    /// No chunk from here on will come (all generated, or the voice stopped early).
    private var end: Int?
    /// The chunk playing (or waited for).
    private(set) var chunk = 0
    private var framesPlayed: AVAudioFramePosition = 0
    private var buffersPlayed = 0
    /// The next buffer to schedule.
    private var cursor = (chunk: 0, index: 0)
    private var outstanding = 0
    /// Bumped by every seek, so a dropped buffer's late `played` is ignored.
    private var generation = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isFinished = false
    private var started = false

    /// Buffers handed to the output at a time (~3 s): the rest wait here, so a long replay isn't all
    /// queued in the engine at once.
    static let ahead = 16

    init(output: ReaderOutput) {
        self.output = output
        output.onReset = { [weak self] in self?.restartChunk() }
    }

    /// The output dropped what was scheduled: the chunk playing starts over, rather than waiting
    /// forever for buffers that will never say they played.
    private func restartChunk() {
        guard !isFinished, chunks.indices.contains(chunk) else { return }
        seek(to: chunk)
    }

    var count: Int { chunks.count }
    /// Chunks that will play: all, or as far as the voice got.
    var playable: Int { min(end ?? count, count) }

    /// A new reading of `count` chunks, nothing playing yet.
    func load(count: Int) {
        generation += 1
        output.stop()
        chunks = Array(repeating: [], count: count)
        complete = Array(repeating: false, count: count)
        end = nil
        chunk = 0
        framesPlayed = 0
        buffersPlayed = 0
        cursor = (0, 0)
        outstanding = 0
        isPlaying = false
        isBuffering = false
        isFinished = false
        started = false
    }

    func append(_ buffer: AVAudioPCMBuffer, chunk index: Int) {
        guard chunks.indices.contains(index) else { return }
        chunks[index].append(buffer)
        scheduleAvailable()
    }

    /// All of chunk `index`'s audio is here.
    func finishChunk(_ index: Int) {
        guard complete.indices.contains(index) else { return }
        complete[index] = true
        scheduleAvailable()
        advanceIfChunkDone()
    }

    /// No chunk after the first `count` will come (the voice stopped early).
    func end(after count: Int) {
        end = count
        if chunk >= playable, !isFinished {
            // Already waiting for a chunk that won't come: the end is the last one read.
            generation += 1
            output.stop()
            outstanding = 0
            chunk = max(playable - 1, 0)
            onEvent(.chunkChanged(chunk))
            return finish()
        }
        advanceIfChunkDone()
    }

    func play() {
        if isFinished { return replay() }
        isPlaying = true
        scheduleAvailable()
        output.play()
        stalled()
    }

    func pause() {
        isPlaying = false
        output.pause()
    }

    /// From the start again (after the end).
    func replay() { play(from: 0) }

    /// Plays from the start of chunk `index` (⏮, ⏭).
    func play(from index: Int) {
        guard (0..<playable).contains(index) else { return }
        isPlaying = true
        seek(to: index)
    }

    /// ⏭ on the last chunk: the end.
    func skipToEnd() {
        guard !isFinished, playable > 0 else { return }
        generation += 1
        output.stop()
        outstanding = 0
        chunk = playable - 1
        finish()
    }

    func seek(to index: Int) {
        guard (0..<max(playable, 1)).contains(index) else { return }
        generation += 1
        output.stop()
        chunk = index
        framesPlayed = 0
        buffersPlayed = 0
        cursor = (index, 0)
        outstanding = 0
        isFinished = false
        isBuffering = false
        onEvent(.chunkChanged(index))
        advanceIfChunkDone()  // a chunk with no audio is skipped (or it's the end)
        guard !isFinished else { return }
        guard isPlaying else { return }
        scheduleAvailable()
        output.play()
        stalled()
    }

    /// Lets go of the speakers.
    /// Lets go of the speakers and of the reading's audio.
    func close() {
        generation += 1
        isPlaying = false
        output.close()
        chunks = []
        complete = []
    }

    /// Seconds into the chunk playing.
    var time: TimeInterval { chunks.indices.contains(chunk) ? Double(framesPlayed) / rate(chunk) : 0 }

    /// All of chunk `index`'s audio is in memory.
    func isLoaded(_ index: Int) -> Bool { complete.indices.contains(index) && complete[index] }

    /// Lets go of chunk `index`'s audio (it's saved; it comes back through `append` and `finishChunk`).
    /// Never the chunk playing or the one being queued.
    func release(_ index: Int) {
        guard chunks.indices.contains(index), index < chunk || index > cursor.chunk else { return }
        chunks[index] = []
        complete[index] = false
    }

    /// Chunk `index`'s length once all its audio is here; nil before.
    func duration(of index: Int) -> TimeInterval? {
        guard complete.indices.contains(index), complete[index] else { return nil }
        return Double(chunks[index].reduce(0) { $0 + AVAudioFramePosition($1.frameLength) }) / rate(index)
    }

    var level: Float { isPlaying && !isBuffering && !isFinished ? output.level : 0 }

    private func rate(_ index: Int) -> Double { chunks[index].first?.format.sampleRate ?? OpenRouterVoice.defaultSampleRate }

    private func scheduleAvailable() {
        guard isPlaying, !isFinished else { return }
        let before = outstanding
        while cursor.chunk < playable, outstanding < Self.ahead {
            let buffers = chunks[cursor.chunk]
            if cursor.index < buffers.count {
                let buffer = buffers[cursor.index], generation = self.generation
                cursor.index += 1
                outstanding += 1
                output.schedule(buffer) { [weak self] in self?.played(buffer, generation: generation) }
            } else if complete[cursor.chunk] {
                cursor = (cursor.chunk + 1, 0)
            } else {
                break
            }
        }
        if before == 0, outstanding > 0 {
            started = true
            isBuffering = false
            onEvent(.audioStarted)
        }
    }

    private func played(_ buffer: AVAudioPCMBuffer, generation: Int) {
        guard generation == self.generation else { return }
        outstanding -= 1
        framesPlayed += AVAudioFramePosition(buffer.frameLength)
        buffersPlayed += 1
        advanceIfChunkDone()
        scheduleAvailable()
        stalled()
    }

    /// The chunk playing has played all its audio: on to the next, or the end.
    private func advanceIfChunkDone() {
        while !isFinished, chunks.indices.contains(chunk), complete[chunk], buffersPlayed == chunks[chunk].count {
            guard chunk + 1 < playable else { return finish() }
            chunk += 1
            framesPlayed = 0
            buffersPlayed = 0
            onEvent(.chunkChanged(chunk))
        }
    }

    /// Playing with nothing left to play, and more to come: waiting for the voice.
    private func stalled() {
        guard isPlaying, started, !isFinished, !isBuffering, outstanding == 0 else { return }
        isBuffering = true
        onEvent(.bufferingStarted)
    }

    private func finish() {
        isFinished = true
        isPlaying = false
        isBuffering = false
        output.pause()
        onEvent(.finished)
    }
}

/// How loud a buffer is, for the bars: its RMS in dB, -50…0 dBFS mapped to 0…1.
enum ReaderLevel {
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = (sum / Float(n)).squareRoot()
        guard rms > 0 else { return 0 }
        return min(max((20 * log10(rms) + 50) / 50, 0), 1)
    }
}

/// 16-bit little-endian mono PCM (what the voices send) as float buffers.
enum PCM {
    static func buffer(_ data: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
        let frames = data.count / 2
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let out = buffer.floatChannelData?[0] else { return nil }
        data.withUnsafeBytes { raw in
            for i in 0..<frames {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(sample) / 32768
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }
}

/// The app's output: one `AVAudioEngine` with a player node, a level tap on it, started on the first
/// play and stopped on close (so the speakers aren't held while nothing's open).
final class EngineOutput: ReaderOutput {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    /// Between the player and the mixer: the speed chip, pitch kept.
    private let timePitch = AVAudioUnitTimePitch()
    var rate: Float = 1 {
        didSet {
            timePitch.rate = rate
            timePitch.bypass = rate == 1  // at 1× the audio goes through untouched
        }
    }
    private var format: AVAudioFormat?
    private let lock = NSLock()
    private var shownLevel: Float = 0
    /// Asked to play: a buffer scheduled before the engine had a format starts it.
    private var playing = false

    var onReset: (() -> Void)?
    private var configurationChanges: NSObjectProtocol?

    init() {
        engine.attach(node)
        engine.attach(timePitch)
        timePitch.bypass = true  // 1× until the chip says otherwise
        // A new output device stops the engine and drops the scheduled buffers.
        configurationChanges = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                      queue: .main) { [weak self] _ in
            guard let self, self.format != nil else { return }
            if self.playing { try? self.engine.start() }
            self.onReset?()
        }
    }

    deinit { configurationChanges.map(NotificationCenter.default.removeObserver) }

    var level: Float { lock.withLock { shownLevel } }
    private func setLevel(_ level: Float) { lock.withLock { shownLevel = level } }

    func schedule(_ buffer: AVAudioPCMBuffer, played: @escaping () -> Void) {
        if format != buffer.format { connect(buffer.format) }
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in DispatchQueue.main.async(execute: played) }
        if playing, !node.isPlaying { play() }
    }

    private func connect(_ format: AVAudioFormat) {
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }
        node.removeTap(onBus: 0)
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(timePitch)
        engine.connect(node, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.setLevel(ReaderLevel.level(buffer)) }
        self.format = format
        if wasRunning { try? engine.start() }
    }

    func play() {
        playing = true
        guard format != nil else { return }  // nothing scheduled yet: started with the first buffer
        if !engine.isRunning { try? engine.start() }
        guard engine.isRunning else { return }  // no output device: a player node on a stopped engine throws
        node.play()
    }

    /// Paused or at the end: the engine pauses too, so a pill left open costs nothing.
    func pause() {
        playing = false
        node.pause()
        engine.pause()
        setLevel(0)
    }

    func stop() {
        node.stop()
        setLevel(0)
    }

    func close() {
        playing = false
        node.stop()
        engine.stop()
        setLevel(0)
    }
}
