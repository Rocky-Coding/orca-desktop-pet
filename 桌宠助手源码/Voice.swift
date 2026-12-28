import Foundation
import AVFoundation
import Speech

/// One local-only dictation session. Nothing requests permission or opens the
/// microphone before the user clicks. All state transitions happen on main.
final class LocalVoiceInput {
    enum Phase {
        case idle, authorizing, listening, finishing
    }
    var changed: ((Phase, String?) -> Void)?
    var transcribed: ((String) -> Void)?
    private(set) var phase: Phase = .idle
    private var token = 0
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var deadline: DispatchWorkItem?
    private var hasText = false
    private let fallback = "本地中文识别不可用，可改用系统听写"

    private func change(_ phase: Phase, _ message: String? = nil) {
        self.phase = phase
        changed?(phase, message)
    }

    func start() {
        guard phase == .idle else { return }
        token &+= 1
        let id = token
        hasText = false
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            finish(fallback)
            return
        }
        change(.authorizing, "正在准备本机中文听写…")
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: checkMicrophone(id)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] status in
                DispatchQueue.main.async {
                    guard let self, self.token == id else { return }
                    if status == .authorized { self.checkMicrophone(id) }
                    else { self.finish("未获语音识别权限，可改用系统听写") }
                }
            }
        default: finish("未获语音识别权限，可改用系统听写")
        }
    }

    private func checkMicrophone(_ id: Int) {
        guard token == id else { return }
        guard let local = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              local.supportsOnDeviceRecognition, local.isAvailable else {
            finish(fallback)
            return
        }
        recognizer = local
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin(id)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.token == id else { return }
                    if granted { self.begin(id) }
                    else { self.finish("请在系统设置中允许麦克风访问") }
                }
            }
        default: finish("请在系统设置中允许麦克风访问")
        }
    }

    private func begin(_ id: Int) {
        guard token == id, let recognizer else { return }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            finish("麦克风暂不可用，可改用系统听写")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        self.request = request
        self.engine = engine
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            DispatchQueue.main.async {
                guard let self, self.token == id else { return }
                if let text, !text.isEmpty {
                    self.hasText = true
                    self.transcribed?(text)
                }
                if final || failed {
                    self.finish(failed && !self.hasText ? self.fallback : self.endNote)
                }
            }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            finish("麦克风启动失败，可改用系统听写")
            return
        }
        schedule(after: 55) { [weak self] in self?.stop() }
        change(.listening, "正在听写，点停止后可编辑文字")
    }

    private var endNote: String {
        hasText ? "听写已填入草稿，确认后再发送" : "没有听清，请重试或使用系统听写"
    }

    private func schedule(after seconds: TimeInterval, _ action: @escaping () -> Void) {
        deadline?.cancel()
        let id = token
        let item = DispatchWorkItem { [weak self] in
            guard self?.token == id else { return }
            action()
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// End capture immediately, allowing the final partial to settle.
    func stop() {
        guard phase == .listening else { cancel(); return }
        stopCapture()
        schedule(after: 1.6) { [weak self] in
            guard let self else { return }
            self.finish(self.endNote)
        }
        change(.finishing, "正在整理听写文字…")
    }

    func cancel() {
        if phase != .idle { finish(nil) }
    }

    private func stopCapture() {
        guard let active = engine else { return }
        engine = nil
        active.stop()
        active.inputNode.removeTap(onBus: 0)
        request?.endAudio()
    }

    private func finish(_ message: String?) {
        token &+= 1  // Ignore permission responses and transcripts after hide.
        deadline?.cancel()
        deadline = nil
        stopCapture()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        change(.idle, message)
    }

    deinit {
        deadline?.cancel()
        stopCapture()
        task?.cancel()
    }
}
