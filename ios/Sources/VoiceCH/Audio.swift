import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Garso sesija: kalbėjimas + garsiakalbis + Bluetooth ausinės, veikia fone.
enum AudioSessionCfg {
    static func configure() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default,
                              options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        } catch {
            Core.shared.log("Garso sesija: \(error.localizedDescription)")
        }
        s.requestRecordPermission { ok in
            DispatchQueue.main.async { Core.shared.log("Mikrofono leidimas: \(ok ? "yra" : "NĖRA")") }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            Core.shared.log("Garso pertraukimas: \(type == .began ? "pradžia" : "pabaiga")")
            if type == .ended { reassert(); Core.shared.keep.resume() }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
            let out = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portName }.joined(separator: ", ")
            Core.shared.log("Garso kelias: \(out)")
        }
    }

    /// WebKit kartais pakeičia kategoriją – grąžinam savąją.
    static func reassert() {
        // fone su Push to Talk garso sesiją valdo iOS – neliečiam
        if PTT.shared.joinedUUID != nil && UIApplication.shared.applicationState != .active { return }
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord {
            Core.shared.log("Kategorija buvo \(s.category.rawValue) – atstatoma")
            try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        }
        try? s.setActive(true)
    }
}

/// Mikrofonas: 16 kHz, G.711 mu-law (kaip naršyklės versijoje), siunčiama į puslapį base64 gabalais.
final class Mic {
    var onFrame: ((Data) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pending = [UInt8]()
    private(set) var running = false
    private var gain: Float = 1

    func start(noisy: Bool) {
        gain = noisy ? 2.2 : 1.6
        if running { return }
        AudioSessionCfg.reassert()
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else {
            onError?("nėra įvesties (\(inFmt.sampleRate) Hz)"); return
        }
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else { onError?("konverteris"); return }
        if inFmt.channelCount > 1 { conv.channelMap = [0] }
        converter = conv
        pending.removeAll()
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [weak self] buf, _ in
            self?.process(buf)
        }
        do {
            engine.prepare()
            try engine.start()
            running = true
            Core.shared.log("Mikrofonas įjungtas (\(Int(inFmt.sampleRate)) Hz, \(UIApplication.shared.applicationState == .background ? "fone" : "ekrane"))")
        } catch {
            input.removeTap(onBus: 0)
            onError?(error.localizedDescription)
        }
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        flush(force: true)
    }

    private func process(_ buf: AVAudioPCMBuffer) {
        guard let conv = converter else { return }
        let ratio = outFmt.sampleRate / buf.format.sampleRate
        let cap = AVAudioFrameCount(Double(buf.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        guard err == nil, let p = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        var bytes = [UInt8](); bytes.reserveCapacity(n)
        for i in 0..<n {
            let v = max(-32767, min(32767, Float(p[i]) * gain))
            bytes.append(Mic.linToMu(Int32(v)))
        }
        DispatchQueue.main.async {
            self.pending.append(contentsOf: bytes)
            self.flush(force: false)
        }
    }

    /// ~64 ms gabalai (1024 mėginiai)
    private func flush(force: Bool) {
        while pending.count >= 1024 || (force && !pending.isEmpty) {
            let n = min(1024, pending.count)
            let chunk = Data(pending.prefix(n))
            pending.removeFirst(n)
            onFrame?(chunk)
        }
    }

    static func linToMu(_ sample: Int32) -> UInt8 {
        var s = sample
        let sign: Int32 = (s >> 8) & 0x80
        if sign != 0 { s = -s }
        if s > 32635 { s = 32635 }
        s += 0x84
        var exp: Int32 = 7
        var mask: Int32 = 0x4000
        while (s & mask) == 0 && exp > 0 { exp -= 1; mask >>= 1 }
        let mant = (s >> (exp + 3)) & 0x0F
        return UInt8(truncatingIfNeeded: ~(sign | (exp << 4) | mant))
    }
}

/// Tylus garsas, kol esi kanale: iOS laiko programėlę gyvą fone
/// ir ausinių / Bluetooth mygtukai ateina į ją.
final class KeepAlive {
    private var player: AVAudioPlayer?
    private(set) var active = false

    func set(active on: Bool) {
        guard on != active else { return }
        active = on
        if on { resume() } else { player?.stop(); Core.shared.log("Fono palaikymas išjungtas") }
    }

    func resume() {
        guard active else { return }
        if player == nil {
            player = try? AVAudioPlayer(data: Tone.wav(seconds: 2, volume: 0.0001) { _ in 0 })
            player?.numberOfLoops = -1
            player?.volume = 0.01
        }
        AudioSessionCfg.reassert()
        if player?.isPlaying != true {
            player?.play()
            Core.shared.log("Fono palaikymas įjungtas")
        }
    }
}

/// Ausinių / Bluetooth mygtukas kaip PTT: paspaudimas – pradėti kalbėti, kitas paspaudimas – baigti.
final class RemotePTT {
    static let shared = RemotePTT()
    private var talking = false

    func setup() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let c = MPRemoteCommandCenter.shared()
        for cmd in [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand, c.nextTrackCommand, c.previousTrackCommand] {
            cmd.isEnabled = true
            cmd.addTarget { [weak self] _ in self?.press(); return .success }
        }
    }

    private func press() {
        talking.toggle()
        Core.shared.ptt(talking ? "down" : "up")
    }

    func update(status: String, active: Bool) {
        if !active { talking = false }
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: "311 VoiceCH",
            MPMediaItemPropertyArtist: status,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = active ? info : nil
        MPNowPlayingInfoCenter.default().playbackState = active ? .playing : .stopped
    }
}

/// WAV generatorius (16 bit mono 16 kHz).
enum Tone {
    static func wav(seconds: Double, volume: Double, sampleRate: Int = 16000, _ f: (Double) -> Double) -> Data {
        let n = Int(seconds * Double(sampleRate))
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 2)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(n * 2))
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Double(sampleRate)
            samples[i] = Int16(max(-1, min(1, f(t) * volume)) * 32767)
        }
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
