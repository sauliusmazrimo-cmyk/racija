import Foundation
import AVFoundation
import AudioToolbox
import UserNotifications

/// STOP signalas: garsus pavojaus tonas, vibracija ir pranešimas užrakintame ekrane.
final class Alarm {
    private var player: AVAudioPlayer?
    private var vibTimer: Timer?

    private lazy var sound: Data = Tone.wav(seconds: 4, volume: 0.9) { t in
        // kaitaliojasi 880 / 1175 Hz kas 0,25 s
        let f = Int(t / 0.25) % 2 == 0 ? 880.0 : 1175.0
        return sin(2 * .pi * f * t) > 0 ? 0.8 : -0.8
    }

    func fire(text: String, from: String) {
        stop()
        AudioSessionCfg.reassert()
        player = try? AVAudioPlayer(data: sound)
        player?.volume = 1
        player?.play()
        var n = 0
        vibTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] t in
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            n += 1
            if n >= 5 { t.invalidate(); self?.vibTimer = nil }
        }
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        notify(title: "🚨 " + text, body: from, id: "alarm", sound: true)
        Core.shared.log("STOP: \(text) – \(from)")
    }

    func stop() {
        player?.stop(); player = nil
        vibTimer?.invalidate(); vibTimer = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["alarm"])
    }

    func notify(title: String, body: String, id: String = "cmd", sound: Bool = true) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if sound { c.sound = .default }
        if #available(iOS 15.0, *) { c.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
