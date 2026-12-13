import Foundation
import Combine
import CoreBluetooth

enum ReceiverPhase: Equatable {
    case off, starting, unavailable(String), waiting, confirm(String), connected
}

// A single central owns the handshake. Reject an entire ATT batch on any
// invalid write, including a sequence replay or input before approval.
private struct Peer {
    let id: UUID
    private let keys = Pairing()
    private var fragments = KeyParts()
    private var commitment: Data?
    private(set) var channel: Channel?
    private(set) var authorized = false
    private(set) var ended = false
    private(set) var deadline = ProcessInfo.processInfo.systemUptime + 12
    var publicKey: Data? { commitment == nil ? nil : keys.publicKey }

    init(_ id: UUID) { self.id = id }

    mutating func acceptKey(_ data: Data) throws {
        guard channel == nil, !ended else { throw PairError.invalid }
        if let commitment = commitment {
            if let key = try fragments.accept(data, start: 3) {
                guard commitment == Pairing.commit(key) else { throw PairError.invalid }
                channel = try keys.establish(peer: key, onMac: true)
                deadline = ProcessInfo.processInfo.systemUptime + 60
            }
        } else if let digest = try fragments.accept(data, start: 1) {
            commitment = digest
        }
    }

    mutating func approve() {
        guard channel != nil else { return }
        authorized = true
        deadline = ProcessInfo.processInfo.systemUptime + 18
    }

    mutating func status() -> Data? {
        channel?.sign(authorized ? (MacInput.isTrusted ? .approved : .permissionNeeded) : .pending)
    }

    mutating func receive(_ data: Data) throws -> PadCommand? {
        guard !ended, let message = channel?.verify(data) else { throw PairError.invalid }
        if message == .end {
            ended = true
            return nil
        }
        guard authorized else { throw PairError.invalid }
        deadline = ProcessInfo.processInfo.systemUptime + 18
        switch message {
        case .action(let cmd): return cmd
        case .ping: return nil
        default: throw PairError.invalid
        }
    }
}

final class Receiver: NSObject, ObservableObject, CBPeripheralManagerDelegate {
    @Published private(set) var phase: ReceiverPhase = .off
    @Published private(set) var lastCommand = ""
    @Published private(set) var actionCount = 0
    let deviceName = "Dot-" + String(UUID().uuidString.prefix(4))
    private var manager: CBPeripheralManager?
    private var service: CBMutableService?
    private var peer: Peer?
    private var ticker: Timer?

    func start() {
        stop()
        guard MacInput.isTrusted, MacInput.sessionIsActive else {
            phase = .unavailable("请解锁这台 Mac 并授权辅助功能。")
            return
        }
        phase = .starting
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        manager?.delegate = nil
        if let manager = manager, manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        manager = nil
        service = nil
        lastCommand = ""
        actionCount = 0
        peer = nil
        phase = .off
    }

    private func fail(_ reason: String) {
        stop()
        phase = .unavailable(reason)
    }

    func approve() {
        guard case .confirm = phase, let p = peer, !expired(p),
              MacInput.isTrusted, MacInput.sessionIsActive else { disconnect(); return }
        peer?.approve()
        phase = .connected
    }

    func reject() { disconnect() }
    func disconnect() {
        peer = nil
        lastCommand = ""
        actionCount = 0
        if manager != nil && service != nil { phase = .waiting }
    }

    private func expired(_ p: Peer) -> Bool { ProcessInfo.processInfo.systemUptime >= p.deadline }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn:
            guard service == nil else { return }
            let key = CBMutableCharacteristic(type: Radio.key, properties: [.read, .write],
                value: nil, permissions: [.readable, .writeable])
            // Watch subscribes to give us a disconnect signal. Polling still works
            // when notifications are unavailable or a status change was missed.
            let status = CBMutableCharacteristic(type: Radio.status, properties: [.read, .notify],
                value: nil, permissions: [.readable])
            let input = CBMutableCharacteristic(type: Radio.input, properties: [.write, .writeWithoutResponse],
                value: nil, permissions: [.writeable])
            let s = CBMutableService(type: Radio.service, primary: true)
            s.characteristics = [key, status, input]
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
        if let error = error { fail("注册蓝牙服务失败。\(error.localizedDescription)"); return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Radio.service],
                                     CBAdvertisementDataLocalNameKey: deviceName])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if let error = error { fail("广播失败。\(error.localizedDescription)"); return }
        if peer == nil { phase = .waiting }
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self, let p = self.peer else { return }
            if self.expired(p) { self.disconnect() }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        if peripheral === manager, characteristic.uuid == Radio.status, central.identifier == peer?.id {
            disconnect()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard peripheral === manager, let p = peer, p.id == request.central.identifier, !expired(p) else {
            peripheral.respond(to: request, withResult: .insufficientAuthorization)
            return
        }
        let value: Data?
        switch request.characteristic.uuid {
        case Radio.key: value = p.publicKey
        case Radio.status where request.offset == 0: value = peer?.status()
        default: value = nil
        }
        guard let data = value, request.offset <= data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = Data(data.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard peripheral === manager, service != nil else {
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        if let p = peer, expired(p) { disconnect() }
        var next = peer ?? Peer(first.central.identifier)
        var commands: [PadCommand] = []
        do {
            for request in requests {
                guard request.central.identifier == next.id, request.offset == 0,
                      let data = request.value else { throw PairError.invalid }
                switch request.characteristic.uuid {
                case Radio.key: try next.acceptKey(data)
                case Radio.input:
                    if let cmd = try next.receive(data) { commands.append(cmd) }
                default: throw PairError.invalid
                }
            }
        } catch {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        let newCode = peer?.channel == nil ? next.channel?.code : nil
        peer = next
        if let code = newCode { phase = .confirm(code) }
        peripheral.respond(to: first, withResult: .success)
        if next.ended { disconnect(); return }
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
