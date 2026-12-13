#!/bin/bash
# Double-click to update an existing installation. No uninstall or forced quit.
set -u
cd "$(dirname "$0")" || exit 1
echo "TizzyQ Dot 3.6 · 请解锁并只连接目标 iPhone。Xcode 可能向 Apple 注册应用标识和设备。"
echo "先更新 iPhone 和内嵌手表包，再构建并检查 Mac 端。请在菜单栏正常退出旧版 Mac 程序。"
/bin/bash ./WorkBuddy.command --upgrade && /bin/bash ./WorkBuddy.command --mac
status=$?
if [[ -t 0 ]]; then printf '\n按回车键结束。'; IFS= read -r _ || true; fi
exit "$status"
