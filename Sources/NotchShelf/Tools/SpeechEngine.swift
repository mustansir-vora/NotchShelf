import AVFoundation
import Speech

enum DictationError: LocalizedError {
    case unsupportedLanguage
    case noMicrophone
    case notAllowed
    case recognizerUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage: return "Dictation doesn't support that language on this Mac."
        case .noMicrophone: return "No microphone is available."
        case .notAllowed: return "NotchShelf needs Microphone and Speech Recognition permission."
        case .recognizerUnavailable: return "Speech recognition isn't available right now."
        }
    }
}

/// Turns audio into text on the Mac. `append` may be called from any thread.
protocol SpeechEngine: AnyObject {
    /// Everything heard so far, including words that may still change.
    var onText: ((String) -> Void)? { get set }
    func append(_ buffer: AVAudioPCMBuffer)
    /// Stops listening and returns the final text.
    func finish() async -> String
    func cancel()
}

enum SpeechEngines {
    /// The best on-device engine: Apple's newer dictation model on macOS 26 and later, the
    /// older recogniser before that (or if the new one can't start).
    static func make(locale: Locale, onProgress: ((Double) -> Void)? = nil) async throws -> SpeechEngine {
        if #available(macOS 26.0, *) {
            do {
                return try await AnalyzerSpeechEngine.make(locale: locale, onProgress: onProgress)
            } catch {
                NSLog("NotchShelf: new speech engine unavailable (\(error)); using the older recogniser")
            }
        }
        return try await LegacySpeechEngine.make(locale: locale)
    }

    /// Transcribes an audio or video file. Used by tests, and later by "Transcribe".
    static func transcribe(_ url: URL, locale: Locale = .current, engine: SpeechEngine? = nil) async throws -> String {
        let speech: SpeechEngine
        if let engine { speech = engine } else { speech = try await make(locale: locale) }
        let file = try AVAudioFile(forReading: url)
        let chunk: AVAudioFrameCount = 4096
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            speech.append(buffer)
        }
        return await speech.finish()
    }
}

/// Converts microphone buffers to the format a recogniser wants.
final class BufferConverter {
    let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(format: AVAudioFormat) { self.format = format }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}

/// macOS 26+: SpeechAnalyzer with the dictation transcriber, which adds punctuation.
@available(macOS 26.0, *)
final class AnalyzerSpeechEngine: SpeechEngine, @unchecked Sendable {
    var onText: ((String) -> Void)?
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let converter: BufferConverter
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finalized = ""
    private var volatile = ""
    private var finished = false

    private init(analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) {
        self.analyzer = analyzer
        self.input = input
        converter = BufferConverter(format: format)
    }

    static func make(locale: Locale, onProgress: ((Double) -> Void)?) async throws -> AnalyzerSpeechEngine {
        // The exact locale, or failing that the same language from another region.
        var match = await DictationTranscriber.supportedLocale(equivalentTo: locale)
        if match == nil, let language = locale.language.languageCode?.identifier {
            match = await DictationTranscriber.supportedLocales.first { $0.language.languageCode?.identifier == language }
        }
        guard let supported = match else { throw DictationError.unsupportedLanguage }
        let transcriber = DictationTranscriber(locale: supported, contentHints: [.shortForm],
                                               transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults, .frequentFinalization],
                                               attributeOptions: [])
        // The model is downloaded once per language; after that everything runs offline.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let observation = request.progress.observe(\.fractionCompleted) { progress, _ in
                onProgress?(progress.fractionCompleted)
            }
            try await request.downloadAndInstall()
            observation.invalidate()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw DictationError.recognizerUnavailable
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let engine = AnalyzerSpeechEngine(analyzer: analyzer, input: continuation, format: format)
        engine.resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    engine.received(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                NSLog("NotchShelf: dictation results ended: \(error)")
            }
        }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        return engine
    }

    private func received(_ text: String, isFinal: Bool) {
        lock.lock()
        if isFinal {
            finalized += text
            volatile = ""
        } else {
            volatile = text
        }
        let all = (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()
        onText?(all)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !finished, let converted = converter.convert(buffer) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    func finish() async -> String {
        finished = true
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        return lock.withLock { (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func cancel() {
        finished = true
        input.finish()
        resultsTask?.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// macOS 14–25: the older on-device recogniser.
final class LegacySpeechEngine: SpeechEngine, @unchecked Sendable {
    var onText: ((String) -> Void)?
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var latest = ""
    private var isDone = false
    private var waiter: CheckedContinuation<Void, Never>?

    private init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
    }

    static func make(locale: Locale) async throws -> LegacySpeechEngine {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw DictationError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw DictationError.recognizerUnavailable
        }
        let engine = LegacySpeechEngine(recognizer: recognizer)
        engine.request.shouldReportPartialResults = true
        engine.request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { engine.request.requiresOnDeviceRecognition = true }
        engine.task = recognizer.recognitionTask(with: engine.request) { [weak engine] result, error in
            guard let engine else { return }
            if let result {
                engine.lock.lock()
                engine.latest = result.bestTranscription.formattedString
                engine.lock.unlock()
                engine.onText?(result.bestTranscription.formattedString)
            }
            if error != nil || result?.isFinal == true { engine.markDone() }
        }
        return engine
    }

    private func markDone() {
        lock.lock()
        isDone = true
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume()
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    func finish() async -> String {
        request.endAudio()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = lock.withLock { () -> Bool in
                if isDone { return true }
                waiter = continuation
                return false
            }
            if done {
                continuation.resume()
                return
            }
            // Don't wait forever if the recogniser never says it's done.
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in self?.markDone() }
        }
        return lock.withLock { latest.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func cancel() {
        task?.cancel()
        markDone()
    }
}

/// The microphone, delivering buffers and a loudness level.
final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// 0…1, roughly how loud the input is.
    var onLevel: ((Float) -> Void)?
    private(set) var isRunning = false

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.onBuffer?(buffer)
            if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                var sum: Float = 0
                for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
                let rms = (sum / Float(buffer.frameLength)).squareRoot()
                self.onLevel?(min(1, rms * 12))
            }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }
}
