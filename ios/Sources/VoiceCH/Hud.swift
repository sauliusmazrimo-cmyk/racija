import Foundation
import CoreBluetooth

/// Ryšys su 311 VoiceCH monokliu (XIAO ESP32C3) per Bluetooth LE.
/// Siunčiamos tekstinės eilutės (N|..., M|..., A|..., T|..., K|..., L|..., F|...), gaunama S|... būsena ir B|1/B|0 mygtukas.
final class HudLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let SVC = CBUUID(string: "7a1e0001-3110-4c48-9f0b-6d6f6e6f6b6c")
    static let RX = CBUUID(string: "7a1e0002-3110-4c48-9f0b-6d6f6e6f6b6c")
    static let TX = CBUUID(string: "7a1e0003-3110-4c48-9f0b-6d6f6e6f6b6c")

    var onStatus: (() -> Void)?
    var onButton: ((Bool) -> Void)?

    private var cm: CBCentralManager?
    private var periph: CBPeripheral?
    private var rx: CBCharacteristic?, tx: CBCharacteristic?
    private var address: String?, devName = ""
    private var wanted = false, busy = false, scanning = false
    private var state = "off"
    private var lastStatus = "", lastStatusAt = Date.distantPast
    private var out: [String] = []
    private var found: [(id: String, name: String, p: CBPeripheral)] = []
    private var writeSeq = 0

    override init() {
        super.init()
        let d = UserDefaults.standard
        address = d.string(forKey: "hud.addr")
        devName = d.string(forKey: "hud.name") ?? ""
        if address != nil { wanted = true; ensureManager() }
    }

    private func ensureManager() {
        if cm == nil { cm = CBCentralManager(delegate: self, queue: nil) }
    }

    private var permOk: Bool { CBManager.authorization != .denied && CBManager.authorization != .restricted }

    // MARK: - JS
    func infoJSON() -> String {
        let o: [String: Any] = [
            "state": state, "name": devName, "address": address ?? "", "scanning": scanning, "perm": permOk,
            "status": Date().timeIntervalSince(lastStatusAt) < 10 ? lastStatus : "",
            "found": found.map { ["address": $0.id, "name": $0.name] },
        ]
        return MeshLink.json(o)
    }

    func scan() {
        ensureManager()
        guard let cm = cm else { return }
        if cm.state == .poweredOff { setState("bt_off"); return }
        guard cm.state == .poweredOn else { pendingScan = true; return }
        if scanning { cm.stopScan() }
        found.removeAll()
        for p in cm.retrieveConnectedPeripherals(withServices: [Self.SVC]) { add(p, name: p.name) }
        cm.scanForPeripherals(withServices: [Self.SVC], options: nil)
        scanning = true
        onStatus?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.stopScan() }
    }
    private var pendingScan = false

    private func stopScan() {
        guard scanning else { return }
        scanning = false
        cm?.stopScan()
        onStatus?()
    }

    func connect(_ addr: String) {
        ensureManager()
        guard let cm = cm, let uuid = UUID(uuidString: addr) else { return }
        stopScan()
        let f = found.first(where: { $0.id == addr })
        guard let p = f?.p ?? cm.retrievePeripherals(withIdentifiers: [uuid]).first else { setState("disconnected"); return }
        address = addr
        devName = f?.name ?? p.name ?? "311-Monoklis"
        UserDefaults.standard.set(addr, forKey: "hud.addr")
        UserDefaults.standard.set(devName, forKey: "hud.name")
        wanted = true
        doConnect(p)
    }

    func disconnect() {
        wanted = false
        UserDefaults.standard.removeObject(forKey: "hud.addr")
        UserDefaults.standard.removeObject(forKey: "hud.name")
        closeLink()
        setState("off")
    }

    func send(_ line: String) -> Bool {
        guard state == "connected", rx != nil else { return false }
        let l = line.count > 180 ? String(line.prefix(180)) : line
        if l.hasPrefix("N|") { out.removeAll { $0.hasPrefix("N|") } }   // kryptis: lieka tik naujausia
        if out.count > 20 { out.removeFirst() }
        out.append(l)
        next()
        return true
    }

    // MARK: - vidus
    private func setState(_ s: String) {
        guard s != state else { return }
        state = s
        Core.shared.log("Monoklis: \(s)")
        onStatus?()
    }

    private func add(_ p: CBPeripheral, name: String?) {
        let id = p.identifier.uuidString
        if found.contains(where: { $0.id == id }) { return }
        found.append((id, name ?? p.name ?? "311-Monoklis", p))
        onStatus?()
    }

    private func doConnect(_ p: CBPeripheral) {
        closeLink()
        guard let cm = cm, cm.state == .poweredOn else { setState("bt_off"); return }
        periph = p
        p.delegate = self
        setState("connecting")
        cm.connect(p, options: nil)
    }

    private func reconnectSaved() {
        guard wanted, let a = address, let uuid = UUID(uuidString: a), let cm = cm,
              let p = cm.retrievePeripherals(withIdentifiers: [uuid]).first else { return }
        doConnect(p)
    }

    private func closeLink() {
        out.removeAll(); busy = false
        rx = nil; tx = nil
        if let p = periph { cm?.cancelPeripheralConnection(p) }
        periph = nil
    }

    private func next() {
        guard !busy, let p = periph, let c = rx, !out.isEmpty else { return }
        busy = true
        writeSeq += 1
        let seq = writeSeq
        p.writeValue(Data(out.removeFirst().utf8), for: c, type: .withResponse)
        // apsauga nuo užstrigimo
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.busy, self.writeSeq == seq else { return }
            self.busy = false; self.next()
        }
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            if wanted && periph == nil { reconnectSaved() }
            if pendingScan { pendingScan = false; scan() }
        case .poweredOff: if wanted { setState("bt_off") }
        case .unauthorized: setState("no_perm")
        default: break
        }
        onStatus?()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        add(p, name: ad[CBAdvertisementDataLocalNameKey] as? String)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard p == periph else { return }
        p.discoverServices([Self.SVC])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p == periph else { return }
        setState("disconnected")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.reconnectSaved() }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == periph else { return }
        rx = nil; tx = nil; busy = false; out.removeAll()
        if wanted {
            setState("disconnected")
            c.connect(p, options: nil)   // prisijungs, kai monoklis vėl bus šalia
        }
    }

    // MARK: - CBPeripheralDelegate
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.SVC }) else {
            setState("not_hud"); wanted = false; closeLink(); return
        }
        p.discoverCharacteristics([Self.RX, Self.TX], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] {
            if c.uuid == Self.RX { rx = c }
            if c.uuid == Self.TX { tx = c }
        }
        guard rx != nil else { setState("not_hud"); return }
        if let t = tx { p.setNotifyValue(true, for: t) }
        if let n = p.name, !n.isEmpty { devName = n; UserDefaults.standard.set(n, forKey: "hud.name") }
        setState("connected")
        next()
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        busy = false
        next()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.TX, let v = c.value else { return }
        let s = String(decoding: v, as: UTF8.self)
        if s.hasPrefix("B|") { onButton?(s.hasPrefix("B|1")); return }
        let changed = s != lastStatus
        lastStatus = s; lastStatusAt = Date()
        if changed { onStatus?() }
    }
}
