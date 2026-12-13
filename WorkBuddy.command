#!/bin/bash
# TizzyQ Dot 3.4.0 · Noninteractive Mac entry point. Uses Apple's local Xcode tools.
set -euo pipefail
exec </dev/null
umask 077
cd "$(dirname "$0")"
root="$PWD"
project="$root/TizzyQ Dot.xcodeproj"
build="$root/.local-build"
app_version="3.4.0"
app_build="8"
watch_kind=""

usage() {
  cat <<'GUIDE'
TizzyQ Dot · WorkBuddy 非交互入口
在解压后的 TizzyQ-Dot-3.4 文件夹里选择一个命令。
  bash WorkBuddy.command --devices  核对版本、配对和开发者模式，不签名或安装
  bash WorkBuddy.command --check    运行本地测试并构建未签名 iPhone 与手表应用
  bash WorkBuddy.command --install  通过检查后自动签名，部署到唯一符合条件的 iPhone
  bash WorkBuddy.command --repair-s6      重装手机配套包并尝试安装到 Series 6
  bash WorkBuddy.command --repair-ultra3  重装手机配套包并尝试安装到 Ultra 3
  bash WorkBuddy.command --verify-s6      只读核对 Series 6 已安装版本，需保留签名构建产物
  bash WorkBuddy.command --verify-ultra3  只读核对 Ultra 3 已安装版本，需保留签名构建产物
  bash WorkBuddy.command --mac      只构建并启动 Mac 端（含健康日记和遥控）
  bash WorkBuddy.command --open     打开 Xcode 手动安装
--install 与 --repair-* 可能通过 Xcode 向 Apple 注册设备和应用标识。请只连接目标 iPhone。
脚本不读取交互输入。Apple 的登录、信任与授权窗口需要本人处理。
GUIDE
}
fail() { printf '\n%s\n' "$2" >&2; exit "$1"; }
manual() {
  echo "手动安装可运行 bash WorkBuddy.command --open 或直接打开 TizzyQ Dot.xcodeproj。"
  echo "在 Xcode 的 Settings → Apple Accounts 登录，在 TizzyQDotPhone 和 TizzyQDotWatch 的 Signing & Capabilities 选择同一 Team。"
  echo "选择 TizzyQDotPhone 方案和已连接的 iPhone，按 ⌘R。"
}
watch_steps() {
  echo "请在 iPhone 的 Watch App → 所有手表中选中目标手表。一次只连接一块表。"
  echo "请在 iPhone 的 Watch App → 我的手表 → App（部分版本直接下滑）→ 可用 App 找到 TizzyQ Dot，轻点「安装」。"
  echo "若已在「已安装到 Apple Watch」中，请直接在手表上打开 TizzyQ Dot。"
  echo "开发版可能需要在 iPhone 和手表的「设置 → 隐私与安全性」开启开发者模式。"
}

[[ "$#" -le 1 ]] || { usage; exit 64; }
mode="${1:---help}"
case "$mode" in
  --check|--devices|--install|--mac|--open) ;;
  --repair-s6|--verify-s6) watch_kind=s6; watch_name="Apple Watch Series 6" ;;
  --repair-ultra3|--verify-ultra3) watch_kind=ultra3; watch_name="Apple Watch Ultra 3" ;;
  --help|-h) usage; exit 0 ;;
  *) usage; exit 64 ;;
esac

echo "TizzyQ Dot"
[[ "$(uname -s)" == Darwin ]] || fail 1 "需要在装有完整 Xcode 的 Mac 上执行。"
[[ -f "$project/project.pbxproj" && -f Config.xcconfig ]] || fail 1 "工程不完整。请先解压整个文件夹。"
arch="$(uname -m)"
system_version="$(sw_vers -productVersion)"
echo "macOS $system_version · $arch"
if [[ "$arch" == x86_64 ]]; then
  case "$system_version" in
    26.0|26.0.*|26.1|26.1.*|15.*) echo "Intel Mac 建议在 Sequoia 15.6+ 或 Tahoe 26.0–26.1 使用 Xcode 26.3。" ;;
    26.*) echo "Intel Mac 在 Tahoe 26.2+ 建议使用 Xcode 26.6。" ;;
    *) echo "Intel Mac 请检查是否支持 macOS 15.6 或更高版本上的 Xcode 26。" ;;
  esac
fi
selected="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
if [[ "$selected" == *.app ]]; then selected="$selected/Contents/Developer"; fi
xv=""
for dev in "$selected" /Applications/Xcode.app/Contents/Developer /Applications/Xcode*.app/Contents/Developer; do
  [[ -x "$dev/usr/bin/xcodebuild" ]] || continue
  if ! version="$(DEVELOPER_DIR="$dev" "$dev/usr/bin/xcodebuild" -version 2>/dev/null | awk '/^Xcode / {print $2}')"; then continue; fi
  major="${version%%.*}"
  [[ "$major" =~ ^[0-9]+$ ]] || continue
  (( major >= 26 )) || continue
  if [[ "$arch" == x86_64 ]] && (( major >= 27 )); then continue; fi
  export DEVELOPER_DIR="$dev"
  xv="$version"
  break
done
[[ -n "$xv" ]] || fail 1 "请安装并打开兼容的 Xcode 26，完成组件安装和许可。Intel Mac 配 macOS 15.6+ 可选 Xcode 26.3，见 https://developer.apple.com/download/all/?q=Xcode%2026.3"
echo "使用 Xcode $xv"
# devicectl versions differ in their handling of "-" for --json-output.
# Use a short-lived private directory and remove this invocation's file only.
read_inventory() (
  dir="$(mktemp -d "${TMPDIR:-/tmp}/tizzyqdot.XXXXXXXX")" || exit 3
  trap 'rm -f "$dir/devices.json"; rmdir "$dir" 2>/dev/null || true' EXIT
  xcrun devicectl list devices --timeout 20 --json-output "$dir/devices.json" >/dev/null 2>&1 || exit 3
  [[ -s "$dir/devices.json" ]] || exit 3
  xcrun --sdk macosx swift Support/FindPhone.swift "$@" < "$dir/devices.json" || exit 3
)
if [[ "$mode" == --devices ]]; then
  echo "用户提供的版本 · iPhone 27.2.1 · Ultra 3 27.2.1（24S132）· Series 6 26.6（23U5040d，测试版 2）"
  echo "下方显示 Xcode 识别结果。未列出的手表请到 iPhone 的 Watch App 检查。"
  for sdk in iphoneos watchos; do
    version="$(xcrun --sdk "$sdk" --show-sdk-version 2>/dev/null)" || fail 1 "请先在 Xcode 中安装 $sdk 平台。"
    echo "$sdk SDK $version"
  done
  echo "SDK 版本是编译环境，设备版本由 Xcode 另行报告。"
  read_inventory --report || fail 3 "请打开 Xcode → Window → Devices and Simulators，检查设备配对。"
  exit 0
fi
if [[ "$mode" != --verify-* ]]; then mkdir -p "$build"; fi
xc="$DEVELOPER_DIR/usr/bin/xcodebuild"

# Generate once per working copy. Never replace existing local settings.
ensure_prefix() {
  if [[ ! -e Personal.xcconfig ]]; then
    local suffix
    suffix="$(uuidgen | tr -d '-' | cut -c1-10 | tr '[:upper:]' '[:lower:]')"
    [[ "$suffix" =~ ^[a-f0-9]{10}$ ]] || fail 1 "无法创建本地应用标识前缀。"
    (set -C; printf 'BUNDLE_PREFIX = app.local.tizzyq%s\n' "$suffix" > Personal.xcconfig) ||
      fail 1 "无法创建 Personal.xcconfig，请确认解压文件夹可写。"
  fi
}
open_project() {
  ensure_prefix
  manual
  open -a "${DEVELOPER_DIR%/Contents/Developer}" "$project" || open "$project" || fail 1 "请在访达中打开 TizzyQ Dot.xcodeproj。"
}
mac_only() {
  ensure_prefix
  local app="$build/Mac/Build/Products/Release/TizzyQ Dot.app"
  echo "正在构建 Mac 端（含健康日记和遥控）…"
  "$xc" -project "$project" -scheme TizzyQDotMac -configuration Release \
    -destination "platform=macOS,arch=$arch" -derivedDataPath "$build/Mac" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= ONLY_ACTIVE_ARCH=YES \
    build >"$build/mac.log" 2>&1 || fail 6 "Mac 构建失败。请在本机查看 .local-build/mac.log。"
  [[ "$(plutil -extract CFBundleDisplayName raw -o - "$app/Contents/Info.plist")" == "TizzyQ Dot" ]] || fail 6 "Mac 应用名不符，请检查工程配置。"
  codesign --verify --strict "$app" >>"$build/mac.log" 2>&1 || fail 6 "Mac 应用签名校验失败，请查看 .local-build/mac.log。"
  open "$app" || fail 6 "无法启动 Mac 接收端，请查看 .local-build/Mac/Build/Products/Release。"
  echo "已请求打开 Mac 接收端。下次可直接双击 OpenMac.command。"
}
if [[ "$mode" == --open ]]; then open_project; exit 0; fi
if [[ "$mode" == --mac ]]; then mac_only; exit 0; fi

# Validate the actual embedded pair, not just the success status of the compiler.
verify_pair() {
  local app="$1" watch="$1/Watch/TizzyQDotWatch.app" phoneid companion watchid
  [[ -f "$app/TizzyQDotPhone" && -f "$watch/TizzyQDotWatch" ]] || return 1
  local item
  for item in "$app" "$watch"; do
    [[ "$(plutil -extract CFBundleDisplayName raw -o - "$item/Info.plist")" == "TizzyQ Dot" ]] || return 1
    [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$item/Info.plist")" == "$app_version" &&
       "$(plutil -extract CFBundleVersion raw -o - "$item/Info.plist")" == "$app_build" ]] || {
      echo "请检查手机和手表构建版本，需同为 $app_version ($app_build)。"
      return 1
    }
  done
  local usage_key
  for usage_key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSHealthShareUsageDescription NSHealthUpdateUsageDescription; do
    [[ -n "$(plutil -extract "$usage_key" raw -o - "$app/Info.plist")" ]] || {
      echo "iPhone Info.plist 缺少 $usage_key"
      return 1
    }
  done
  [[ -n "$(plutil -extract NSMicrophoneUsageDescription raw -o - "$watch/Info.plist")" ]] || {
    echo "Watch Info.plist 缺少 NSMicrophoneUsageDescription"
    return 1
  }
  case "$(plutil -extract WKApplication raw -o - "$watch/Info.plist" 2>/dev/null)" in
    true|YES|1) ;;
    *) echo "Watch Info.plist 缺少 WKApplication 声明。"; return 1 ;;
  esac
  phoneid="$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" || return 1
  companion="$(plutil -extract WKCompanionAppBundleIdentifier raw -o - "$watch/Info.plist")" || return 1
  watchid="$(plutil -extract CFBundleIdentifier raw -o - "$watch/Info.plist")" || return 1
  [[ -n "$phoneid" && "$companion" == "$phoneid" && "$watchid" == "$phoneid.watchkitapp" ]]
}
diagnose_install() {
  local trace="$1"
  if grep -Eiq 'device.*locked|passcode|unlock|0xe8000015' "$trace"; then
    echo "请解锁设备。重启后需输入密码，并确认已启用开发者模式。"
  elif grep -Eiq 'developer mode|DeveloperModeDisabled' "$trace"; then
    echo "请分别在手机、手表上检查「设置 → 隐私与安全性 → 开发者模式」。重启后要再次确认。"
  elif grep -Eiq 'provision|signature|entitlement|0xe800801[568]|application-identifier' "$trace"; then
    echo "请核对原工程的 Personal.xcconfig、签名团队及设备注册。不要先删除原应用。"
  elif grep -Eiq 'insufficient.*space|no space left|disk full' "$trace"; then
    echo "设备存储空间可能不足，请检查剩余容量。"
  elif grep -Eiq 'tunnel|not paired|timeout|timed out|usbmux|not connected|device support|developer disk image' "$trace"; then
    echo "请用数据线连接配对 iPhone，保持手表解锁并靠近，在 Xcode 中确认设备已就绪。"
  fi
}
app="$build/Phone/Build/Products/Debug-iphoneos/TizzyQDotPhone.app"
if [[ -n "$watch_kind" ]]; then
  source Support/WatchInstall.sh
  if [[ "$mode" == --verify-* ]]; then watch_verify_only; exit 0; fi
fi
echo "1/3  检查 Apple 平台与本地测试…"
for sdk in macosx iphoneos watchos; do
  xcrun --sdk "$sdk" --show-sdk-version >/dev/null 2>&1 ||
    fail 1 "缺少 $sdk 平台，请在 Xcode → Settings → Components 安装 iOS 和 watchOS。"
done
xcrun --sdk macosx swiftc -swift-version 5 Shared/Protocol.swift Shared/Pairing.swift Tests/ProtocolTests.swift \
  -o "$build/test-protocol" >"$build/protocol.log" 2>&1 &&
  "$build/test-protocol" >>"$build/protocol.log" 2>&1 ||
  fail 2 "协议检查失败。请在本机查看 .local-build/protocol.log。"
xcrun --sdk macosx swiftc -swift-version 5 Shared/Dialogue.swift Tests/DialogueTests.swift \
  -o "$build/test-dialogue" >"$build/dialogue.log" 2>&1 &&
  "$build/test-dialogue" >>"$build/dialogue.log" 2>&1 ||
  fail 2 "对话检查失败。请在本机查看 .local-build/dialogue.log。"

# Offline tests run in separate processes. These test executables never load
# production credentials. HTTP requests stay inside a local URLProtocol.
verify_feature() {
  local name="$1"
  shift
  xcrun --sdk macosx swiftc -swift-version 5 "$@" -o "$build/test-$name" >"$build/$name.log" 2>&1 &&
      "$build/test-$name" >>"$build/$name.log" 2>&1 ||
      fail 2 "检查未通过。请在本机查看 .local-build/$name.log。"
}
verify_feature health Shared/HealthReport.swift Tests/HealthTests.swift
verify_feature xem Shared/Dialogue.swift Phone/XEMClient.swift Tests/XEMTests.swift
verify_feature activity Shared/ActivitySummary.swift Tests/ActivityTests.swift
verify_feature workouts Shared/WorkoutRules.swift Tests/WorkoutTests.swift
verify_feature cloud Shared/Dialogue.swift Phone/ModelCatalog.swift Phone/Intelligence.swift Tests/CloudTests.swift
verify_feature images Shared/Dialogue.swift Phone/ImageService.swift Tests/ImageTests.swift
verify_feature realtime Shared/Dialogue.swift Phone/ModelCatalog.swift Phone/RealtimeVoice.swift Tests/RealtimeTests.swift
verify_feature mood Shared/MoodRules.swift Tests/MoodTests.swift
verify_feature codec Shared/Dialogue.swift Shared/WristCodec.swift Tests/CodecTests.swift
verify_feature live Shared/Dialogue.swift Phone/ModelCatalog.swift Phone/RealtimeVoice.swift Phone/LiveSocket.swift Tests/LiveSocketTests.swift
verify_feature project Phone/ProjectContext.swift Tests/ProjectTests.swift
verify_feature mail Phone/DotMail.swift Tests/DotMailTests.swift
verify_feature relay Shared/Dialogue.swift Shared/WristCodec.swift Shared/LiveProtocol.swift Phone/LiveRelay.swift Tests/RelayTests.swift

echo "2/3  未签名构建 iPhone 应用和内嵌的 Apple Watch 应用…"
"$xc" -project "$project" -scheme TizzyQDotPhone -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$build/Check" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO \
  build >"$build/check.log" 2>&1 ||
  fail 2 "未签名构建失败。请在本机查看 .local-build/check.log 或用 Xcode 检查源码。"
echo "3/3  核对内嵌应用与配套标识…"
verify_pair "$build/Check/Build/Products/Debug-iphoneos/TizzyQDotPhone.app" >>"$build/check.log" 2>&1 ||
  fail 2 "iPhone 或手表缺少组件、权限说明或配套标识不匹配。请查看 .local-build/check.log。"
echo "本地测试和未签名构建通过。"
if [[ "$mode" == --check ]]; then
  echo "未申请开发签名，未安装到设备。"
  exit 0
fi

echo "检查已配对且启用开发者模式的 iPhone…"
if ! candidate="$(read_inventory 2>"$build/device.log")"; then
  fail 3 "无法读取设备列表。请在 Xcode → Window → Devices and Simulators 确认已完成配对。"
fi
case "$candidate" in
  none) fail 3 "没有可安装的 iPhone。请用数据线连接 iOS 17 或更高版本的 iPhone，解锁、信任 Mac 并开启开发者模式。";;
  multiple) manual; fail 3 "检测到多部可用的 iPhone。请只连接目标手机，或在 Xcode 中手动选择。";;
  invalid|"") fail 3 "无法识别 Xcode 设备数据。请在 Xcode 中手动选择 iPhone。";;
esac
udid="${candidate%% *}"
handle="${candidate#* }"
[[ "$udid" =~ ^[0-9A-Fa-f-]{24,40}$ && "$handle" =~ ^[0-9A-Fa-f-]{36}$ ]] ||
  fail 3 "设备标识无效，未执行安装。"

# Read only public development certificates, never keys or account credentials.
certificate_teams() {
  security find-certificate -a -c 'Apple Development:' -p 2>/dev/null | (
    cert=""
    while IFS= read -r line; do
      if [[ "$line" == '-----BEGIN CERTIFICATE-----' ]]; then cert=""; fi
      cert="$cert$line"$'\n'
      if [[ "$line" == '-----END CERTIFICATE-----' ]]; then
        if printf '%s' "$cert" | openssl x509 -noout -checkend 0 >/dev/null 2>&1; then
          printf '%s' "$cert" | openssl x509 -noout -subject -nameopt RFC2253 |
            sed 's/^subject=//' | tr ',' '\n' | sed -nE 's/^[[:space:]]*OU=([A-Z0-9]{10})$/\1/p'
        fi
      fi
    done
  ) | sort -u || true
}
ensure_prefix
team="$(sed -nE 's/^[[:space:]]*TEAM_ID[[:space:]]*=[[:space:]]*([^[:space:]]*)[[:space:]]*$/\1/p' Personal.xcconfig)"
if [[ -n "$team" && ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then fail 3 "请确认 Personal.xcconfig 仅含一个有效 TEAM_ID。"; fi
if [[ -z "$team" ]] && ! grep -Eq 'DEVELOPMENT_TEAM = "?[A-Z0-9]{10}"?;' "$project/project.pbxproj"; then
  team="$(certificate_teams)"
  if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    manual
    fail 3 "未能识别唯一的 Apple 开发团队。请手动选择，或在 Personal.xcconfig 中填写 TEAM_ID。"
  fi
fi

echo "向 Xcode 请求自动开发签名并构建。Xcode 可能向 Apple 注册应用标识和设备。"
log="$build/phone.log"
if [[ -n "$watch_kind" ]]; then watch_prepare; fi
"$xc" -project "$project" -scheme TizzyQDotPhone -configuration Debug \
  -destination "platform=iOS,id=$udid" -derivedDataPath "$build/Phone" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration TEAM_ID="$team" ONLY_ACTIVE_ARCH=NO build >"$log" 2>&1 || {
    manual
    if grep -Eiq 'Unable to find a destination|ineligible destinations|device support files|developer disk image|is not available because|not supported by this version of Xcode' "$log"; then
      fail 4 "Xcode 未能准备真机目标。请用 --devices 检查设备，在 Xcode 等待 Prepare for Development 完成。若支持仍不足，可改用 Apple 芯片 Mac 和兼容的 Xcode 27.2。"
    fi
    if grep -Eiq 'healthkit|com.apple.developer.healthkit' "$log"; then
      fail 4 "请在 Xcode 核对 iPhone 端 HealthKit 能力及签名。健康权限受限时，先读安装指南中的手动填写方案。"
    fi
    fail 4 "签名构建未完成。请检查 Apple 账户及开发团队。具体错误仅写入本机 .local-build/phone.log。"
  }
verify_pair "$app" >>"$log" 2>&1 || fail 4 "签名应用缺少手表组件或标识不匹配，未安装。"
codesign --verify --strict "$app/Watch/TizzyQDotWatch.app" >>"$log" 2>&1 &&
  codesign --verify --strict "$app" >>"$log" 2>&1 ||
  fail 4 "应用签名验证失败，未安装。请查看 .local-build/phone.log。"
echo "正在将 TizzyQ Dot 安装到 iPhone…"
xcrun devicectl device install app --device "$handle" "$app" >>"$log" 2>&1 || {
  manual
  diagnose_install "$log"
  fail 5 "iPhone 安装未完成。请确认设备已解锁，查看 .local-build/phone.log。"
}
echo "Xcode 已报告 iPhone 安装成功。尚未验证手表安装。"
if [[ -n "$watch_kind" ]]; then watch_finish; else watch_steps; fi
