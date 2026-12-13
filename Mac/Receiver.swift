import Foundation
import Combine
import CoreBluetooth

enum ReceiverPhase: Equatable {
    case off, starting, unavailable(String), waiting, confirm(String), connected
}

// Presentation handles expire with the handshake. The UI does not use a
// reusable CoreBluetooth identifier to approve a newly connected peer.
struct RemoteSession: Identifiable, Equatable {
    let id: UUID
    let kind: RemoteKind
    let code: String?
    let count: Int
    let last: String
    let lastSeen: TimeInterval
    let handshakeMS: Int
}

private struct Peer {
    let id: UUID
    let token = UUID()
    let began = ProcessInfo.processInfo.systemUptime
    private let keys = Pairing()
    private var fragments = KeyParts()
    private var commitment: Data?
    private var started = false
    private(set) var kind: RemoteKind = .legacy
    private(set) var channel: Channel?
    private(set) var authorized = false
    private(set) var ended = false
    private(set) var deadline = ProcessInfo.processInfo.systemUptime + 12
    private var lastSeen = ProcessInfo.processInfo.systemUptime
    private var count = 0
    private var last = ""
    private var handshakeMS = 0
    var publicKey: Data? { commitment == nil ? nil : keys.publicKey }

    init(_ id: UUID) { self.id = id }

    var summary: RemoteSession? {
        guard let channel else { return nil }
        return RemoteSession(id: token, kind: kind, code: authorized ? nil : channel.code,
                             count: count, last: last, lastSeen: lastSeen, handshakeMS: handshakeMS)
    }

    mutating func acceptKey(_ data: Data, hello: Bool) throws {
        guard channel == nil, !ended else { throw PairError.invalid }
        var packet = data
        if hello {
            guard !started, data.count == 18, let byte = data.first,
                  let role = RemoteKind(rawValue: byte), role != .legacy else { throw PairError.invalid }
            kind = role
            packet = Data(data.dropFirst())
        }
        started = true
        if let commitment {
            if let key = try fragments.accept(packet, start: 3) {
                guard commitment == Pairing.commit(key) else { throw PairError.invalid }
                channel = try keys.establish(peer: key, onMac: true, kind: kind)
                lastSeen = ProcessInfo.processInfo.systemUptime
                handshakeMS = max(1, Int((lastSeen - began) * 1_000))
                deadline = lastSeen + 60
            }
        } else if let digest = try fragments.accept(packet, start: 1) {
            commitment = digest
        }
    }

    mutating func approve() {
        guard channel != nil, !authorized else { return }
        authorized = true
        lastSeen = ProcessInfo.processInfo.systemUptime
        deadline = lastSeen + 18
    }

    mutating func status(control: Bool) -> Data? {
        channel?.sign(authorized ? (control ? .approved : .permissionNeeded) : .pending)
    }

    mutating func receive(_ data: Data, control: Bool) throws -> PadCommand? {
        guard !ended, let message = channel?.verify(data) else { throw PairError.invalid }
        if message == .end {
            ended = true
            return nil
        }
        guard authorized else { throw PairError.invalid }
        lastSeen = ProcessInfo.processInfo.systemUptime
        deadline = lastSeen + 18
        switch message {
        case .action(let cmd) where control:
            count += 1
            last = cmd.title
            return cmd
        case .ping: return nil
        default: throw PairError.invalid
        }
    }
}

final class Receiver: NSObject, ObservableObject, CBPeripheralManagerDelegate {
    @Published private(set) var phase: ReceiverPhase = .off
    @Published private(set) var lastCommand = ""
    @Published private(set) var actionCount = 0
    @Published private(set) var sessions: [RemoteSession] = []
    @Published private(set) var diagnosticsOnly = false
    @Published private(set) var negotiating = 0
    let deviceName = "Dot-" + String(UUID().uuidString.prefix(4))
    private var manager: CBPeripheralManager?
    private var service: CBMutableService?
    private var peers: [UUID: Peer] = [:]
    private var ticker: Timer?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var allowed: Bool { !diagnosticsOnly && MacInput.isTrusted && MacInput.sessionIsActive }

    func start(diagnosticsOnly: Bool = false) {
        stop()
        guard (diagnosticsOnly || MacInput.isTrusted), MacInput.sessionIsActive else {
            phase = .unavailable("请解锁这台 Mac。遥控还需要辅助功能权限。")
            return
        }
        self.diagnosticsOnly = diagnosticsOnly
        phase = .starting
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        manager?.delegate = nil
        if let manager, manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        manager = nil
        service = nil
        peers.removeAll()
        sessions = []
        negotiating = 0
        lastCommand = ""
        actionCount = 0
        diagnosticsOnly = false
        phase = .off
    }

    private func fail(_ reason: String) {
        stop()
        phase = .unavailable(reason)
    }

    private func refresh() {
        guard manager != nil && service != nil else { return }
        let visible = peers.values.sorted { $0.began < $1.began }.compactMap(\.summary)
        if sessions != visible { sessions = visible }
        let starting = peers.count - visible.count
        if negotiating != starting { negotiating = starting }
        let next: ReceiverPhase
        if let code = visible.compactMap(\.code).first { next = .confirm(code) }
        else { next = visible.isEmpty ? .waiting : .connected }
        if phase != next { phase = next }
        if peers.isEmpty {
            if !lastCommand.isEmpty { lastCommand = "" }
            if actionCount != 0 { actionCount = 0 }
        }
    }

    // Every connection is individually approved, including fast reconnections.
    func approve(_ token: UUID? = nil) {
        let candidates = peers.values.filter { !$0.authorized && $0.channel != nil &&
            (token == nil || token == $0.token) }
        guard candidates.count == 1, let p = candidates.first else { return }
        guard !expired(p), MacInput.sessionIsActive, diagnosticsOnly || allowed else {
            disconnect(p.token)
            return
        }
        peers[p.id]?.approve()
        refresh()
    }

    func reject() {
        let pending = sessions.filter { $0.code != nil }
        if pending.count == 1 { disconnect(pending[0].id) }
    }

    func disconnect(_ token: UUID? = nil) {
        if let token {
            guard let id = peers.first(where: { $0.value.token == token })?.key else { return }
            peers[id] = nil
        } else {
            peers.removeAll()
        }
        refresh()
    }

    private func expired(_ p: Peer) -> Bool { now >= p.deadline }
    private func prune() {
        let old = peers.count
        peers = peers.filter { !expired($0.value) }
        if old != peers.count { refresh() }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn:
            guard service == nil else { return }
            let key = CBMutableCharacteristic(type: Radio.key, properties: [.read, .write],
                value: nil, permissions: [.readable, .writeable])
            let hello = CBMutableCharacteristic(type: Radio.hello, properties: [.write],
                value: nil, permissions: [.writeable])
            // Subscribe for a disconnect signal. Signed status reads are also
            // available when a central cannot subscribe.
            let status = CBMutableCharacteristic(type: Radio.status, properties: [.read, .notify],
                value: nil, permissions: [.readable])
            let input = CBMutableCharacteristic(type: Radio.input, properties: [.write, .writeWithoutResponse],
                value: nil, permissions: [.writeable])
            let s = CBMutableService(type: Radio.service, primary: true)
            s.characteristics = [key, status, input, hello]
            service = s
            peripheral.add(s)
        case .unknown: break
        case .resetting: fail("蓝牙正在重置，请稍后重新开始。")
        case .unauthorized: fail("请在系统设置 → 隐私与安全性 → 蓝牙中允许 TizzyQ Dot。")
        case .poweredOff: fail("请打开 Mac 蓝牙，再开始接收。")
        default: fail("当前 Mac 的蓝牙无法提供低功耗外设服务。")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager, service.uuid == Radio.service else { return }
        if let error { fail("注册蓝牙服务失败。\(error.localizedDescription)"); return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Radio.service],
                                     CBAdvertisementDataLocalNameKey: deviceName])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if let error { fail("广播失败。\(error.localizedDescription)"); return }
        refresh()
        ticker?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard MacInput.sessionIsActive else { self.stop(); return }
            self.prune()
            self.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        if peripheral === manager, characteristic.uuid == Radio.status,
           let p = peers[central.identifier] { disconnect(p.token) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let id = request.central.identifier
        guard peripheral === manager, let p = peers[id], !expired(p), MacInput.sessionIsActive else {
            peripheral.respond(to: request, withResult: .insufficientAuthorization)
            return
        }
        let value: Data?
        switch request.characteristic.uuid {
        case Radio.key: value = p.publicKey
        case Radio.status where request.offset == 0:
            let control = allowed
            value = peers[id]?.status(control: control)
        default: value = nil
        }
        guard let data = value, request.offset >= 0, request.offset <= data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = Data(data.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
    }

    // Validate and stage an entire ATT batch before committing counters and
    // mutations. A second controller cannot address another session by token.
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard peripheral === manager, service != nil, MacInput.sessionIsActive else {
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        let id = first.central.identifier
        if peers[id].map(expired) == true || (peers[id] == nil && peers.count >= 2) { prune() }
        guard peers[id] != nil || peers.count < 2 else {
            peripheral.respond(to: first, withResult: .insufficientResources)
            return
        }
        let hello = first.characteristic.uuid == Radio.hello
        let fresh = hello || (first.characteristic.uuid == Radio.key && first.value?.first == 1)
        // An interrupted app can reconnect before unsubscribe or timeout.
        // Replace that peer's channel only after a valid first fragment.
        guard fresh || peers[id] != nil else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        var next = fresh ? Peer(id) : (peers[id] ?? Peer(id))
        var commands: [PadCommand] = []
        let control = allowed
        do {
            for request in requests {
                guard request.central.identifier == next.id, request.offset == 0,
                      let data = request.value else { throw PairError.invalid }
                switch request.characteristic.uuid {
                case Radio.hello, Radio.key:
                    try next.acceptKey(data, hello: request.characteristic.uuid == Radio.hello)
                case Radio.input:
                    if let cmd = try next.receive(data, control: control) { commands.append(cmd) }
                default: throw PairError.invalid
                }
            }
        } catch {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        let changed = fresh || (peers[id]?.channel == nil && next.channel != nil)
        peers[id] = next
        if changed { refresh() }
        peripheral.respond(to: first, withResult: .success)
        if fresh && !diagnosticsOnly {
            // The system may keep its own interval. Ask only for active
            // controls, not for idle scanning or the diagnostics-only path.
            peripheral.setDesiredConnectionLatency(.low, for: first.central)
        }
        if next.ended { disconnect(next.token); return }
        for command in commands {
            guard MacInput.perform(command) else {
                fail("发送输入失败。请检查辅助功能权限和 Mac 锁屏状态。")
                return
            }
            if lastCommand != command.title { lastCommand = command.title }
            actionCount += 1
        }
    }
}
