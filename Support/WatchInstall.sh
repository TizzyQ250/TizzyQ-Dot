# Sourced by WorkBuddy.command. Mac Bash 3.2 compatible.
watch_app="$app/Watch/TizzyQDotWatch.app"
watch_id=""
watch_log="$build/watch.log"
verify_install() {
  xcrun --sdk macosx swift Support/VerifyInstall.swift "$@"
}
watch_incomplete() {
  printf '\n%s · %s\n' "$watch_name" "$1" >&2
  watch_steps
  echo "也可在 Xcode 用同一团队选择 TizzyQDotWatch → 对应实体手表，按 ⌘R。"
  echo "安装后可运行 bash WorkBuddy.command --verify-$watch_kind 只读检查。"
  exit 7
}
selected_watch() {
  local selected_id
  selected_id="$(read_inventory --watch-id "$watch_kind")" || return 1
  [[ "$selected_id" =~ ^([a-fA-F0-9]{8}-[a-fA-F0-9]{16}|[a-fA-F0-9]{40})$ ]] || return 1
  printf '%s\n' "$selected_id"
}
watch_bundle() {
  local bundle
  bundle="$(plutil -extract CFBundleIdentifier raw -o - "$watch_app/Info.plist")" || return 1
  [[ "$bundle" =~ ^[A-Za-z0-9.-]+\.watchkitapp$ ]] || return 1
  printf '%s\n' "$bundle"
}
# Use the exact bundle identifier. Never retain the raw device application list.
installed_on_watch() (
  local temp
  temp="$(mktemp -d "${TMPDIR:-/tmp}/tizzyqapps.XXXXXXXX")" || exit 7
  trap 'rm -f "$temp/apps.json"; rmdir "$temp" 2>/dev/null || true' EXIT
  xcrun devicectl device info apps --device "$watch_id" --timeout 30 \
    --bundle-id "$watch_bundle_id" --json-output "$temp/apps.json" >/dev/null 2>&1 ||
  xcrun devicectl device info apps --device "$watch_id" --timeout 30 \
    --filter "bundleIdentifier == '$watch_bundle_id'" --json-output "$temp/apps.json" >/dev/null 2>&1 || exit 7
  [[ -s "$temp/apps.json" ]] || exit 7
  verify_install installed "$watch_bundle_id" "$app_version" "$app_build" < "$temp/apps.json"
)
watch_confirmed() {
  echo "已从 $watch_name 的应用列表核对 TizzyQ Dot $app_version ($app_build)。"
  echo "请在表上打开应用，进入「工具 → 通话自检」确认与当前 iPhone 的通信。"
}
watch_verify_only() {
  verify_pair "$app" >/dev/null 2>&1 ||
    watch_incomplete "需要本目录中同版本的签名构建产物来核对应用标识。也可直接查看 iPhone 里当前手表的安装状态。"
  watch_bundle_id="$(watch_bundle)" || watch_incomplete "手表应用标识无效。"
  watch_id="$(selected_watch)" || watch_incomplete "无法唯一确定在线手表。"
  installed_on_watch || watch_incomplete "尚未核实手表上的版本。"
  watch_confirmed
}
# Xcode can register a new watch when it is a build destination. If unavailable,
# the signed iPhone build may already contain a valid profile for this watch.
watch_prepare() {
  echo "请确认 iPhone 的 Watch App 已选中 $watch_name。正在检查 Xcode 的可用设备…"
  : >"$watch_log"
  watch_id="$(selected_watch)" || {
    watch_id=""
    echo "没有唯一可用的 $watch_name。仅继续安装 iPhone 配套包，跳过手表直装。"
    return 0
  }
  if "$xc" -project "$project" -scheme TizzyQDotWatch -showdestinations -destination-timeout 25 2>>"$watch_log" |
     verify_install destination "$watch_id" 2>>"$watch_log"; then
    echo "准备 $watch_name 的开发签名…"
    "$xc" -project "$project" -scheme TizzyQDotWatch -configuration Debug \
      -destination "platform=watchOS,id=$watch_id" -destination-timeout 60 -derivedDataPath "$build/Phone" \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration TEAM_ID="$team" ONLY_ACTIVE_ARCH=NO \
      build >>"$watch_log" 2>&1 ||
      echo "Xcode 未完成手表预构建。将检查手机内嵌包的签名和设备授权。"
  else
    echo "Xcode 尚未列出这块表作为运行目标。将核对手机内嵌的开发描述文件。"
  fi
}
profile_team() {
  local target="$1" device="$2" bundle="$3"
  [[ -s "$target/embedded.mobileprovision" ]] || return 1
  security cms -D -i "$target/embedded.mobileprovision" 2>>"$watch_log" |
    verify_install profile "$device" "$bundle"
}
watch_finish() {
  local current phone_bundle_id phone_team watch_team
  [[ -n "$watch_id" ]] || watch_incomplete "仅完成手机端安装，未指定其他手表。"
  current="$(selected_watch)" || watch_incomplete "手表离线或无法唯一确认，已停止直装。"
  [[ "$current" == "$watch_id" ]] || watch_incomplete "手表连接已变化，请重新核对。"
  watch_bundle_id="$(watch_bundle)" || watch_incomplete "手表标识不符合要求。"
  phone_bundle_id="$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" ||
    watch_incomplete "无法读取手机端标识。"
  phone_team="$(profile_team "$app" "$udid" "$phone_bundle_id")" ||
    watch_incomplete "无法核实 iPhone 开发描述文件。"
  watch_team="$(profile_team "$watch_app" "$watch_id" "$watch_bundle_id")" ||
    watch_incomplete "手表授权未通过。请在 Xcode 选中这块表重新签名。"
  [[ -n "$phone_team" && "$watch_team" == "$phone_team" ]] ||
    watch_incomplete "请给手机和手表选择同一个开发团队。"
  echo "正在向 $watch_name 请求安装已签名的手表应用，不卸载旧版…"
  if ! xcrun devicectl device install app --device "$watch_id" "$watch_app" --timeout 180 >>"$watch_log" 2>&1; then
    diagnose_install "$watch_log"
    watch_incomplete "直装未完成。详见本机 .local-build/watch.log。"
  fi
  echo "工具已接受安装，正在核对手表上的应用标识和版本…"
  if ! installed_on_watch 2>>"$watch_log"; then
    sleep 3
    installed_on_watch || watch_incomplete "安装请求已提交，尚未核实设备上的版本。请稍后复查。"
  fi
  watch_confirmed
}
