import Cocoa
import Speech
import AVFoundation

// MARK: - Listening: hold the mascot to dictate, or call the assistant by name ("Viernes, ¿cómo vas?")
//
// One microphone tap feeds Apple's speech recognizer (on the Mac itself when it can, so no audio
// leaves it). Holding the mascot gives a dictation; the assistant listens all the time for its name
// and takes what follows as a command, once you pause.

final class SpeechListener {
    /// What was heard so far: (text, is it for the assistant). nil when nothing is being heard.
    var onHeard: ((String, Bool)?) -> Void = { _ in }
    /// The assistant was called: what followed its name.
    var onCommand: (String) -> Void = { _ in }
    /// A dictation ended: everything said while holding.
    var onDictation: (String) -> Void = { _ in }

    /// The assistant listens for its name while this is on.
    private(set) var wakeOn = false
    private var holding = false
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var text = ""
    private var pauseTimer: Timer?
    private var restartTimer: Timer?
    private var heardName = false
    private var armedUntil = 0.0          // said only the name: the next words are the command
    private var generation = 0            // results from a task we've moved on from are ignored

    var name: String { UserDefaults.standard.string(forKey: "assistant.name") ?? "Viernes" }

    init() {
        // The transcript keeps what the microphone caught of its own voice ("…soy Viernes, llámame
        // por mi nombre"): once it's done speaking, start a fresh one, or that would be taken as a command.
        NotificationCenter.default.addObserver(forName: Voice.didFinishSpeaking, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.wakeOn, !self.holding else { return }
            self.startTask()
        }
    }

    static var authorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Asks for speech recognition and the microphone (macOS shows its own prompts, once).
    static func authorize(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            guard st == .authorized else { DispatchQueue.main.async { done(false) }; return }
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        }
    }

    // MARK: Modes

    func setWake(_ on: Bool) {
        guard on != wakeOn else { return }
        wakeOn = on
        if on { if !holding { startTask() } } else if !holding { stopAll() }
    }

    func startHold() {
        holding = true
        startTask()
        onHeard(("", false))
    }

    /// Let go: waits a moment for the last words, then hands the dictation over.
    func endHold() {
        guard holding else { return }
        holding = false
        request?.endAudio()
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.generation == gen else { return }
            let said = self.text.trimmingCharacters(in: .whitespaces)
            self.onHeard(nil)
            if !said.isEmpty { self.onDictation(said) }
            if self.wakeOn { self.startTask() } else { self.stopAll() }
        }
    }

    // MARK: Recognition

    private func startTask() {
        let es = Voice.language == "es"
        let locale = Locale(identifier: es ? "es-MX" : "en-US")
        if recognizer?.locale != locale { recognizer = SFSpeechRecognizer(locale: locale) }
        guard let recognizer, recognizer.isAvailable, Self.authorized else { return }
        task?.cancel()
        generation += 1
        let gen = generation
        text = ""
        heardName = false
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }   // no audio leaves the Mac
        request = req
        startEngine()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                if let result { self.heard(result.bestTranscription.formattedString) }
                if error != nil || result?.isFinal == true, !self.holding, self.wakeOn {
                    self.restartSoon()
                }
            }
        }
        // A recognition runs about a minute at most: start a fresh one before then.
        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            guard let self, !self.holding, self.wakeOn, !self.heardName else { return }
            self.startTask()
        }
    }

    private func restartSoon() {
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.generation == gen, self.wakeOn, !self.holding else { return }
            self.startTask()
        }
    }

    private func startEngine() {
        if engine?.isRunning == true { return }
        let e = AVAudioEngine()
        let input = e.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }
        e.prepare()
        do { try e.start(); engine = e } catch { input.removeTap(onBus: 0) }
    }

    private func stopAll() {
        generation += 1
        task?.cancel(); task = nil
        request = nil
        restartTimer?.invalidate(); pauseTimer?.invalidate()
        if let e = engine { e.inputNode.removeTap(onBus: 0); e.stop() }
        engine = nil
        onHeard(nil)
    }

    /// Keeps listening without the name for a while (after an answer: the conversation goes on).
    func listenFreely(for seconds: Double = 8) {
        guard wakeOn, !holding else { return }
        armedUntil = CACurrentMediaTime() + seconds
        startTask()   // fresh: nothing it heard while speaking
        onHeard(("", true))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.heardName, CACurrentMediaTime() >= self.armedUntil else { return }
            self.onHeard(nil)
        }
    }

    private func heard(_ said: String) {
        if Voice.speaking && !holding { return }   // its own voice
        text = said
        if holding { onHeard((said, false)); return }
        // Listening for the name: what comes after it (or anything, right after the name alone) is the command.
        let armed = CACurrentMediaTime() < armedUntil
        guard let command = armed ? said : Self.after(name: name, in: said) else { return }
        if !heardName {
            heardName = true
            NSSound(named: "Tink")?.play()
        }
        onHeard((command, true))
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: false) { [weak self] _ in self?.paused(command) }
    }

    /// A pause after the name: act on what was said, then listen afresh.
    private func paused(_ command: String) {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        onHeard(nil)
        if c.isEmpty {
            Voice.say(Voice.language == "es" ? "¿Sí?" : "Yes?", force: true) { [weak self] in self?.listenFreely(for: 6) }
        } else {
            armedUntil = 0
            onCommand(c)
        }
        if wakeOn && !holding { startTask() }
    }

    /// The words after the last time the name was said ("Viernes, ¿cómo vas?" → "¿cómo vas?"), or nil.
    static func after(name: String, in text: String) -> String? {
        let fold = { (s: String) in s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let t = fold(text), n = fold(name)
        guard let r = t.range(of: n, options: .backwards) else { return nil }
        // The same characters in the original text (folding keeps the length for Latin letters).
        let offset = t.distance(from: t.startIndex, to: r.upperBound)
        let rest = text.count >= offset ? String(text.dropFirst(offset)) : ""
        return rest.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
    }
}

// MARK: - What the assistant understands

/// Plain keyword matching, no AI. A few questions it answers itself (how it's going, context, plan
/// limit, what Claude said, sessions), yes / no while Claude asks, stop; anything else is a message
/// for Claude, typed into the session as you said it ("Viernes, haz commit").
enum AssistantIntent: Equatable {
    case status, approve, deny, stop, context, usage, readReply, sessions
    case send(String)

    static func parse(_ said: String, waiting: Bool = false) -> AssistantIntent {
        let t = said.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let plain = words.joined(separator: " ")
        func starts(_ list: [String]) -> Bool { list.contains { plain.hasPrefix($0 + " ") || plain == $0 } }
        func exactly(_ list: [String]) -> Bool { list.contains(plain) }
        func has(_ list: [String]) -> Bool { list.contains { plain.contains($0) } }
        let message = said.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))

        if words.isEmpty { return .status }
        // "dile que corra los tests" / "tell it to run the tests": what follows goes to Claude.
        for verb in ["dile que", "dile", "pidele que", "pidele", "escribele que", "escribele", "tell it to", "tell claude to",
                     "tell it", "tell claude", "ask it to", "ask claude to"] where plain.hasPrefix(verb + " ") {
            let rest = message.split(separator: " ", maxSplits: verb.split(separator: " ").count, omittingEmptySubsequences: true)
            if rest.count > verb.split(separator: " ").count { return .send(String(rest.last!)) }
        }
        // Yes / no only mean something while Claude asks, and only said short ("sí", "dale, apruébalo").
        if waiting, words.count <= 3 {
            if starts(["si", "dale", "aprueba", "apruebalo", "permite", "permitelo", "acepta", "aceptalo", "ok", "okay",
                       "yes", "approve", "allow", "adelante", "hazlo"]) { return .approve }
            if starts(["no", "rechaza", "rechazalo", "deniega", "niega", "deny", "reject", "nope"]) { return .deny }
        }
        if exactly(["para", "parale", "alto", "frena", "stop", "cancela", "cancel"]) || starts(["detente", "deten", "detenlo"]) { return .stop }
        if has(["cuanto contexto", "contexto llevo", "contexto usado", "contexto queda", "how much context", "context left"]) { return .context }
        if has(["limite", "cuota", "cuanto uso", "uso del plan", "how much usage", "usage limit", "my limit"]) { return .usage }
        if has(["que dijo", "que respondio", "leeme", "ultima respuesta", "what did it say", "what did claude say", "read me"]) { return .readReply }
        if has(["cuantas sesiones", "how many sessions"]) { return .sessions }
        if has(["como vas", "como va", "en que vas", "que haces", "que estas haciendo", "estado", "progreso",
                "how is it going", "hows it going", "how are you doing", "status"]) { return .status }
        return .send(message)
    }
}
