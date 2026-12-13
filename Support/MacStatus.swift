// Read only matching app processes. Names, bundle identifiers, paths and PIDs
// from the rest of the user's workspace must not appear in diagnostics.
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 2, ["report", "before", "after"].contains(args[0]) else { exit(64) }
let target = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().standardizedFileURL.path

func processes() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
        !$0.isTerminated && ($0.bundleIdentifier?.hasSuffix(".WristPad.mac") == true ||
                             $0.bundleURL?.lastPathComponent == "TizzyQ Dot.app")
    }
}

func runningHere() -> Bool {
    let current = processes()
    guard current.count == 1, let app = current.first,
          app.bundleIdentifier?.hasSuffix(".WristPad.mac") == true,
          app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == target,
          app.isFinishedLaunching else { return false }
    return true
}

switch args[0] {
case "before":
    guard processes().isEmpty else {
        print("Mac 上已有 TizzyQ Dot 进程。请先在菜单栏正常退出，再运行 bash WorkBuddy.command --mac。")
        exit(6)
    }
case "after":
    // A successful 'open' alone does not establish that the app launched.
    let deadline = Date().addingTimeInterval(12)
    while !runningHere(), Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    guard runningHere() else { exit(6) }
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    guard runningHere() else { exit(6) }
default:
    if processes().isEmpty { print("Mac 端未运行。") }
    else if runningHere() { print("Mac 端已运行，进程来自当前目录。") }
    else { print("发现其他版本、多个进程或仍在启动的 Mac 端，尚未核实当前版本。") }
}
