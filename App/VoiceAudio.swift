import AVFoundation
import StoryEngine

enum MicrophoneError: LocalizedError {
    case notAllowed
    case notFound

    var errorDescription: String? {
        switch self {
        case .notAllowed: "Allow the microphone for Story Studio: System Settings → Privacy & Security → Microphone."
        case .notFound: "No microphone was found."
        }
    }
}

/// The Mac's microphone, in the format a listener asks for. Core Audio delivers the sound on its own thread,
/// so nothing here belongs to the main actor.
final class Microphone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?

    /// Asks once; macOS remembers the answer.
    static func requestAccess() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .audio) else { throw MicrophoneError.notAllowed }
        default: throw MicrophoneError.notAllowed
        }
    }

    /// `onSound` gets each piece of sound and its loudness, 0…1. `onLost` is called when the microphone
    /// changes or goes away, for example when headphones are unplugged.
    func start(format: AVAudioFormat, onLost: @escaping @Sendable () -> Void,
               onSound: @escaping @Sendable (AVAudioPCMBuffer, Float) -> Void) throws {
        let input = engine.inputNode
        let hardware = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let converter = AVAudioConverter(from: hardware, to: format) else { throw MicrophoneError.notFound }
        // Some microphones have several channels: the first one is enough.
        if hardware.channelCount > format.channelCount { converter.channelMap = [0] }
        input.installTap(onBus: 0, bufferSize: 4096, format: hardware) { @Sendable buffer, _ in
            guard let converted = Self.convert(buffer, with: converter, to: format) else { return }
            onSound(converted, Self.level(of: buffer))
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: nil) { _ in onLost() }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var isGiven = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            // One buffer in, one out; the converter keeps what's left over for the next one.
            guard !isGiven else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            isGiven = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }

    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index * buffer.stride] * samples[index * buffer.stride] }
        // −50 dB (a quiet room) … 0 dB.
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-9))
        return min(max((decibels + 50) / 50, 0), 1)
    }
}

/// Plays the agent's voice while it is still arriving: 16-bit mono PCM.
@MainActor
final class SpeechPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: LiveProvider.voiceRate, channels: 1)!
    private var waiting = 0
    /// Grows with every stop, so pieces of a stopped answer don't count for the next one.
    private var answer = 0
    private var silentSince = Date.distantPast

    /// True also for a moment after the last sound: the room still echoes.
    var isSpeaking: Bool { waiting > 0 || Date().timeIntervalSince(silentSince) < 0.3 }

    func play(_ pcm: Data) throws {
        let count = pcm.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { return }
        pcm.withUnsafeBytes { bytes in
            for index in 0..<count {
                samples[index] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)

        if node.engine == nil {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        if !engine.isRunning { try engine.start() }
        waiting += 1
        let answer = answer
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.finishedPiece(of: answer) }
        }
        if !node.isPlaying { node.play() }
    }

    func stop() {
        answer += 1
        waiting = 0
        silentSince = Date()
        if node.engine != nil { node.stop() }
        engine.stop()
    }

    private func finishedPiece(of answer: Int) {
        guard answer == self.answer else { return }
        waiting -= 1
        if waiting == 0 { silentSince = Date() }
    }
}

extension AVAudioPCMBuffer {
    /// The bytes of interleaved 16-bit sound, as the live providers want them.
    var pcm16: Data {
        guard let samples = int16ChannelData?[0] else { return Data() }
        return Data(bytes: samples, count: Int(frameLength) * Int(format.channelCount) * MemoryLayout<Int16>.size)
    }
}
