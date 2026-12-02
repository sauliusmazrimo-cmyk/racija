import Foundation
import CoreBluetooth

/// Ryšys su Meshtastic mazgu per Bluetooth LE (STOP signalai, greitos komandos be interneto).
/// „address“ iPhone'e – įrenginio identifikatorius (UUID), ne MAC adresas.
final class MeshLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let SVC = CBUUID(string: "6ba1b218-15a8-461f-9fa8-5dcae273eafd")
    static let TO_RADIO = CBUUID(string: "f75c76d2-129e-4dad-a1dd-7866124401e7")
    static let FROM_RADIO = CBUUID(string: "2c55e69e-4993-11ed-b878-0242ac120002")
    static let FROM_NUM = CBUUID(string: "ed9da18c-a800-4f66-a670-aa7547e34453")

    var onText: ((String, UInt32) -> Void)?
    var onStatus: (() -> Void)?

    private var cm: CBCentralManager?
    private var periph: CBPeripheral?
    private var toRadio: CBCharacteristic?, fromRadio: CBCharacteristic?, fromNum: CBCharacteristic?
    private var address: String?, devName = ""
    private var channel = 0
    private var wanted = false, reading = false, writing = false
    private var state = "off"
    private var lastRx: Int64 = 0
    private var writes: [Data] = []
    private var found: [(id: String, name: String, p: CBPeripheral)] = []
    private var scanning = false

    override init() {
        super.init()
        let d = UserDefaults.standard
        address = d.string(forKey: "mesh.addr")
        devName = d.string(forKey: "mesh.name") ?? ""
        channel = d.integer(forKey: "mesh.channel")
        if address != nil { wanted = true; ensureManager() }
    }

    func ensureManager() {
        if cm == nil { cm = CBCentralManager(delegate: self, queue: nil) }
    }

    private var permOk: Bool { CBManager.authorization != .denied && CBManager.authorization != .restricted }

    // MARK: - JS
    func infoJSON() -> String {
        let o: [String: Any] = ["state": state, "name": devName, "address": address ?? "", "channel": channel,
                                "lastRx": lastRx, "perm": permOk]
        return Self.json(o)
    }

    /// Meshtastic mazgai šalia (iPhone neduoda „suporuotų įrenginių“ sąrašo – ieškom).
    func devicesJSON() -> String {
        ensureManager()
        if !permOk { return "null" }
        startScan()
        var arr: [[String: Any]] = found.map { ["name": $0.name, "address": $0.id, "mesh": true] }
        if let a = address, !found.contains(where: { $0.id == a }) {
            arr.insert(["name": devName.isEmpty ? "Meshtastic" : devName, "address": a, "mesh": true], at: 0)
        }
        return Self.json(arr)
    }

    func connect(_ addr: String) {
        ensureManager()
        guard let cm = cm, let uuid = UUID(uuidString: addr) else { return }
        stopScan()
        let p = found.first(where: { $0.id == addr })?.p ?? cm.retrievePeripherals(withIdentifiers: [uuid]).first
        address = addr
        devName = found.first(where: { $0.id == addr })?.name ?? p?.name ?? devName
        UserDefaults.standard.set(addr, forKey: "mesh.addr")
        UserDefaults.standard.set(devName, forKey: "mesh.name")
        wanted = true
        if let p = p { doConnect(p) } else { setState("disconnected") }
    }

    func disconnect() {
        wanted = false
        UserDefaults.standard.removeObject(forKey: "mesh.addr")
        closeLink()
        setState("off")
    }

    func setChannel(_ ch: Int) {
        channel = max(0, min(7, ch))
        UserDefaults.standard.set(channel, forKey: "mesh.channel")
        onStatus?()
    }

    func send(_ text: String) -> Bool {
        guard state == "connected", toRadio != nil else { return false }
        enqueue(Proto.textPacket(text, channel: channel, packetId: UInt32.random(in: 1...0x7FFF_FFFF)))
        return true
    }

    // MARK: - vidus
    private func setState(_ s: String) {
        guard s != state else { return }
        state = s
        Core.shared.log("LoRa: \(s)")
        onStatus?()
    }

    private func startScan() {
        guard let cm = cm, cm.state == .poweredOn, !scanning else { return }
        scanning = true
        for p in cm.retrieveConnectedPeripherals(withServices: [Self.SVC]) { add(p, name: p.name) }
        cm.scanForPeripherals(withServices: [Self.SVC], options: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.stopScan() }
    }

    private func stopScan() {
        guard scanning else { return }
        scanning = false
        cm?.stopScan()
    }

    private func add(_ p: CBPeripheral, name: String?) {
        let id = p.identifier.uuidString
        if found.contains(where: { $0.id == id }) { return }
        found.append((id, name ?? p.name ?? "Meshtastic", p))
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
        guard wanted, let a = address, let uuid = UUID(uuidString: a), let cm = cm else { return }
        if let p = cm.retrievePeripherals(withIdentifiers: [uuid]).first { doConnect(p) }
    }

    private func closeLink() {
        writes.removeAll(); writing = false; reading = false
        toRadio = nil; fromRadio = nil; fromNum = nil
        if let p = periph { cm?.cancelPeripheralConnection(p) }
        periph = nil
    }

    private func enqueue(_ d: Data) { writes.append(d); nextWrite() }

    private func nextWrite() {
        guard !writing, let p = periph, let c = toRadio, !writes.isEmpty else { return }
        writing = true
        p.writeValue(writes.removeFirst(), for: c, type: .withResponse)
    }

    private func startReading() {
        guard !reading, let p = periph, let c = fromRadio else { return }
        reading = true
        p.readValue(for: c)
    }

    private func handleFromRadio(_ v: Data) {
        guard let t = Proto.textFromRadio(v) else { return }
        let now = Int64(Date().timeIntervalSince1970)
        if t.rxTime > 1_600_000_000 && now - Int64(t.rxTime) > 180 { return }   // senos žinutės iš eilės
        if t.channel != channel { return }
        lastRx = Int64(Date().timeIntervalSince1970 * 1000)
        onText?(t.text, t.from)
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            if wanted { reconnectSaved() }
        case .poweredOff: setState(wanted ? "bt_off" : state)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.reconnectSaved() }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == periph else { return }
        toRadio = nil; fromRadio = nil; fromNum = nil; writing = false; reading = false
        if wanted {
            setState("disconnected")
            c.connect(p, options: nil)   // iOS jungsis, kai tik mazgas vėl bus pasiekiamas
        }
    }

    // MARK: - CBPeripheralDelegate
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.SVC }) else {
            setState("not_meshtastic"); wanted = false; closeLink(); return
        }
        p.discoverCharacteristics([Self.TO_RADIO, Self.FROM_RADIO, Self.FROM_NUM], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] {
            if c.uuid == Self.TO_RADIO { toRadio = c }
            if c.uuid == Self.FROM_RADIO { fromRadio = c }
            if c.uuid == Self.FROM_NUM { fromNum = c }
        }
        guard toRadio != nil, fromRadio != nil else { setState("not_meshtastic"); return }
        if let fn = fromNum { p.setNotifyValue(true, for: fn) }
        enqueue(Proto.wantConfig(UInt32.random(in: 1...0x7FFF_FFFF)))
        startReading()
        if let n = p.name, !n.isEmpty { devName = n; UserDefaults.standard.set(n, forKey: "mesh.name") }
        setState("connected")
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        writing = false
        if let e = error { Core.shared.log("LoRa rašymas: \(e.localizedDescription)") }
        nextWrite()
        startReading()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if c.uuid == Self.FROM_NUM { startReading(); return }
        guard c.uuid == Self.FROM_RADIO else { return }
        reading = false
        if error == nil, let v = c.value, !v.isEmpty {
            handleFromRadio(v)
            startReading()   // skaitom, kol tuščia
        }
    }

    static func json(_ o: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }
}

/// Minimalus protobuf kodavimas Meshtastic žinutėms (laukai pagal meshtastic/protobufs mesh.proto).
enum Proto {
    static let portText: UInt64 = 1
    static let broadcast: UInt32 = 0xFFFF_FFFF

    private static func varint(_ o: inout Data, _ v: UInt64) {
        var v = v
        while v & ~0x7F != 0 { o.append(UInt8((v & 0x7F) | 0x80)); v >>= 7 }
        o.append(UInt8(v))
    }
    private static func tag(_ o: inout Data, _ f: Int, _ w: Int) { varint(&o, UInt64(f << 3 | w)) }
    private static func fVarint(_ o: inout Data, _ f: Int, _ v: UInt64) { tag(&o, f, 0); varint(&o, v) }
    private static func fFixed32(_ o: inout Data, _ f: Int, _ v: UInt32) {
        tag(&o, f, 5)
        for i in 0..<4 { o.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) }
    }
    private static func fBytes(_ o: inout Data, _ f: Int, _ b: Data) { tag(&o, f, 2); varint(&o, UInt64(b.count)); o.append(b) }

    /// ToRadio { want_config_id = 3 }
    static func wantConfig(_ id: UInt32) -> Data { var o = Data(); fVarint(&o, 3, UInt64(id)); return o }

    /// ToRadio { packet=1: MeshPacket { to=2, channel=3, decoded=4: Data{portnum=1,payload=2}, id=6, want_ack=10 } }
    static func textPacket(_ text: String, channel: Int, packetId: UInt32) -> Data {
        var data = Data(); fVarint(&data, 1, portText); fBytes(&data, 2, Data(text.utf8))
        var pkt = Data(); fFixed32(&pkt, 2, broadcast)
        if channel > 0 { fVarint(&pkt, 3, UInt64(channel)) }
        fBytes(&pkt, 4, data); fFixed32(&pkt, 6, packetId); fVarint(&pkt, 10, 1)
        var to = Data(); fBytes(&to, 1, pkt)
        return to
    }

    struct Field { let num: Int; let wire: Int; let v: UInt64; let b: Data? }

    static func parse(_ buf: Data) -> [Field] {
        let b = [UInt8](buf)
        var out: [Field] = [], p = 0
        func rv() -> UInt64? {
            var r: UInt64 = 0, shift: UInt64 = 0
            while p < b.count {
                let x = b[p]; p += 1
                r |= UInt64(x & 0x7F) << shift
                if x & 0x80 == 0 { return r }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while p < b.count {
            guard let key = rv() else { break }
            let num = Int(key >> 3), wire = Int(key & 7)
            switch wire {
            case 0: guard let v = rv() else { return out }; out.append(Field(num: num, wire: 0, v: v, b: nil))
            case 1:
                guard p + 8 <= b.count else { return out }
                var v: UInt64 = 0; for i in 0..<8 { v |= UInt64(b[p + i]) << (8 * UInt64(i)) }; p += 8
                out.append(Field(num: num, wire: 1, v: v, b: nil))
            case 2:
                guard let l = rv(), p + Int(l) <= b.count else { return out }
                out.append(Field(num: num, wire: 2, v: 0, b: Data(b[p..<(p + Int(l))]))); p += Int(l)
            case 5:
                guard p + 4 <= b.count else { return out }
                var v: UInt64 = 0; for i in 0..<4 { v |= UInt64(b[p + i]) << (8 * UInt64(i)) }; p += 4
                out.append(Field(num: num, wire: 5, v: v, b: nil))
            default: return out
            }
        }
        return out
    }

    struct Text { let text: String; let from: UInt32; let channel: Int; let rxTime: UInt32 }

    /// FromRadio { packet=2: MeshPacket { from=1, channel=3, decoded=4, rx_time=7 } }
    static func textFromRadio(_ d: Data) -> Text? {
        guard let pf = parse(d).first(where: { $0.num == 2 }), let pb = pf.b else { return nil }
        let pkt = parse(pb)
        guard let dec = pkt.first(where: { $0.num == 4 })?.b else { return nil }
        let data = parse(dec)
        guard let port = data.first(where: { $0.num == 1 }), port.v == portText,
              let payload = data.first(where: { $0.num == 2 })?.b else { return nil }
        let from = UInt32(truncatingIfNeeded: pkt.first(where: { $0.num == 1 })?.v ?? 0)
        let ch = Int(pkt.first(where: { $0.num == 3 })?.v ?? 0)
        let rx = UInt32(truncatingIfNeeded: pkt.first(where: { $0.num == 7 })?.v ?? 0)
        return Text(text: String(decoding: payload, as: UTF8.self), from: from, channel: ch, rxTime: rx)
    }
}
