import Foundation
import AVFoundation
import Speech
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if canImport(SenvoCore)
import SenvoCore
#endif

private enum VoiceIssue: LocalizedError {
    case microphone, speech, unsupported, input, interrupted, recognition, limit

    var errorDescription: String? {
        switch self {
        case .microphone: return "Allow microphone access for Senvo in Privacy & Security, or type your request."
        case .speech: return "Allow Speech Recognition for Senvo in Privacy & Security, or type your request."
        case .unsupported: return "On-device speech isn’t available for the current language. Type your request instead."
        case .input: return "The microphone couldn’t start. Check your audio input or type your request."
        case .interrupted: return "Recording stopped because the audio input or app focus changed. Please try again."
        case .recognition: return "Speech couldn’t be transcribed locally. Review the words or type your request."
        case .limit: return "Recording stopped after 45 seconds. Review the words or try a shorter instruction."
        }
    }
}

/// Only the audio tap and the main actor use this reference. The tap never
/// waits for a close, and no buffer can be appended after endAudio().
private final class LocalAudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    init(_ request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        request?.append(buffer)
    }

    func close() {
        lock.lock()
        let active = request
        request = nil
        lock.unlock()
        active?.endAudio()
    }
}

@MainActor
final class LocalSpeech {
    private let turn = LocalSpeechTurn()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    private var sink: LocalAudioSink?
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Task<Void, Never>?
    private var activeID: UUID?
    #if os(iOS)
    private var activatedAudio = false
    #endif

    var onInterruption: ((Error) -> Void)?

    func start(partial: @escaping (String) -> Void) async throws {
        cancel()
        let token = turn.begin()
        activeID = token
        do {
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard turn.id == token, !Task.isCancelled else { throw CancellationError() }
            guard mic else { throw VoiceIssue.microphone }

            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable value in
                    continuation.resume(returning: value)
                }
            }
            try turn.authorize(token)
            guard status == .authorized else { throw VoiceIssue.speech }
            guard let local = SFSpeechRecognizer(locale: .current),
                  local.supportsOnDeviceRecognition, local.isAvailable else {
                throw VoiceIssue.unsupported
            }

            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            activatedAudio = true
            #endif

            let audio = AVAudioEngine()
            let input = audio.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceIssue.input }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            recognizer = local

            // A tap runs on the realtime audio thread. Explicit sendability
            // keeps it from inheriting the actor isolation of this method.
            let target = LocalAudioSink(request)
            input.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in
                target.append(buffer)
            }
            engine = audio
            sink = target
            recognition = local.recognitionTask(with: request) { @Sendable [weak self] result, error in
                let transcript = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.turn.accepts(token) else { return }
                    if failed {
                        self.interrupt(VoiceIssue.recognition, token: token)
                        return
                    }
                    guard let transcript else { return }
                    partial(transcript)
                    guard final, self.turn.accepts(token) else { return }
                    self.endCapture()
                    self.turn.deliver(.success(transcript), for: token)
                    self.releaseRecognition()
                }
            }
            audio.prepare()
            try audio.start()
            observe(.AVAudioEngineConfigurationChange, object: audio, token: token)
            #if os(iOS)
            observe(AVAudioSession.interruptionNotification, object: session, token: token)
            observe(AVAudioSession.mediaServicesWereResetNotification, object: nil, token: token)
            observe(UIApplication.willResignActiveNotification, object: nil, token: token)
            #else
            observe(NSApplication.didResignActiveNotification, object: nil, token: token)
            #endif
            watchdog = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 45_000_000_000) }
                catch { return }
                self?.interrupt(VoiceIssue.limit, token: token)
            }
        } catch {
            if activeID == token { cancel() }
            if error is VoiceIssue || error is CancellationError { throw error }
            throw VoiceIssue.input
        }
    }

    func stop() async throws -> String {
        guard let token = activeID else { throw CancellationError() }
        endCapture()
        do {
            let text = try await turn.finish()
            guard activeID == token else { throw CancellationError() }
            cancel()
            return text
        } catch {
            if activeID == token, turn.id != token { cancel() }
            throw error
        }
    }

    func cancel() {
        activeID = nil
        turn.cancel()
        endCapture()
        releaseRecognition()
    }

    private func observe(_ name: Notification.Name, object: AnyObject?, token: UUID) {
        let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
            [weak self] _ in
            Task { @MainActor [weak self] in
                self?.interrupt(VoiceIssue.interrupted, token: token)
            }
        }
        observers.append(observer)
    }

    private func interrupt(_ reason: VoiceIssue, token: UUID) {
        guard turn.accepts(token) else { return }
        let early = turn.deliver(.failure(reason), for: token)
        endCapture()
        releaseRecognition()
        if early { onInterruption?(reason) }
    }

    private func endCapture() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        watchdog?.cancel()
        watchdog = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        sink?.close()
        sink = nil
        #if os(iOS)
        if activatedAudio {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            activatedAudio = false
        }
        #endif
    }

    private func releaseRecognition() {
        recognition?.cancel()
        recognition = nil
        recognizer = nil
    }
}
