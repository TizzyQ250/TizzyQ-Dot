// Standalone macOS command. Read Apple's reports on stdin. Nothing sensitive is echoed.
import Foundation

typealias Object = [String: Any]
func stop(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(7)
}
func verifyProfile(_ input: Data, device: String, bundle: String,
                   expectedTeam: String? = nil, health: String? = nil, signedFile: String? = nil) {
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
    guard let listed = p["ProvisionedDevices"] as? [String], !listed.isEmpty,
          device == "-" || listed.contains(where: { $0.caseInsensitiveCompare(device) == .orderedSame }) else {
        stop("描述文件未包含目标设备。请在 Xcode 选择对应的真机与团队，完成设备注册。")
    }
    if let expectedTeam, expectedTeam != "-", team != expectedTeam {
        stop("签名团队与原应用或当前配置不一致，未继续。请使用原团队。")
    }
    if let signedFile {
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: signedFile)),
              let signed = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? Object,
              signed["application-identifier"] as? String == prefix + "." + bundle,
              signed["com.apple.developer.team-identifier"] as? String == team else {
            stop("应用签名与描述文件中的应用标识或开发团队不一致。请使用原团队重新签名。")
        }
        let key = "com.apple.developer.healthkit"
        if health == "on" {
            guard signed[key] as? Bool == true else {
                stop("iPhone 应用签名缺少 HealthKit。请检查 TizzyQDotPhone 的 HealthKit 能力和 DOT_ENTITLEMENTS。")
            }
            guard entitlements[key] as? Bool == true else {
                stop("开发描述文件未授权 HealthKit。请在原团队的 App ID 启用 HealthKit 并刷新签名。")
            }
        } else if signed[key] as? Bool == true {
            stop("签名仍请求 HealthKit，与手动填写模式或手表配置不符。")
        }
    }
    // Consumed by the parent process, never shown in the user report.
    print(team)
}
func applications(_ data: Data) -> [Object] {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
          (json["info"] as? Object)?["outcome"] as? String ?? "success" == "success",
          let result = json["result"] as? Object, let apps = result["apps"] as? [Object] else {
        stop("当前 Xcode 没有返回可识别的应用清单。")
    }
    return apps
}

func installed(_ item: Object) -> Bool {
    item["isPlaceholder"] as? Bool != true && item["isAppClip"] as? Bool != true &&
    item["isInstalled"] as? Bool != false && item["isSystemSoftware"] as? Bool != true
}

func versions(_ item: Object) -> (String, String)? {
    func value(_ key: String) -> String? {
        if let s = item[key] as? String { return s }
        return (item[key] as? NSNumber)?.stringValue
    }
    let short = ["shortVersionString","bundleShortVersionString","bundleShortVersion","CFBundleShortVersionString","marketingVersion"].compactMap(value).first
    let actual = ["bundleVersion","CFBundleVersion","buildVersion","buildNumber"].compactMap(value).first
    // Different CoreDevice releases use 'version' as the display or build version.
    guard let version = short ?? value("version"), let build = actual ?? value("version"),
          short != nil || actual != nil,
          version.range(of: #"^[0-9]{1,6}(?:\.[0-9]{1,6}){0,2}\z"#, options: .regularExpression) != nil,
          build.range(of: #"^[0-9]{1,9}(?:\.[0-9]{1,6}){0,2}\z"#, options: .regularExpression) != nil
    else { return nil }
    return (version, build)
}

func verifyApp(_ data: Data, bundle: String, version: String, build: String) {
    let matching = applications(data).filter { $0["bundleIdentifier"] as? String == bundle }
    guard matching.count == 1, let item = matching.first, installed(item) else {
        stop("未查到完整的目标应用。请等待系统完成安装，再检查一次。")
    }
    guard let pair = versions(item), pair.0 == version, pair.1 == build else {
        stop("应用版本或构建号不匹配，或当前 Xcode 没有提供两项信息。")
    }
}

// The caller captures this output privately. Never use display names, paths or
// arbitrary device strings as shell commands or as xcconfig expressions.
func previous(_ data: Data, version: String, build: String) {
    let matches = applications(data).filter { app in
        let id = app["bundleIdentifier"] as? String ?? ""
        let name = (app["name"] ?? app["displayName"]) as? String
        return id.hasSuffix(".WristPad") || name == "TizzyQ Dot" || name == "TizzyQDotPhone"
    }
    guard !matches.isEmpty else { print("none"); return }
    guard matches.count == 1, let app = matches.first, installed(app),
          let id = app["bundleIdentifier"] as? String, id.utf8.count <= 240,
          id.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]*(?:\.[a-zA-Z0-9-]+)*\.WristPad\z"#,
                   options: .regularExpression) != nil,
          let name = (app["name"] ?? app["displayName"] ?? app["bundleDisplayName"]) as? String,
          ["TizzyQ Dot", "TizzyQDotPhone"].contains(name) else {
        stop("无法唯一确认原版 TizzyQ Dot。请在 Xcode 中核对原工程、应用标识和目标手机。")
    }
    guard let pair = versions(app) else {
        stop("未能核对旧版版本与构建号，请在 Xcode 手动确认，未执行安装。")
    }
    if version != "-" {
        let order = pair.0.compare(version, options: .numeric)
        guard order == .orderedAscending ||
                (order == .orderedSame && pair.1.compare(build, options: .numeric) != .orderedDescending) else {
            stop("iPhone 已安装较新版本，已停止以免降级。")
        }
    }
    let teams = Set(["teamIdentifier", "signingTeamIdentifier", "teamID", "teamId"].compactMap { app[$0] as? String }.filter { !$0.isEmpty })
    let team = teams.first ?? "-"
    guard teams.isEmpty || (teams.count == 1 && team.range(of: #"^[A-Z0-9]{10}\z"#, options: .regularExpression) != nil) else {
        stop("旧版的开发团队信息不明确，未执行安装。")
    }
    print(String(id.dropLast(".WristPad".count)), team, pair.0, pair.1)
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
case ("signed", 6): verifyProfile(data, device: args[1], bundle: args[2], expectedTeam: args[3],
                                    health: args[4], signedFile: args[5])
case ("previous", 3): previous(data, version: args[1], build: args[2])
case ("profile", 3): verifyProfile(data, device: args[1], bundle: args[2])
case ("installed", 4): verifyApp(data, bundle: args[1], version: args[2], build: args[3])
case ("destination", 2): checkDestination(data, device: args[1])
default: stop("缺少本地核验参数。")
}
