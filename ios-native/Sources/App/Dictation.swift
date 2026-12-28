import AVFoundation
import Foundation
import Observation
import Speech
import UIKit

/// Диктовка в поле ввода: речь распознаёт iOS (на самом телефоне, если он это умеет),
/// текст дописывается к уже набранному по мере речи. Повторное нажатие — стоп.
@Observable
final class Dictation {
    private(set) var active = false
    /// Почему не получилось начать — показывается над полем ввода.
    var problem: String?

    /// Какая запись идёт. Опоздавшее от прежней — её последний текст и её конец — новой не касается.
    @ObservationIgnored private var run = UUID()
    @ObservationIgnored private var microphone: Microphone?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var field = DictationField("")
    @ObservationIgnored private var watch: [NSObjectProtocol] = []

    deinit {
        microphone?.close()
        watch.forEach(NotificationCenter.default.removeObserver)
    }

    /// Без чтения поля: правку, сделанную во время записи, затрёт следующее слово.
    @MainActor
    func toggle(current: String, update: @escaping (String) -> Void) async {
        var shown = current
        await toggle(read: { shown }, write: { shown = $0; update($0) })
    }

    /// `read` — что сейчас в поле; `nil` — в нём уже другой текст, и продиктованное туда не идёт.
    @MainActor
    func toggle(read: @escaping () -> String?, write: @escaping (String) -> Void) async {
        if active {
            stop()
        } else {
            await start(read: read, write: write)
        }
    }

    @MainActor
    private func start(read: @escaping () -> String?, write: @escaping (String) -> Void) async {
        let run = UUID()
        self.run = run
        problem = nil
        let speech = await withCheckedContinuation { (done: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
        guard self.run == run else { return }
        guard speech == .authorized else {
            problem = "Разрешите распознавание речи: Настройки iPhone → Selene."
            return
        }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard self.run == run else { return }
        guard allowed else {
            problem = "Разрешите доступ к микрофону: Настройки iPhone → Selene."
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU")), recognizer.isAvailable else {
            problem = "Распознавание речи сейчас недоступно."
            return
        }
        guard let text = read() else { return }
        field = DictationField(text)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        // Кнопка отзывается сразу: микрофон включается дольше кадра.
        let microphone = Microphone(request)
        self.microphone = microphone
        active = true
        Haptics.tap()
        let opened = await microphone.open()
        guard self.run == run else { return }
        guard opened, active else {
            finish()
            if !opened { problem = "Не удалось включить микрофон." }
            return
        }
        watchInterruptions()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard let self, self.run == run else { return }
                if let text, !text.isEmpty, let now = read() { write(self.field.hear(text, now: now)) }
                if final || error != nil { self.finish() }
            }
        }
    }

    /// Микрофон выключается сразу, последний кусок текста дойдёт с финальным результатом.
    @MainActor
    func stop() {
        guard active else { return }
        microphone?.mute()
        active = false
        Haptics.tap()
    }

    /// Вопрос отправлен: запись бросается вместе с тем, что ещё не распознано, — иначе опоздавший финал вернул бы
    /// отправленное в поле. Микрофон к этому моменту бывает уже выключен.
    @MainActor
    func cancel() {
        run = UUID()
        guard microphone != nil else { return }
        task?.cancel()
        finish()
    }

    @MainActor
    private func finish() {
        microphone?.close()
        microphone = nil
        task = nil
        watch.forEach(NotificationCenter.default.removeObserver)
        watch = []
        if active { active = false }
    }

    /// Звонок, Siri и уход в фон останавливают звук сами, а кнопка так и горела бы.
    @MainActor
    private func watchInterruptions() {
        let center = NotificationCenter.default
        watch.forEach(center.removeObserver)
        watch = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard kind == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in self?.stop() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            },
        ]
    }
}

/// Микрофон одной записи вместе со звуковой сессией. Их включение и выключение ждут службу звука, поэтому идут не на
/// главном потоке: иначе замирали бы нажатие и складывание капсулы. Очередь одна на все записи — конец прежней не
/// обгоняет начало новой.
private final class Microphone {
    private static let queue = DispatchQueue(label: "llmchat.dictation", qos: .userInitiated)
    private let request: SFSpeechAudioBufferRecognitionRequest
    private var engine: AVAudioEngine?

    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

    func open() async -> Bool {
        await withCheckedContinuation { done in
            Self.queue.async { done.resume(returning: self.start()) }
        }
    }

    /// Запись окончена; звуковую сессию вернёт `close`, когда придёт последний текст.
    func mute() { Self.queue.async { self.halt() } }

    func close() {
        Self.queue.async {
            self.halt()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func start() -> Bool {
        let request = request
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            // На пустом формате `installTap` не бросает ошибку, а роняет приложение.
            guard format.sampleRate > 0, format.channelCount > 0 else { return false }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            self.engine = engine
            return true
        } catch {
            return false
        }
    }

    private func halt() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request.endAudio()
        self.engine = nil
    }
}
