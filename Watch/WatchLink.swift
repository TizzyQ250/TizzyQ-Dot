import Foundation
import CoreBluetooth
import Combine

struct NearbyMac: Identifiable {
    let id: UUID
    let name: String
    var signal: Int? = nil
}
enum LinkPhase: Equatable {
    case idle, scanning, connecting, confirm(String), connected, failed(String)
}

final class WatchLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var phase: LinkPhase = .idle
    @Published private(set) var devices: [NearbyMac] = []
    @Published private(set) var peerName = ""
    @Published private(set) var canControl = false

    private var manager: CBCentralManager?
    private var peers: [UUID: CBPeripheral] = [:]
    private var mac: CBPeripheral?
    private var hello: CBCharacteristic?
    private var kind: RemoteKind = .legacy
    private var key: CBCharacteristic?
    private var status: CBCharacteristic?
    private var input: CBCharacteristic?
    private var exchange: Pairing?
    private var channel: Channel?
    private var keyWrites: [Data] = []
    private var queue = CommandQueue()
    private var watchdog: Timer?
    private var motion: Timer?
    private var statusPending = false
    private var writePending = false
    private var deadline: TimeInterval = 0
    private var lastPoll: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    @Published private(set) var tryingLastMac = false
    @Published private(set) var testing = false
    @Published private(set) var testMessage = ""
    @Published private(set) var handshakeMS: Int?
    private var testStarted: TimeInterval?
    private var testReading = false
    private var began: TimeInterval = 0
    private var cachedUntil: TimeInterval?
    private var quickUntil: TimeInterval = 0
    var lastMac: String? { UserDefaults.standard.string(forKey: "lastMacID") }

    func start(reconnect: Bool = false) {
        stop()
        tryingLastMac = reconnect && lastMac != nil
        quickUntil = now + 8
        phase = .scanning
        deadline = now + 40
        manager = CBCentralManager(delegate: self, queue: .main)
        let clock = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(clock, forMode: .common)
        watchdog = clock
    }

    func connect(_ device: NearbyMac) {
        guard phase == .scanning, let peripheral = peers[device.id] else { return }
        manager?.stopScan()
        tryingLastMac = false
        began = now
        mac = peripheral
        peerName = device.name
        peripheral.delegate = self
        phase = .connecting
        deadline = now + 18
        manager?.connect(peripheral, options: nil)
    }

    func stop() {
        watchdog?.invalidate()
        motion?.invalidate()
        watchdog = nil
        motion = nil
        mac?.delegate = nil
        if manager?.state == .poweredOn {
            manager?.stopScan()
            if let mac = mac {
                if mac.state == .connected, let input = input, let frame = channel?.sign(.end),
                   mac.canSendWriteWithoutResponse {
                    mac.writeValue(frame, for: input, type: .withoutResponse)
                }
                manager?.cancelPeripheralConnection(mac)
            }
        }
        manager?.delegate = nil
        manager = nil
        mac = nil
        peers.removeAll()
        devices.removeAll()
        cachedUntil = nil
        hello = nil
        kind = .legacy
        handshakeMS = nil
        testing = false
        testStarted = nil
        testReading = false
        testMessage = ""
        key = nil
        status = nil
        input = nil
        exchange = nil
        keyWrites = []
        channel = nil
        queue = CommandQueue()
        statusPending = false
        writePending = false
        canControl = false
        peerName = ""
        tryingLastMac = false
        phase = .idle
    }

    private func fail(_ reason: String) {
        stop()
        phase = .failed(reason)
    }

    private func tick() {
        if let expiry = cachedUntil, now >= expiry {
            start()
            return
        }
        if let start = testStarted, now - start > 6 {
            fail("自检未收到完整的往返确认，请重新连接。")
            return
        }
        if tryingLastMac && now > quickUntil { tryingLastMac = false }
        if now >= deadline {
            switch phase {
            case .scanning: fail("搜索超时。请确认 Mac 已开始接收。")
            case .confirm: fail("核对超时。请在 Mac 上重新连接。")
            default: fail("连接超时。请靠近 Mac 并重新搜索。")
            }
            return
        }
        switch phase {
        case .confirm where now - lastPoll >= 0.4: poll()
        case .connected where !testing && now - lastPoll >= 3:
            if !statusPending, !writePending, queue.first == nil { write(.ping, reliable: true) }
            poll()
        default: break
        }
    }

    // An acknowledged, signed ping followed by a fresh signed status read
    // exercises both directions without generating keyboard or mouse input.
    func checkLink() {
        guard phase == .connected, !testing else { return }
        guard !writePending, !statusPending, queue.first == nil else {
            testMessage = "正在传输，请稍后再试。"
            return
        }
        testing = true
        testStarted = now
        testMessage = "正在核对双向连接…"
        write(.ping, reliable: true)
    }

    private func poll() {
        guard !statusPending, let status = status, let mac = mac else { return }
        lastPoll = now
        statusPending = true
        mac.readValue(for: status)
    }

    func send(_ command: PadCommand) {
        guard phase == .connected, canControl, !testing else { return }
        guard queue.add(command) else { fail("蓝牙拥堵，请重新连接。"); return }
        if !command.continuous { flush() }
        else if motion == nil {
            let timer = Timer(timeInterval: 1.0 / 35, repeats: false) { [weak self] _ in
                self?.motion = nil
                self?.flush()
            }
            motion = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func flush() {
        guard phase == .connected, canControl, let mac = mac else { return }
        while let command = queue.first, !writePending {
            if command.continuous && !mac.canSendWriteWithoutResponse { return }
            queue.consume()
            write(.action(command), reliable: !command.continuous)
        }
    }

    private func write(_ message: Message, reliable: Bool) {
        guard let input = input, let mac = mac, let frame = channel?.sign(message) else {
            fail("会话失效，请重新连接。")
            return
        }
        writePending = reliable
        mac.writeValue(frame, for: input, type: reliable ? .withResponse : .withoutResponse)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        switch central.state {
        case .poweredOn:
            guard phase == .scanning else { return }
            #if os(iOS) || os(watchOS)
            // Use an OS-cached handle only on the explicit "reconnect"
            // path. A failed attempt falls back to an ordinary scan.
            if tryingLastMac, let previous = lastMac, let id = UUID(uuidString: previous),
               let saved = central.retrievePeripherals(withIdentifiers: [id]).first,
               saved.identifier == id, saved.state != .disconnecting {
                peers[id] = saved
                cachedUntil = now + 3
                connect(NearbyMac(id: id, name: "上次的 Mac"))
                return
            }
            #endif
            central.scanForPeripherals(withServices: [Radio.service], options: nil)
        case .unknown: break
        case .poweredOff: fail("请先打开本机蓝牙。")
        case .unauthorized: fail("请在本机的隐私与安全性设置中允许 TizzyQ Dot 使用蓝牙。")
        default: fail("蓝牙暂不可用，请稍后再试。")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, phase == .scanning else { return }
        let id = peripheral.identifier
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? peripheral.name ?? "附近的 Mac"
        peers[id] = peripheral
        devices.removeAll { $0.id == id }
        let isLast = id.uuidString == lastMac
        let value = RSSI.intValue
        let found = NearbyMac(id: id, name: String(name.prefix(52)),
                              signal: (-126...0).contains(value) ? value : nil)
        if isLast {
            devices.insert(found, at: 0)
            if tryingLastMac, now <= quickUntil { connect(found) }
        } else { devices.append(found) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === manager, peripheral === mac, phase == .connecting else { return }
        if cachedUntil != nil { cachedUntil = now + 5 }
        peripheral.discoverServices([Radio.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === manager, peripheral === mac else { return }
        if cachedUntil != nil { start() }
        else { fail("无法连接，请检查 Mac 是否已开始接收。") }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard central === manager, peripheral === mac else { return }
        if cachedUntil != nil { start() }
        else { fail("与 Mac 的连接已断开。") }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === mac else { return }
        guard error == nil, let s = peripheral.services?.first(where: { $0.uuid == Radio.service })
        else {
            if cachedUntil != nil { start() }
            else { fail("未找到 TizzyQ Dot 服务。") }
            return
        }
        peripheral.discoverCharacteristics([Radio.key, Radio.input, Radio.status, Radio.hello], for: s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard peripheral === mac, service.uuid == Radio.service else { return }
        let chars = service.characteristics ?? []
        guard error == nil,
              let k = chars.first(where: { $0.uuid == Radio.key }),
              let s = chars.first(where: { $0.uuid == Radio.status }),
              let i = chars.first(where: { $0.uuid == Radio.input }),
              k.properties.contains([.read, .write]), s.properties.contains(.read),
              i.properties.contains([.write, .writeWithoutResponse]) else {
            fail("请使用同一安装包内的 Mac 端。")
            return
        }
        cachedUntil = nil
        hello = chars.first(where: { $0.uuid == Radio.hello && $0.properties.contains(.write) })
        kind = hello == nil ? .legacy : .local
        key = k
        status = s
        input = i
        let keys = Pairing()
        exchange = keys
        if s.properties.contains(.notify) { peripheral.setNotifyValue(true, for: s) }
        keyWrites = KeyParts.split(keys.commitment, start: 1)
        sendKeyPart()
    }

    private func sendKeyPart() {
        guard let key = key, !keyWrites.isEmpty else { return }
        let part = keyWrites.removeFirst()
        if let hello, part.first == 1 {
            mac?.writeValue(Data([kind.rawValue]) + part, for: hello, type: .withResponse)
        } else {
            mac?.writeValue(part, for: key, type: .withResponse)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === mac else { return }
        guard error == nil else { fail("Mac 未接受请求，请断开旧连接后重试。"); return }
        if characteristic.uuid == Radio.key || characteristic.uuid == Radio.hello {
            if !keyWrites.isEmpty { sendKeyPart(); return }
            if let channel = channel {
                exchange = nil
                handshakeMS = max(1, Int((now - began) * 1000))
                phase = .confirm(channel.code)
                deadline = now + 65
                poll()
            } else {
                peripheral.readValue(for: characteristic)
            }
        } else if characteristic.uuid == Radio.input {
            writePending = false
            if testing { testReading = true; poll() }
            else { flush() }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === mac else { return }
        guard error == nil, let data = characteristic.value else {
            fail("Mac 已拒绝或结束连接。请重新搜索。")
            return
        }
        if characteristic.uuid == Radio.key, let exchange = exchange, channel == nil {
            do {
                channel = try exchange.establish(peer: data, onMac: false, kind: kind)
                keyWrites = KeyParts.split(exchange.publicKey, start: 3)
                sendKeyPart()
            } catch { fail("配对数据无效。") }
        } else if characteristic.uuid == Radio.status {
            statusPending = false
            guard let message = channel?.verify(data) else { fail("连接验证失败。"); return }
            switch message {
            case .pending:
                guard case .confirm = phase else { fail("请重新配对。"); return }
            case .approved, .permissionNeeded:
                let allowed = message == .approved
                if canControl != allowed { canControl = allowed }
                if phase != .connected {
                    // Remember an opaque device identifier only, never a session key.
                    UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: "lastMacID")
                    phase = .connected
                }
                if testReading, let started = testStarted {
                    let ms = max(1, Int((now - started) * 1_000))
                    testMessage = "双向验证通过 · 往返约 \(ms) 毫秒"
                    testReading = false
                    testStarted = nil
                    testing = false
                }
                deadline = now + 12
            default: fail("配对响应无效。")
            }
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if peripheral === mac { flush() }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if peripheral === mac, invalidatedServices.contains(where: { $0.uuid == Radio.service }) {
            fail("Mac 已停止接收。")
        }
    }
}
