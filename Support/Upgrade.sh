# Sourced by WorkBuddy.command. Keep compatibility with macOS Bash 3.2.
verify_install() {
  xcrun --sdk macosx swift Support/VerifyInstall.swift "$@"
}
mac_status() {
  xcrun --sdk macosx swift Support/MacStatus.swift "$1" "$build/Mac/Build/Products/Release/TizzyQ Dot.app"
}
# A previous version may have a randomly generated prefix. Match its name AND
# suffix, never infer its identity from the name alone. Private snapshot only.
phone_apps() (
  local handle="$1" purpose="$2" tmp
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/tizzyqphone.XXXXXXXX")" || exit 3
  trap 'rm -f "$tmp/apps.json"; rmdir "$tmp" 2>/dev/null || true' EXIT
  if [[ "$purpose" == verify ]]; then
    xcrun devicectl device info apps --device "$handle" --timeout 30 \
      --bundle-id "$phone_bundle" --json-output "$tmp/apps.json" >/dev/null 2>&1 ||
    xcrun devicectl device info apps --device "$handle" --timeout 30 \
      --filter "bundleIdentifier == '$phone_bundle'" --json-output "$tmp/apps.json" >/dev/null 2>&1 || exit 3
    verify_install installed "$phone_bundle" "$app_version" "$app_build" < "$tmp/apps.json"
  else
    xcrun devicectl device info apps --device "$handle" --timeout 30 \
      --filter "bundleIdentifier ENDSWITH '.WristPad' OR name == 'TizzyQ Dot' OR name == 'TizzyQDotPhone'" \
      --json-output "$tmp/apps.json" >/dev/null 2>&1 ||
    xcrun devicectl device info apps --device "$handle" --timeout 30 \
      --installed-by-user --json-output "$tmp/apps.json" >/dev/null 2>&1 || exit 3
    if [[ "$purpose" == diagnose ]]; then
      verify_install previous - - < "$tmp/apps.json"
    else
      verify_install previous "$app_version" "$app_build" < "$tmp/apps.json"
    fi
  fi
)
# Only interpret literal per-user options supported by this project. Never
# source xcconfig as shell code. Xcode handles complex settings in manual mode.
setting() {
  local key="$1"
  awk -v key="$key" '
    FNR==1 {seen=0}
    {sub(/\/\/.*/, ""); sub(/^[ \t]*/, ""); sub(/[ \r\t]*$/, "")}
    $0 ~ ("^" key "([ \t=]|\\[)") {
      if (++seen > 1 || $0 !~ ("^" key "[ \t]*=")) exit 1
      sub(/^[^=]+=[ \t]*/, ""); value=$0
    }
    END { print value }
  ' Config.xcconfig "${2:-/dev/null}"
}
read_settings() {
  local personal=/dev/null entitlements flag
  has_config=no
  if [[ -e Personal.xcconfig || -L Personal.xcconfig ]]; then
    [[ -f Personal.xcconfig && ! -L Personal.xcconfig ]] || return 1
    personal=Personal.xcconfig
    has_config=yes
  fi
  prefix="$(setting BUNDLE_PREFIX "$personal")" || return 1
  [[ "$prefix" =~ ^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*$ ]] || return 1
  team="$(setting TEAM_ID "$personal")" || return 1
  [[ -z "$team" || "$team" =~ ^[A-Z0-9]{10}$ ]] || return 1
  entitlements="$(setting DOT_ENTITLEMENTS "$personal")" || return 1
  flag="$(setting DOT_HEALTH_FLAG "$personal")" || return 1
  if [[ -z "$entitlements" && -z "$flag" ]]; then
    health_mode=off
    echo "本工程为手动填写模式，未启用 HealthKit，无法自动读取健康数据。"
  elif [[ "$entitlements" == Phone/Health.entitlements && "$flag" == DOT_HEALTH ]]; then
    health_mode=on
  else
    echo "DOT_HEALTH_FLAG 与 DOT_ENTITLEMENTS 配置不一致。请同时启用或同时清空。"
    return 1
  fi
}
prepare_identity() {
  local previous project_team
  read_settings || fail 3 "请检查 Config.xcconfig 和原 Personal.xcconfig 的前缀、团队及健康选项。"
  previous="$(phone_apps "$handle" before)" || fail 3 "未能核对手机上的原应用，请解锁 iPhone，在 Xcode 中确认连接后重试。"
  original_team=-
  save_prefix=no
  if [[ "$previous" == none ]]; then
    [[ "$mode" != --upgrade ]] || fail 3 "没有找到已安装的 TizzyQ Dot，已停止覆盖。确认首次安装才可使用 --install。"
    if [[ "$has_config" == no ]]; then
      ensure_prefix
      read_settings || fail 3 "无法读取首次安装配置。"
    fi
  else
    local original old_version old_build
    read -r original original_team old_version old_build <<< "$previous"
    if [[ "$has_config" == yes && "$prefix" != "$original" ]]; then
      fail 3 "现有 Personal.xcconfig 与手机上原版应用标识不同。请恢复原工程的配置，不要卸载。"
    fi
    prefix="$original"
    if [[ "$has_config" == no ]]; then save_prefix=yes; fi
    echo "已定位 iPhone 上的 TizzyQ Dot $old_version ($old_build)，沿用原应用标识。"
    if [[ "$original_team" == - ]]; then
      echo "设备未报告旧版团队。请确认使用原开发团队，覆盖资格由 iOS 最终核验。"
    fi
  fi
  phone_bundle="$prefix.WristPad"
  project_team="$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM = "?([A-Z0-9]{10})"?;.*/\1/p' "$project/project.pbxproj" | sort -u)"
  [[ -z "$project_team" || "$project_team" =~ ^[A-Z0-9]{10}$ ]] || fail 3 "Xcode 工程包含不同开发团队，请先统一签名。"
  if [[ -n "$project_team" ]]; then
    [[ -z "$team" || "$team" == "$project_team" ]] || fail 3 "工程与本机配置的开发团队不同，已停止。"
    team="$project_team"
  fi
  if [[ "$original_team" != - ]]; then
    [[ -z "$team" || "$team" == "$original_team" ]] || fail 3 "现有签名团队与旧版不同。请恢复原开发团队，未执行覆盖。"
    team="$original_team"
  fi
  if [[ -z "$team" ]]; then team="$(certificate_teams)"; fi
  if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    manual
    fail 3 "未能识别唯一的 Apple 开发团队。请手动选择，或在 Personal.xcconfig 中填写原 TEAM_ID。"
  fi
}
save_identity() {
  [[ "$save_prefix" == yes ]] || return 0
  (set -C; printf 'BUNDLE_PREFIX = %s\nTEAM_ID = %s\n' "$prefix" "$team" > Personal.xcconfig) ||
    fail 5 "iPhone 已更新，但无法安全保存本机配置。请核对目录权限后重试，不要卸载。"
  echo "已在本机 Personal.xcconfig 保存沿用的应用前缀和开发团队。"
}
# Validate the actual signed entitlements AND Apple's embedded profile. Never
# report the signed data, profile contents or device IDs to the terminal.
signed_target() (
  local target="$1" device="$2" bundle="$3" expected="$4" health="$5" tmp
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/tizzyqsign.XXXXXXXX")" || exit 4
  trap 'rm -f "$tmp/entitlements.plist"; rmdir "$tmp" 2>/dev/null || true' EXIT
  [[ -s "$target/embedded.mobileprovision" ]] || exit 4
  codesign --verify --strict "$target" >/dev/null 2>&1 || exit 4
  codesign -d --entitlements - --xml "$target" >"$tmp/entitlements.plist" 2>/dev/null || exit 4
  security cms -D -i "$target/embedded.mobileprovision" 2>/dev/null |
    verify_install signed "$device" "$bundle" "$expected" "$health" "$tmp/entitlements.plist"
)
validate_signing() {
  local phone_team watch_team actual
  actual="$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist" 2>/dev/null)" || return 1
  [[ "$actual" == "$phone_bundle" ]] || { echo "签名构建的应用标识与安装目标不符。"; return 1; }
  phone_team="$(signed_target "$app" "$1" "$phone_bundle" "${team:--}" "$health_mode")" || return 1
  watch_team="$(signed_target "$app/Watch/TizzyQDotWatch.app" - "$phone_bundle.watchkitapp" "$phone_team" off)" || return 1
  [[ -n "$phone_team" && "$watch_team" == "$phone_team" ]] || return 1
  echo "本地 iPhone 与内嵌手表应用签名、标识及描述文件匹配。"
  if [[ "$health_mode" == on ]]; then
    echo "iPhone 签名与描述文件均包含 HealthKit。实际读取权限请在手机内检查。"
  fi
}
verify_mac() {
  local target="$1" plist="$1/Contents/Info.plist"
  [[ "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" == "TizzyQ Dot" &&
     "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$prefix.WristPad.mac" &&
     "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "$app_version" &&
     "$(plutil -extract CFBundleVersion raw -o - "$plist")" == "$app_build" &&
     -n "$(plutil -extract NSBluetoothAlwaysUsageDescription raw -o - "$plist")" ]] || return 1
  codesign --verify --strict "$target"
}
diagnose() {
  local candidate previous original old_team old_version old_build uid=- mac
  mac="$build/Mac/Build/Products/Release/TizzyQ Dot.app"
  mac_status report || echo "无法读取 Mac 进程状态。"
  read_settings || fail 3 "请检查 Personal.xcconfig 的应用前缀、团队及健康配置。"
  if [[ -d "$mac" ]]; then
    if verify_mac "$mac" >/dev/null 2>&1; then
      echo "本地 Mac 端 $app_version ($app_build) 的标识、签名与蓝牙说明通过核对。"
    else
      echo "本地 Mac 版本、标识、签名或蓝牙权限说明有误，请运行 --mac 重新构建。"
    fi
  else
    echo "当前工程尚无 Mac 构建，运行 --mac 可构建并启动。"
  fi
  if candidate="$(read_inventory)" && [[ "$candidate" == *" "* ]]; then
    uid="${candidate%% *}"
    if previous="$(phone_apps "${candidate#* }" diagnose)"; then
      if [[ "$previous" == none ]]; then
        echo "没有查到已安装的 iPhone 端。"
      else
        read -r original old_team old_version old_build <<< "$previous"
        echo "iPhone 已安装 TizzyQ Dot $old_version ($old_build)。"
        if [[ "$has_config" == no ]]; then
          echo "未找到本机配置，--upgrade 将沿用手机上的原标识。"
        elif [[ "$prefix" != "$original" || ( -n "$team" && "$old_team" != - && "$team" != "$old_team" ) ]]; then
          echo "原版标识或开发团队与当前配置不同，请恢复旧版 Personal.xcconfig。"
        else
          echo "本机配置与已装应用的标识相同。"
        fi
      fi
    else
      echo "未能确认 iPhone 上的旧版，请在 Xcode 核对。"
    fi
  else
    echo "没有唯一可用的 iPhone，跳过设备端的应用检查。"
  fi
  phone_bundle="$prefix.WristPad"
  if [[ ! -d "$app" ]]; then
    echo "本目录还没有 iPhone 签名包，无法核对 HealthKit 签名。"
  elif verify_pair "$app" && validate_signing "$uid"; then
    echo "以上签名检查仅针对本机产物。麦克风、蓝牙和健康授权需要在设备上确认。"
  else
    echo "本机签名包验证未通过，请在 Xcode 检查原团队、版本和权限说明。"
  fi
}
