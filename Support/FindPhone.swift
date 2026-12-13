// Consume the private devicectl inventory on stdin. Only the internal selector
// emits deployment identifiers. The human-readable report never includes them.
import Foundation

typealias Object = [String: Any]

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
          let udid = hw["udid"] as? String,
          udid.range(of: #"^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})\z"#,
                     options: .regularExpression) != nil,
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

let reporting = CommandLine.arguments.contains("--report")

func filtered(_ raw: Any?, _ format: String) -> String? {
    guard let text = raw as? String, text.range(of: format, options: .regularExpression) != nil else { return nil }
    return text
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
        let name = watch ? "watchOS" : "iOS"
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
            if os == "27.2.1", build == "24S132" {
                print("手表版本与提供的 27.2.1（24S132）一致。")
            } else if os == "27.2.1" && build == nil {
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
    let targets = devices.compactMap(eligiblePhone)
    switch targets.count {
    case 1: print("找到一部符合自动部署条件的 iPhone。尚未验证应用安装。")
    case 0: print("暂无符合自动部署条件的 iPhone。请检查配对、连接与开发者模式。")
    default: print("有多部符合条件的 iPhone，请只连接目标手机或手动选择。")
    }
}

let data = FileHandle.standardInput.readDataToEndOfFile()
guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
      let result = json["result"] as? Object,
      let devices = result["devices"] as? [Object] else {
    if reporting { print("无法解析 Xcode 的设备列表。"); exit(3) }
    print("invalid")
    exit(0)
}
if reporting { deviceReport(devices); exit(0) }
let phones = devices.compactMap(eligiblePhone)
switch phones.count {
case 0: print("none")
case 1: print(phones[0].0, phones[0].1)
default: print("multiple")
}
