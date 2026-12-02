import Foundation
import UIKit
import WebKit
import AVFoundation
import UserNotifications

/// Programėlės „smegenys“: JS tiltas (Native311), garsas, Bluetooth, vieta, STOP signalai.
/// Viskas vyksta pagrindinėje gijoje.
final class Core: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Core()
    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0" }

    weak var webView: WKWebView?
    let mic = Mic()
    let keep = KeepAlive()
    let loc = Location()
    let alarm = Alarm()
    let voice = NativeVoice()
    lazy var mesh = MeshLink()
    lazy var hud = HudLink()

    private(set) var status = "Paruošta"
    private var seen: [String] = []
    private var seenSet = Set<String>()
    private var logLines: [String] = []

    // fono diagnostika
    private var bgSince: Date?
    private var lastBeat = Date()
    private var bgBeats = 0
    private var maxGap: TimeInterval = 0

    func boot() {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        AudioSessionCfg.configure()
        RemotePTT.shared.setup()
        mesh.onText = { [weak self] text, _ in self?.handleMeshText(text) }
        mesh.onStatus = { [weak self] in self?.js("window.nativeMeshStatus&&nativeMeshStatus()") }
        hud.onStatus = { [weak self] in self?.js("window.nativeHudStatus&&nativeHudStatus()") }
        hud.onButton = { [weak self] down in self?.ptt(down ? "down" : "up") }
        mic.onFrame = { [weak self] d in
            guard let self = self else { return }
            if self.voice.transmitting { self.voice.sendAudio(d) }
            else { self.js("window.nativeMic&&nativeMic('\(d.base64EncodedString())')") }
        }
        PTT.shared.setup()
        mic.onError = { [weak self] msg in
            self?.log("Mikrofonas: \(msg)")
            self?.js("window.nativeUpdateStatus&&nativeUpdateStatus(\(Core.q("Mikrofonas: " + msg)))")
        }
        log("Paleista, iOS \(UIDevice.current.systemVersion)")
    }

    // MARK: - pagalbinės
    func js(_ s: String) {
        if Thread.isMainThread { webView?.evaluateJavaScript(s, completionHandler: nil) }
        else { DispatchQueue.main.async { self.webView?.evaluateJavaScript(s, completionHandler: nil) } }
    }

    /// Saugi JS eilutė (su kabutėmis).
    static func q(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]),
              var t = String(data: d, encoding: .utf8) else { return "''" }
        t.removeFirst(); t.removeLast()
        return t
    }

    func log(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        logLines.append("\(f.string(from: Date())) \(s)")
        if logLines.count > 120 { logLines.removeFirst(logLines.count - 120) }
        NSLog("311: %@", s)
    }

    private func str(_ a: [Any], _ i: Int) -> String {
        guard i < a.count else { return "" }
        if let s = a[i] as? String { return s }
        if let n = a[i] as? NSNumber { return n.stringValue }
        return ""
    }
    private func int(_ a: [Any], _ i: Int) -> Int { i < a.count ? ((a[i] as? NSNumber)?.intValue ?? Int(str(a, i)) ?? 0) : 0 }
    private func bool(_ a: [Any], _ i: Int) -> Bool { i < a.count ? ((a[i] as? NSNumber)?.boolValue ?? (str(a, i) == "true")) : false }

    func markSeen(_ id: String) -> Bool {
        if id.isEmpty { return true }
        if seenSet.contains(id) { return false }
        seenSet.insert(id); seen.append(id)
        if seen.count > 200 { seenSet.remove(seen.removeFirst()) }
        return true
    }

    func ptt(_ mode: String) { js("window.nativePtt&&nativePtt('\(mode)')") }

    // MARK: - sinchroniniai kvietimai: grąžina JSON tekstą
    func sync(_ m: String, _ a: [Any]) -> String {
        func b(_ v: Bool) -> String { v ? "true" : "false" }
        switch m {
        case "isNative": return "true"
        case "platform": return Core.q("ios")
        case "version": return Core.q("ios.1.0.999999")   // iPhone versija atnaujinama per kompiuterį
        case "deviceId": return Core.q("i:" + (UIDevice.current.identifierForVendor?.uuidString ?? ""))
        case "clipboardText": return Core.q(UIPasteboard.general.string ?? "")
        case "markSeen": return b(markSeen(str(a, 0)))
        case "meshSend":
            _ = markSeen(str(a, 1))
            return b(mesh.send(str(a, 0)))
        case "meshInfo": return Core.q(mesh.infoJSON())
        case "meshDevices": return Core.q(mesh.devicesJSON())
        case "hudInfo": return Core.q(hud.infoJSON())
        case "hudSend": return b(hud.send(str(a, 0)))
        case "locationOk": return b(loc.authorized)
        case "compassStart": loc.startHeading(); return "true"
        case "diag": return Core.q(diagText())
        default:
            log("Nežinomas sinchroninis kvietimas: \(m)")
            return "null"
        }
    }

    // MARK: - asinchroniniai kvietimai
    func call(_ m: String, _ a: [Any]) {
        switch m {
        case "heartbeat": beat()
        case "alarm", "alarmId": alarm.fire(text: str(a, 0), from: str(a, 1))
        case "alarmStop": alarm.stop()
        case "audioIdle": break
        case "requestLocation": loc.requestAuth()
        case "installUpdate":
            js("window.nativeUpdateStatus&&nativeUpdateStatus('iPhone programėlė atnaujinama per kompiuterį (xtool install)')")
        case "meshRequestPerm": mesh.ensureManager()
        case "meshConnect": mesh.connect(str(a, 0))
        case "meshDisconnect": mesh.disconnect()
        case "meshSetChannel": mesh.setChannel(int(a, 0))
        case "openBtSettings":
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        case "hudScan": hud.scan()
        case "hudConnect": hud.connect(str(a, 0))
        case "hudDisconnect": hud.disconnect()
        case "compassStop": loc.stopHeading()
        case "setStatus": setStatus(str(a, 0))
        case "exitApp": break   // iOS programėlės pačios neužsidaro
        case "micStart": mic.start(noisy: bool(a, 0))
        case "micStop": mic.stop()
        case "geoWatch": loc.setWatch(bool(a, 0))
        case "geoOnce": loc.once()
        case "log": log(str(a, 0))
        case "pttJoin":
            voice.setCreds(json: str(a, 0))
            if let ch = voice.creds?.ch { PTT.shared.join(ch) }
            if let t = PTT.shared.token { js("window.nativePttToken&&nativePttToken('\(t)')") }
        case "pttLeave":
            PTT.shared.leave()
            voice.clearCreds()
        default: log("Nežinomas kvietimas: \(m)")
        }
    }

    private func setStatus(_ s: String) {
        guard !s.isEmpty, s != status else { return }
        status = s
        let inChannel = s.hasPrefix("#")
        keep.set(active: inChannel && PTT.shared.joinedUUID == nil)
        RemotePTT.shared.update(status: s, active: inChannel)
    }

    // MARK: - Push to Talk
    /// Ar puslapis gyvas (siunčia gyvybės ženklą kas sekundę)
    var pageAlive: Bool { Date().timeIntervalSince(lastBeat) < 2.5 }

    func pttChanged() {
        keep.set(active: status.hasPrefix("#") && PTT.shared.joinedUUID == nil)
    }

    /// Sisteminis PTT mygtukas (užrakintas ekranas, Dynamic Island, ausinės)
    func systemTx(begin: Bool) {
        if pageAlive && !voice.wantTx {
            ptt(begin ? "down" : "up")
        } else if begin {
            log("Kalbama per foninį ryšį")
            voice.startTx()
        } else {
            voice.stopTx()
        }
    }

    func pttAudio(active: Bool) {
        log("PTT garsas: \(active ? "įjungtas" : "išjungtas")")
        if active, voice.transmitting, !mic.running { mic.start(noisy: false) }
        if !active { if voice.wantTx { voice.stopTx() }; voice.player.stop() }
    }

    func remoteTalkPush(from: String) {
        log("Pabudimas: kalba \(from)")
        if !pageAlive { voice.connect() }
    }

    // MARK: - LoRa žinutės
    private static let msgRe = try! NSRegularExpression(pattern: "^(🚨|📢)\\s*(.+?)\\s+·\\s+(.+?)\\s+#([0-9a-z]{6})$")
    private static let minMod = 36 * 36 * 36 * 36

    private func stale(_ id: String) -> Bool {
        guard let minute = Int(String(id.prefix(4)), radix: 36) else { return false }
        let now = Int(Date().timeIntervalSince1970 / 60) % Core.minMod
        let diff = ((now - minute) % Core.minMod + Core.minMod) % Core.minMod
        return diff > 3 && diff < Core.minMod - 3
    }

    private func handleMeshText(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = text as NSString
        var alarmOn = false, cmd = "", who = "", id = ""
        if let m = Core.msgRe.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            alarmOn = ns.substring(with: m.range(at: 1)) == "🚨"
            cmd = ns.substring(with: m.range(at: 2)); who = ns.substring(with: m.range(at: 3)); id = ns.substring(with: m.range(at: 4))
            if stale(id) { return }
        } else if text.hasPrefix("🚨") || text.hasPrefix("📢") {
            alarmOn = text.hasPrefix("🚨")
            cmd = String(text.dropFirst()).trimmingCharacters(in: .whitespaces); who = "LoRa"
        } else {
            _ = hud.send("M|" + text.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ") + "|LoRa")
            return
        }
        if !markSeen(id) { return }
        if alarmOn { alarm.fire(text: cmd, from: who + " · LoRa") } else { alarm.notify(title: "📢 " + cmd, body: who + " · LoRa") }
        js("window.nativeMesh&&nativeMesh(\(Core.q(text)),\(alarmOn))")
    }

    // MARK: - fono diagnostika
    private func beat() {
        let now = Date()
        if bgSince != nil {
            maxGap = max(maxGap, now.timeIntervalSince(lastBeat))
            bgBeats += 1
        }
        lastBeat = now
    }

    func phaseChanged(active: Bool, background: Bool) {
        if background && bgSince == nil {
            bgSince = Date(); bgBeats = 0; maxGap = 0; lastBeat = Date()
            log("Į foną")
        } else if active, let since = bgSince {
            let total = Date().timeIntervalSince(since)
            maxGap = max(maxGap, Date().timeIntervalSince(lastBeat))
            bgSince = nil
            let msg = String(format: "Fone %.0f s: puslapis veikė ~%d s, ilgiausia pertrauka %.0f s", total, bgBeats, maxGap)
            log(msg)
            if total > 15 { js("window.nativeUpdateStatus&&nativeUpdateStatus(\(Core.q(msg)))") }
        }
        if active {
            AudioSessionCfg.reassert()
            if voice.active && !voice.wantTx { voice.disconnect(); PTT.shared.setRemote(nil) }
        }
    }

    private func diagText() -> String {
        let s = AVAudioSession.sharedInstance()
        let route = s.currentRoute.outputs.map { $0.portName }.joined(separator: ", ")
        return (["Garsas: \(s.category.rawValue) / \(route)", "Būsena: \(status)"] + logLines.suffix(40)).joined(separator: "\n")
    }

    // MARK: - pranešimai rodomi ir atidarius programėlę
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) {
        h([.banner, .sound, .list])
    }
}
