#!/bin/bash
# 交互入口。自动化请使用 WorkBuddy.command。
set -u
cd "$(dirname "$0")" || exit 1

if [[ "$#" -gt 0 ]]; then exec /bin/bash ./WorkBuddy.command "$@"; fi
if [[ ! -t 0 ]]; then
  echo "非交互运行请使用 bash WorkBuddy.command --check 或 --install。"
  exit 64
fi
cat <<'MENU'
TizzyQ Dot 3.5

  1  安装 iPhone 和手表应用
     先检查源码，再用 Xcode 自动签名。可能向 Apple 注册设备和应用标识。
     只连接你准备安装的 iPhone，解锁并信任这台 Mac。
  2  构建并启动 Mac 端（健康日记和遥控）
  3  仅检查源码与未签名构建
  4  在 Xcode 中手动选择团队和设备
  5  只读检查 iPhone 和 Apple Watch 的版本、配对与开发者模式
  6  修复 Series 6 安装（签名后覆盖安装 iPhone 配套包，再尝试手表直装）
  7  修复 Ultra 3 安装（同上）
     先在手机的 Watch App → 所有手表选中对应设备，每次只处理一块表。
     修复可能向 Apple 注册设备及应用标识。不会卸载原应用。
  8  只核对 Series 6 安装版本
  9  只核对 Ultra 3 安装版本
  d  只读诊断 Mac 进程、开发环境、设备、手机版本与本地签名
  u  原标识覆盖 iPhone 和内嵌手表包，不卸载。Xcode 可能注册设备及应用标识。
     要同时更新 Mac 端，请双击 Update.command。
  q  退出

MENU
printf '请输入选项并按回车键。'
IFS= read -r choice || exit 1
case "$choice" in
  1) option=--install ;;
  2) option=--mac ;;
  3) option=--check ;;
  4) option=--open ;;
  5) option=--devices ;;
  6) option=--repair-s6 ;;
  7) option=--repair-ultra3 ;;
  8) option=--verify-s6 ;;
  9) option=--verify-ultra3 ;;
  d|D) option=--diagnose ;;
  u|U) option=--upgrade ;;
  q|Q|"") exit 0 ;;
  *) echo "未识别此选项。"; exit 64 ;;
esac
/bin/bash ./WorkBuddy.command "$option"
status=$?
printf '\n按回车键结束。'
IFS= read -r _ || true
exit "$status"
