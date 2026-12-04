import Foundation
import AVFoundation
import Combine

@MainActor
enum InlineCardSpeechPhase: Equatable {
    case idle, preparing, playing, finished, stopped, failed(String)

    var name: String {
        switch self {
        case .idle: "idle"
        case .preparing: "preparing"
        case .playing: "playing"
        case .finished: "finished"
        case .stopped: "stopped"
        case .failed: "failed"
        }
    }
}

enum InlineCardSpeechMode { case system(rateMultiplier: Float), assistant }

/// Own one per card. Playback is globally exclusive across instances.
@MainActor
final class InlineCardSpeechController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published private(set) var phase: InlineCardSpeechPhase = .idle
    var onUpdate: ((String, String, String?) -> Void)?

    private static weak var current: InlineCardSpeechController?
    var provider: IntelligentCardView.Speech?
    private let audioCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 20
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    static let began = Notification.Name("SeraiCardSpeechBegan")
    static func stopCurrent() { current?.cancel() }
    private let synthesizer = AVSpeechSynthesizer()
    private var requestID = UUID()
    private var component = ""
    private var activeKey: String?
    private var utterance: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    override init() { super.init(); synthesizer.delegate = self }

    func toggle(component: String, text: String, language: String, mode: InlineCardSpeechMode = .system(rateMultiplier: 1)) {
        let key = "\(String(describing: mode))\u{0}\(language)\u{0}\(text)"
        if Self.current === self, self.component == component, activeKey == key,
           phase == .preparing || phase == .playing {
            cancel(phase: .stopped)
            return
        }
        Self.current?.cancel(phase: .stopped)
        cancel(phase: nil)
        NotificationCenter.default.post(name:Self.began,object:nil)
        Self.current = self
        self.component = component
        activeKey = key
        let id = UUID()
        requestID = id
        switch mode {
        case .system(let multiplier):
            setPhase(.preparing)
            let speech = AVSpeechUtterance(string: text)
            guard let voice = AVSpeechSynthesisVoice(language:language) else {
                Self.current = nil
                let message = "设备上没有适合这个语言的朗读声音。"
                setPhase(.failed(message), error:message)
                return
            }
            speech.voice = voice
            speech.rate = AVSpeechUtteranceDefaultSpeechRate * min(max(multiplier, 0.5), 2)
            utterance = speech
            synthesizer.speak(speech)
        case .assistant:
            setPhase(.preparing)
            task = Task { [weak self] in await self?.loadAssistant(text: text, language: language, key: key, id: id) }
        }
    }

    func cancel() { if Self.current === self { cancel(phase:.stopped) } }

    private func cancel(phase next: InlineCardSpeechPhase?) {
        requestID = UUID()
        task?.cancel(); task = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        utterance = nil
        player?.stop(); player = nil
        if Self.current === self { Self.current = nil }
        if let next { setPhase(next) }
    }

    private func setPhase(_ value: InlineCardSpeechPhase, error: String? = nil) {
        phase = value
        onUpdate?(component, value.name, error)
    }

    private func loadAssistant(text: String, language: String, key: String, id: UUID) async {
        do {
            let cacheKey = key as NSString
            let data: Data
            if let cached = audioCache.object(forKey: cacheKey) { data = cached as Data }
            else {
                guard let provider else { throw CardHostError.speechUnavailable }
                let received = try await provider(text, language)
                data = received
                audioCache.setObject(received as NSData, forKey: cacheKey, cost: received.count)
            }
            guard !Task.isCancelled, requestID == id, Self.current === self else { return }
            let audio = try AVAudioPlayer(data: data)
            player = audio
            audio.delegate = self
            guard audio.play() else { throw URLError(.cannotDecodeContentData) }
            setPhase(.playing)
        } catch {
            guard requestID == id, Self.current === self else { return }
            setPhase(.failed(error.localizedDescription), error: error.localizedDescription)
            activeKey = nil
            Self.current = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.utterance.map(ObjectIdentifier.init) == id, Self.current === self else { return }
            self.setPhase(.playing)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completeUtterance(ObjectIdentifier(utterance), cancelled:false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completeUtterance(ObjectIdentifier(utterance), cancelled:true)
    }

    private nonisolated func completeUtterance(_ id:ObjectIdentifier,cancelled:Bool) {
        Task { @MainActor in
            guard self.utterance.map(ObjectIdentifier.init) == id, Self.current === self else { return }
            self.utterance = nil
            Self.current = nil
            self.setPhase(cancelled ? .stopped : .finished)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        completePlayer(ObjectIdentifier(player), error:flag ? nil : "声音播放失败。")
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        completePlayer(ObjectIdentifier(player), error:error?.localizedDescription ?? "声音解码失败。")
    }

    private nonisolated func completePlayer(_ id:ObjectIdentifier,error:String?) {
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == id, Self.current === self else { return }
            self.player = nil
            Self.current = nil
            self.setPhase(error.map(InlineCardSpeechPhase.failed) ?? .finished,error:error)
        }
    }
}
