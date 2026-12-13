// Standalone macOS command. Read Apple's reports on stdin. Nothing sensitive is echoed.
import Foundation

typealias Object = [String: Any]
func stop(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(7)
}
func verifyProfile(_ input: Data, device: String, bundle: String) {
    guard let p = try? PropertyListSerialization.propertyList(from: input, format: nil) as? Object,
          let expires = p["ExpirationDate"] as? Date,
          let teams = p["TeamIdentifier"] as? [String], teams.count == 1,
          let team = teams.first, !team.isEmpty,
          let entitlements = p["Entitlements"] as? Object,
          let appID = entitlements["application-identifier"] as? String,
          let prefix = (p["ApplicationIdentifierPrefix"] as? [String])?.first, !prefix.isEmpty,
          appID.hasPrefix(prefix + ".") else { stop("无法核实开发描述文件。请在 Xcode 中检查自动签名。") }
    guard expires > Date() else { stop("开发描述文件已过期。请用原开发团队重新签名。") }
    if let entitlementTeam = entitlements["com.apple.developer.team-identifier"] as? String,
       entitlementTeam != team { stop("签名团队不一致。") }
    let allowed = String(appID.dropFirst(prefix.count + 1))
    guard allowed == bundle || (allowed.hasSuffix("*") && bundle.hasPrefix(String(allowed.dropLast()))) else {
        stop("描述文件与应用标识不一致。请检查原来的 Personal.xcconfig。")
    }
    guard let listed = p["ProvisionedDevices"] as? [String],
          listed.contains(where: { $0.caseInsensitiveCompare(device) == .orderedSame }) else {
        stop("描述文件未包含目标设备。请在 Xcode 选择对应的真机与团队，完成设备注册。")
    }
    // Consumed by the parent process, never shown in the user report.
    print(team)
}
func verifyApp(_ data: Data, bundle: String, version: String, build: String) {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
          let result = json["result"] as? Object, let apps = result["apps"] as? [Object] else {
        stop("当前 Xcode 没有返回可识别的应用清单。")
    }
    let matching = apps.filter { $0["bundleIdentifier"] as? String == bundle }
    guard matching.count == 1, let item = matching.first, item["isPlaceholder"] as? Bool != true,
          item["isAppClip"] as? Bool != true, item["isInstalled"] as? Bool != false else {
        stop("未查到完整的目标应用。请等待系统完成安装，再检查一次。")
    }
    func value(_ key: String) -> String? {
        if let s = item[key] as? String { return s }
        return (item[key] as? NSNumber)?.stringValue
    }
    let short = ["shortVersionString","bundleShortVersionString","bundleShortVersion","CFBundleShortVersionString","marketingVersion"].compactMap(value).first
    let actual = ["bundleVersion","CFBundleVersion","buildVersion","buildNumber"].compactMap(value).first
    // Different CoreDevice releases use 'version' as the display or build version.
    let pair = (short ?? value("version"), actual ?? value("version"))
    guard pair.0 == version, pair.1 == build else {
        stop("应用版本或构建号不匹配，或当前 Xcode 没有提供两项信息。")
    }
}
func checkDestination(_ data: Data, device: String) {
    let lines = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
    let id = NSRegularExpression.escapedPattern(for: device)
    for raw in lines {
        let line = raw.lowercased()
        if line.contains("ineligible destinations") { break }
        guard line.range(of: #"\bplatform\s*:\s*watchos\s*[,}]"#, options: .regularExpression) != nil,
              !line.contains("error:"), !line.contains("unavailable"),
              line.range(of: #"\bid\s*:\s*"# + id.lowercased() + #"\s*[,}]"#, options: .regularExpression) != nil else { continue }
        return
    }
    stop("Xcode 未列出这块手表作为可用真机目标。")
}

let args = Array(CommandLine.arguments.dropFirst())
let data = FileHandle.standardInput.readDataToEndOfFile()
switch (args.first, args.count) {
case ("profile", 3): verifyProfile(data, device: args[1], bundle: args[2])
case ("installed", 4): verifyApp(data, bundle: args[1], version: args[2], build: args[3])
case ("destination", 2): checkDestination(data, device: args[1])
default: stop("缺少本地核验参数。")
}
