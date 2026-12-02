import Foundation
import AVFoundation
import CryptoKit
import CommonCrypto
import Security

/// Foninis balso ryšys: kai iOS užmigdo puslapį, programėlė pati prisijungia prie kanalo
/// (nematoma narių sąraše), groja priimamą balsą ir gali kalbėti iš užrakinto ekrano.
final class NativeVoice: NSObject {
    struct Creds: Codable { var ch: String; var join: String; var pw: String?; var e2: Bool }

    private(set) var creds: Creds?
    private var task: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .default)
    private var key: SymmetricKey?
    private var joined = false
    private(set) var wantTx = false
    private var granted = false
    private var remoteTalking = false
    private var idleTimer: Timer?
    let player = VoicePlayer()

    var active: Bool { task != nil }
    var transmitting: Bool { wantTx && granted }

    override init() {
        super.init()
        if let d = Keychain.get("vc.creds"), let c = try? JSONDecoder().decode(Creds.self, from: d) { creds = c }
    }

    func setCreds(json: String) {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ch = o["ch"] as? String, let join = o["join"] as? [String: Any],
              let jd = try? JSONSerialization.data(withJSONObject: join), let js = String(data: jd, encoding: .utf8) else { return }
        let c = Creds(ch: ch, join: js, pw: o["pw"] as? String, e2: (o["e2"] as? Bool) ?? false)
        if c.ch != creds?.ch || c.pw != creds?.pw { key = nil }
        creds = c
        if let e = try? JSONEncoder().encode(c) { Keychain.set("vc.creds", e) }
    }

    func clearCreds() {
        disconnect()
        creds = nil; key = nil
        Keychain.delete("vc.creds")
    }

    // MARK: - ryšys
    func connect() {
        touch()
        guard task == nil, let c = creds else { return }
        if c.e2 && key == nil, let pw = c.pw { key = NativeVoice.deriveKey(channel: c.ch, password: pw) }
        var url = BASE_URL
        url.appendPathComponent("ws")
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        comps.scheme = "wss"
        let t = session.webSocketTask(with: comps.url!)
        task = t; joined = false
        t.resume()
        if var j = (try? JSONSerialization.jsonObject(with: Data(c.join.utf8))) as? [String: Any] {
            j["listen"] = true
            sendJSON(j)
        }
        receive(t)
        Core.shared.log("Foninis ryšys: jungiamasi prie #\(c.ch)")
    }

    func disconnect() {
        idleTimer?.invalidate(); idleTimer = nil
        if transmitting { sendJSON(["t": "stop"]) }
        wantTx = false; granted = false; remoteTalking = false
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil; joined = false
        player.stop()
    }

    /// Atsijungia po 45 s tylos (kad nebūtų dviejų jungčių, kai puslapis vėl gyvas).
    private func touch() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
            guard let self = self, !self.wantTx, !self.remoteTalking else { self?.touch(); return }
            Core.shared.log("Foninis ryšys: tyla – atsijungta")
            self.disconnect()
        }
    }

    private func sendJSON(_ o: [String: Any]) {
        guard let t = task, let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) else { return }
        t.send(.string(s)) { _ in }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] r in
            DispatchQueue.main.async {
                guard let self = self, self.task === t else { return }
                switch r {
                case .failure(let e):
                    Core.shared.log("Foninis ryšys nutrūko: \(e.localizedDescription)")
                    self.task = nil; self.joined = false; self.granted = false
                    if self.remoteTalking { self.remoteTalking = false; PTT.shared.setRemote(nil) }
                    if self.wantTx { self.wantTx = false; PTT.shared.leaveTxIfNeeded() }
                case .success(let msg):
                    switch msg {
                    case .data(let d): self.onAudio(d)
                    case .string(let s): self.onText(s)
                    @unknown default: break
                    }
                    self.receive(t)
                }
            }
        }
    }

    private func onText(_ s: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any], let typ = o["t"] as? String else { return }
        switch typ {
        case "joined":
            joined = true
            Core.shared.log("Foninis ryšys: kanale")
            if wantTx { sendJSON(["t": "start"]) }
        case "start":
            remoteTalking = true; touch()
            PTT.shared.setRemote((o["from"] as? String) ?? "Racija")
        case "stop":
            remoteTalking = false; touch()
            PTT.shared.setRemote(nil)
        case "granted":
            granted = true
            Core.shared.mic.start(noisy: false)
        case "busy":
            Core.shared.log("Kanalas užimtas: \(o["by"] as? String ?? "")")
            wantTx = false
            PTT.shared.leaveTxIfNeeded()
        case "error":
            Core.shared.log("Foninis ryšys klaida: \(o["msg"] as? String ?? "")")
        default: break
        }
    }

    private func onAudio(_ d: Data) {
        var mu = d
        if creds?.e2 == true {
            guard let k = key, d.count > 28, let box = try? AES.GCM.SealedBox(combined: d),
                  let plain = try? AES.GCM.open(box, using: k) else { return }
            mu = plain
        }
        player.play(mu)
    }

    // MARK: - kalbėjimas iš užrakinto ekrano
    func startTx() {
        wantTx = true; granted = false
        if task == nil { connect() } else if joined { sendJSON(["t": "start"]) }
        touch()
    }

    func stopTx() {
        guard wantTx else { return }
        Core.shared.mic.stop()
        if granted { sendJSON(["t": "stop"]) }
        wantTx = false; granted = false
        touch()
    }

    func sendAudio(_ mu: Data) {
        guard transmitting, let t = task else { return }
        var out = mu
        if creds?.e2 == true {
            guard let k = key, let sealed = try? AES.GCM.seal(mu, using: k), let comb = sealed.combined else { return }
            out = comb
        }
        t.send(.data(out)) { _ in }
    }

    /// Tas pats kaip naršyklėje: PBKDF2-SHA256(slaptažodis, „311vc-e2ee:kanalas“, 150000) → 64 B, turinio raktas – antroji pusė.
    static func deriveKey(channel: String, password: String) -> SymmetricKey? {
        let pw = Array(password.utf8), salt = Array(("311vc-e2ee:" + channel).utf8)
        var out = [UInt8](repeating: 0, count: 64)
        let rc = pw.withUnsafeBufferPointer { p in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: Int8.self), p.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 150_000, &out, 64)
        }
        guard rc == kCCSuccess else { return nil }
        return SymmetricKey(data: Data(out[32..<64]))
    }
}

/// Priimamo balso grotuvas (mu-law 16 kHz).
final class VoicePlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let fmt = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    private static let table: [Float] = (0..<256).map { i in
        let u = ~UInt8(i)
        var t = (Int(u & 0x0F) << 3) + 0x84
        t <<= Int((u & 0x70) >> 4)
        return Float((u & 0x80) != 0 ? (0x84 - t) : (t - 0x84)) / 32768
    }

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
    }

    func play(_ mu: Data) {
        if !engine.isRunning {
            do { engine.prepare(); try engine.start() } catch { Core.shared.log("Grotuvas: \(error.localizedDescription)"); return }
        }
        if !node.isPlaying {
            // ~150 ms pagalvė prieš pirmą gabalą
            if let pad = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 2400) { pad.frameLength = 2400; node.scheduleBuffer(pad) }
            node.play()
        }
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(mu.count)),
              let ch = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(mu.count)
        var i = 0
        for b in mu { ch[i] = VoicePlayer.table[Int(b)]; i += 1 }
        node.scheduleBuffer(buf)
    }

    func stop() {
        node.stop()
        if engine.isRunning { engine.stop() }
    }
}

/// Paprastas raktų pakabukas (Keychain) slaptažodžiui saugoti.
enum Keychain {
    private static func q(_ k: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "lt.voicech311", kSecAttrAccount as String: k]
    }
    static func set(_ k: String, _ d: Data) {
        SecItemDelete(q(k) as CFDictionary)
        var a = q(k); a[kSecValueData as String] = d
        a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(a as CFDictionary, nil)
    }
    static func get(_ k: String) -> Data? {
        var a = q(k); a[kSecReturnData as String] = true; a[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        return SecItemCopyMatching(a as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func delete(_ k: String) { SecItemDelete(q(k) as CFDictionary) }
}
