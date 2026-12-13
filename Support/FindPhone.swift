// Consume the private devicectl inventory on stdin. Only the internal selector
// emits deployment identifiers. The human-readable report never includes them.
import Foundation

typealias Object = [String: Any]

func validUDID(_ hw: Object) -> String? {
    filtered(hw["udid"], #"^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})\z"#)
}

func eligiblePhone(_ device: Object) -> (String, String)? {
    guard let hw = device["hardwareProperties"] as? Object,
          let link = device["connectionProperties"] as? Object,
          let info = device["deviceProperties"] as? Object,
          (hw["deviceType"] as? String)?.lowercased() == "iphone",
          (hw["platform"] as? String ?? "iOS").lowercased() == "ios",
          (hw["reality"] as? String ?? "physical").lowercased() == "physical",
          link["pairingState"] as? String == "paired",
          info["developerModeStatus"] as? String == "enabled",
          let version = info["osVersionNumber"] as? String,
          let major = version.split(separator: ".").first.flatMap({ Int($0) }), major >= 17,
          let tunnel = link["tunnelState"] as? String,
          let udid = validUDID(hw),
          let identifier = device["identifier"] as? String, UUID(uuidString: identifier) != nil
    else { return nil }

    // A USB device may not have opened its CoreDevice tunnel yet. A remembered
    // phone on an inactive wireless connection must never be selected.
    let transport = link["transportType"] as? String
    guard transport != "sameMachine",
          tunnel == "connected" || (tunnel == "disconnected" && transport == "wired")
    else { return nil }
    return (udid, identifier)
}

func filtered(_ raw: Any?, _ format: String) -> String? {
    guard let text = raw as? String, text.range(of: format, options: .regularExpression) != nil else { return nil }
    return text
}

// Match the immutable hardware product type, never a user-assigned display
// name, OS version or substring such as "Watch6,1" in "Watch6,10" (SE).
enum WatchTarget: String, CaseIterable {
    case s6, ultra3

    var label: String { self == .s6 ? "Series 6" : "Ultra 3" }

    static func identify(_ hardware: Object) -> (target: Self, millimeters: Int)? {
        switch hardware["productType"] as? String {
        case "Watch6,1", "Watch6,3": return (.s6, 40)
        case "Watch6,2", "Watch6,4": return (.s6, 44)
        case "Watch7,12": return (.ultra3, 49)
        default: return nil
        }
    }

    // "paired" here is *Mac* trust. Confirm the active iPhone ↔ Watch pair
    // separately. Never choose one of two same-model watches by list order.
    func select(from devices: [Object]) -> (udid: String?, status: String) {
        let matching = devices.filter { device in
            guard let hw = device["hardwareProperties"] as? Object,
                  (hw["reality"] as? String)?.lowercased() != "simulated" else { return false }
            return Self.identify(hw)?.target == self
        }
        guard matching.count <= 1 else { return (nil, "检测到多块同型号手表，请在 Xcode 手动选择。") }
        guard let watch = matching.first else { return (nil, "未识别到此型号，请在 Xcode 核对设备。") }
        guard let hw = watch["hardwareProperties"] as? Object,
              (hw["reality"] as? String)?.lowercased() == "physical",
              (hw["platform"] as? String)?.lowercased() == "watchos",
              let udid = validUDID(hw),
              let identifier = watch["identifier"] as? String, UUID(uuidString: identifier) != nil,
              let link = watch["connectionProperties"] as? Object,
              let info = watch["deviceProperties"] as? Object
        else { return (nil, "实体设备信息不完整，请在 Xcode 核对。") }
        if let kind = (hw["deviceType"] as? String)?.lowercased(),
           !["watch", "applewatch", "apple watch"].contains(kind) {
            return (nil, "设备类型与手表型号不符。")
        }
        guard let version = filtered(info["osVersionNumber"], #"^[0-9]{1,3}(?:\.[0-9]{1,3}){0,3}\z"#),
              let major = version.split(separator: ".").first.flatMap({ Int($0) }), major >= 10
        else { return (nil, "未确认 watchOS 10 或更高版本。") }
        guard link["pairingState"] as? String == "paired" else { return (nil, "请先在 Xcode 中与 Mac 配对。") }
        if let boot = info["bootState"] as? String, boot != "booted" {
            return (nil, "请等待手表启动完成，然后解锁。")
        }
        guard link["tunnelState"] as? String == "connected",
              (link["transportType"] as? String)?.lowercased() != "samemachine",
              watch["isAvailable"] as? Bool != false, info["isAvailable"] as? Bool != false
        else { return (nil, "未确认在线，请佩戴并解锁手表，在 Xcode 等待连接。") }
        guard info["developerModeStatus"] as? String == "enabled" else {
            return (nil, "请在重启后确认手表已启用开发者模式。")
        }
        let copies = devices.filter { device in
            guard let other = device["hardwareProperties"] as? Object else { return false }
            return validUDID(other)?.uppercased() == udid.uppercased()
        }
        guard copies.count == 1 else { return (nil, "设备标识重复，请在 Xcode 中核对。") }
        return (udid, "可定位此手表。请在 iPhone 的 Watch App 确认当前连接，安装状态尚未核实。")
    }
}

func deviceReport(_ devices: [Object]) {
    var count = 0
    var hasWatch = false
    for d in devices {
        guard let hw = d["hardwareProperties"] as? Object,
              let info = d["deviceProperties"] as? Object,
              let link = d["connectionProperties"] as? Object,
              (hw["reality"] as? String ?? "physical").lowercased() == "physical" else { continue }
        let platform = (hw["platform"] as? String)?.lowercased()
        let device = (hw["deviceType"] as? String)?.lowercased()
        let watch = platform == "watchos" || device == "applewatch" || device == "watch"
        guard watch || device == "iphone" else { continue }
        let os = filtered(info["osVersionNumber"], #"^\d{1,3}(?:\.\d{1,3}){0,3}\z"#)
        let build = filtered(info["osBuildUpdate"] ?? info["buildVersion"], #"^\d{2}[a-zA-Z]\d{1,6}[a-zA-Z]?\z"#)?.uppercased()
        let model = WatchTarget.identify(hw)
        let prefix = model.map { "\($0.target.label) \($0.millimeters) mm · " } ?? ""
        let name = watch ? prefix + "watchOS" : "iOS"
        let version = os ?? "版本未报告"
        let buildLabel = watch ? build.map { "（\($0)）" } ?? "" : ""
        let pair = link["pairingState"] as? String == "paired" ? "已与 Mac 配对" : "未确认与 Mac 配对"
        let live = link["tunnelState"] as? String == "connected"
        let status = live ? "已连接" : "尚未确认在线"
        let mode: String
        switch info["developerModeStatus"] as? String {
        case "enabled": mode = "开发者模式已开"
        case "disabled": mode = "请开启开发者模式"
        default: mode = "开发者模式未知"
        }
        print("\(name) \(version)\(buildLabel) · \(status) · \(pair) · \(mode)")
        if watch {
            hasWatch = true
            if os == "26.6", build == "23U5040D" {
                print("手表版本与提供的 26.6 beta 2（23U5040d）一致。若安装受阻，请先核对 Apple 提供的系统更新。")
            } else if os == "27.2.1", build == "24S132" {
                print("手表版本与提供的 27.2.1（24S132）一致。")
            } else if (os == "27.2.1" || os == "26.6") && build == nil {
                print("手表版本一致，构建号尚未核实。")
            } else if os != nil || build != nil {
                print("手表信息与原记录不同或不完整。请在表上核对，更新系统后无需降级。")
            }
        } else {
            count += 1
            if os == "27.2.1" { print("手机系统与提供的 27.2.1 一致。") }
            else if os != nil { print("手机系统和原记录不同，请确认这是目标 iPhone。") }
        }
    }
    if count == 0 { print("未识别实体 iPhone。请用数据线连接已配对的手机，解锁并信任 Mac。") }
    if !hasWatch { print("Xcode 未单独列出手表。可以先通过 iPhone 安装，再到 Watch App 确认手表端。") }
    for target in WatchTarget.allCases {
        print("\(target.label) · \(target.select(from: devices).status)")
    }
    let targets = devices.compactMap(eligiblePhone)
    switch targets.count {
    case 1: print("找到一部符合自动部署条件的 iPhone。尚未验证应用安装。")
    case 0: print("暂无符合自动部署条件的 iPhone。请检查配对、连接与开发者模式。")
    default: print("有多部符合条件的 iPhone，请只连接目标手机或手动选择。")
    }
}

func stop(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = Array(CommandLine.arguments.dropFirst())
let reporting = args == ["--report"]
let requestedWatch = args.count == 2 && args[0] == "--watch-id" ? WatchTarget(rawValue: args[1]) : nil
guard args.isEmpty || reporting || requestedWatch != nil else {
    stop("设备筛选参数不正确。", code: 64)
}
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
      let result = json["result"] as? Object,
      let devices = result["devices"] as? [Object] else {
    if requestedWatch != nil { stop("无法解析 Xcode 的设备列表。", code: 7) }
    if reporting { print("无法解析 Xcode 的设备列表。"); exit(3) }
    print("invalid")
    exit(0)
}
if reporting { deviceReport(devices); exit(0) }
if let target = requestedWatch {
    let selection = target.select(from: devices)
    guard let udid = selection.udid else { stop("\(target.label) · \(selection.status)", code: 7) }
    print(udid)
    exit(0)
}
let phones = devices.compactMap(eligiblePhone)
switch phones.count {
case 0: print("none")
case 1: print(phones[0].0, phones[0].1)
default: print("multiple")
}
