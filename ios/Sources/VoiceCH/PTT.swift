import Foundation
import UIKit
import AVFoundation
import CryptoKit
import PushToTalk

/// Apple Push to Talk: sisteminis racijos mygtukas užrakintame ekrane ir pabudimas,
/// kai kanale kas nors pradeda kalbėti (serveris siunčia „pushtotalk“ pranešimą).
/// Veikia tik su mokamu Apple Developer (TestFlight) – nemokamoje versijoje tiesiog neprieinama.
final class PTT: NSObject, PTChannelManagerDelegate, PTChannelRestorationDelegate {
    static let shared = PTT()

    private(set) var available = false
    private(set) var token: String?
    private(set) var joinedUUID: UUID?
    private(set) var sessionActive = false
    private var manager: PTChannelManager?
    private var channelName = ""
    private var pendingJoin: String?

    func setup() {
        Task {
            do {
                let m = try await PTChannelManager.channelManager(delegate: self, restorationDelegate: self)
                await MainActor.run {
                    self.manager = m
                    self.available = true
                    Core.shared.log("Push to Talk paruoštas")
                    if let p = self.pendingJoin { self.pendingJoin = nil; self.join(p) }
                }
            } catch {
                await MainActor.run { Core.shared.log("Push to Talk neprieinamas: \(error.localizedDescription)") }
            }
        }
    }

    static func uuid(for name: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(("311vc-ptt:" + name).utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func descriptor(_ name: String) -> PTChannelDescriptor {
        PTChannelDescriptor(name: "#" + name, image: UIImage(named: "AppIcon"))
    }

    // MARK: - valdymas iš programėlės
    func join(_ name: String) {
        guard let m = manager else { pendingJoin = name; return }
        let id = PTT.uuid(for: name)
        if joinedUUID == id { channelName = name; return }
        if let old = joinedUUID {
            pendingJoin = name
            m.leaveChannel(channelUUID: old)
            return
        }
        channelName = name
        UserDefaults.standard.set(name, forKey: "ptt.channel")
        m.requestJoinChannel(channelUUID: id, descriptor: descriptor(name))
    }

    func leave() {
        pendingJoin = nil
        guard let m = manager, let id = joinedUUID else { return }
        m.leaveChannel(channelUUID: id)
    }

    /// Baigti sisteminį kalbėjimą (pvz. kanalas užimtas).
    func leaveTxIfNeeded() {
        guard let m = manager, let id = joinedUUID else { return }
        m.stopTransmitting(channelUUID: id)
    }

    func setRemote(_ name: String?) {
        guard let m = manager, let id = joinedUUID else { return }
        let p = name.map { PTParticipant(name: $0, image: nil) }
        m.setActiveRemoteParticipant(p, channelUUID: id) { err in
            if let e = err { Core.shared.log("PTT dalyvis: \(e.localizedDescription)") }
        }
    }

    // MARK: - PTChannelManagerDelegate
    func channelManager(_ channelManager: PTChannelManager, didJoinChannel channelUUID: UUID, reason: PTChannelJoinReason) {
        DispatchQueue.main.async {
            self.joinedUUID = channelUUID
            if self.channelName.isEmpty { self.channelName = UserDefaults.standard.string(forKey: "ptt.channel") ?? "" }
            Core.shared.log("PTT kanale #\(self.channelName)")
            Core.shared.pttChanged()
        }
    }

    func channelManager(_ channelManager: PTChannelManager, didLeaveChannel channelUUID: UUID, reason: PTChannelLeaveReason) {
        DispatchQueue.main.async {
            if self.joinedUUID == channelUUID { self.joinedUUID = nil }
            Core.shared.log("PTT išėjo iš kanalo")
            if let p = self.pendingJoin { self.pendingJoin = nil; self.join(p) }
            Core.shared.pttChanged()
        }
    }

    func channelManager(_ channelManager: PTChannelManager, failedToJoinChannel channelUUID: UUID, error: Error) {
        DispatchQueue.main.async { Core.shared.log("PTT prisijungti nepavyko: \(error.localizedDescription)") }
    }

    func channelManager(_ channelManager: PTChannelManager, receivedEphemeralPushToken pushToken: Data) {
        let hex = pushToken.map { String(format: "%02x", $0) }.joined()
        DispatchQueue.main.async {
            self.token = hex
            Core.shared.log("PTT raktas gautas")
            Core.shared.js("window.nativePttToken&&nativePttToken('\(hex)')")
        }
    }

    func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID, didBeginTransmittingFrom source: PTChannelTransmitRequestSource) {
        DispatchQueue.main.async { Core.shared.systemTx(begin: true) }
    }

    func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID, didEndTransmittingFrom source: PTChannelTransmitRequestSource) {
        DispatchQueue.main.async { Core.shared.systemTx(begin: false) }
    }

    func channelManager(_ channelManager: PTChannelManager, failedToBeginTransmittingInChannel channelUUID: UUID, error: Error) {
        DispatchQueue.main.async { Core.shared.log("PTT kalbėti nepavyko: \(error.localizedDescription)") }
    }

    func channelManager(_ channelManager: PTChannelManager, failedToStopTransmittingInChannel channelUUID: UUID, error: Error) {}

    func channelManager(_ channelManager: PTChannelManager, didActivate audioSession: AVAudioSession) {
        DispatchQueue.main.async {
            self.sessionActive = true
            Core.shared.pttAudio(active: true)
        }
    }

    func channelManager(_ channelManager: PTChannelManager, didDeactivate audioSession: AVAudioSession) {
        DispatchQueue.main.async {
            self.sessionActive = false
            Core.shared.pttAudio(active: false)
        }
    }

    /// Pabudimas nuo serverio pranešimo: kažkas pradėjo kalbėti.
    func incomingPushResult(channelManager: PTChannelManager, channelUUID: UUID, pushPayload: [String: Any]) -> PTPushResult {
        let who = (pushPayload["activeSpeaker"] as? String) ?? "Racija"
        DispatchQueue.main.async { Core.shared.remoteTalkPush(from: who) }
        return .activeRemoteParticipant(PTParticipant(name: who, image: nil))
    }

    // MARK: - PTChannelRestorationDelegate
    func channelDescriptor(restoredChannelUUID channelUUID: UUID) -> PTChannelDescriptor {
        let name = UserDefaults.standard.string(forKey: "ptt.channel") ?? "racija"
        channelName = name
        return descriptor(name)
    }
}
