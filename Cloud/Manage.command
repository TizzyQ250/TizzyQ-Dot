#!/bin/bash
# Personal relay. Prompts and pairing codes are never command line arguments.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin"
config="${XDG_CONFIG_HOME:-$HOME/.config}/tizzyq-dot"
settings="$config/cloud.env"
die() { printf '%s\n' "$1" >&2; exit 1; }
help_cloud() {
  cat <<'GUIDE'
TizzyQ Dot · 个人 Codex 中转
  --setup     绑定一个已有的 Codex Cloud 环境，构建并启动只读服务
  --login     在本人手机浏览器完成官方设备码登录
  --check     核实账号及云任务列表读取权限
  --pair      在本机终端查看 iPhone 专用配对令牌
  --enable    验证通过后允许手表确认提交任务
  --readonly  关闭新任务提交，保留查询
  --rotate    立即撤销旧配对令牌
  --logout    注销此容器的 Codex 并撤销手机令牌
  --stop      停止服务，保留本地会话卷
  --start     启动先前配置的服务
无需自建中转也可以直接在 iPhone 上使用 ChatGPT 的 Codex。
GUIDE
}
mode="${1:---help}"
case "$mode" in
 --setup|--start|--stop|--login|--logout|--enable|--check|--readonly|--rotate|--pair) ;;
 --help|-h) help_cloud; exit 0 ;;
 *) help_cloud; exit 64 ;;
esac
command -v docker >/dev/null || die "请先安装并启动 Docker Desktop 或 Docker Engine 和 Compose v2。"
docker compose version >/dev/null || die "需要 Docker Compose v2。"
# Ignore inherited project settings. Never evaluate the settings file as a script.
unset DOT_SUBMIT DOT_CODEX_ENV DOT_PROJECT DOT_BRANCH
compose() { docker compose --env-file "$settings" -f compose.yaml -p tizzyq-dot "$@"; }
wait_service() { compose up -d --wait --wait-timeout 90 "$@" relay; }
check_access() { compose exec -T relay node container.mjs check; }
access_mode() {
  local file
  file="$(mktemp "$config/mode.XXXXXXXX")"
  sed '/^DOT_SUBMIT=/d' "$settings" >"$file"
  printf 'DOT_SUBMIT=%s\n' "$1" >>"$file"
  mv "$file" "$settings"
  wait_service --no-build
}
if [[ "$mode" == --setup ]]; then
  [[ -t 0 ]] || die "请在个人终端配置环境。"
  [[ ! -e "$settings" ]] || die "已有配置，已保留。启动请用 --start。换项目请阅读 Cloud/README.md。"
  printf '已有 Codex Cloud 环境 ID（非网址，非密钥） '
  IFS= read -r env_id
  [[ "$env_id" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$ && "$env_id" != sk-* ]] || die "请核对 Codex 环境 ID。"
  printf '确认任务时显示的项目名（例如 TizzyQ-Dot） '
  IFS= read -r alias_name
  [[ "$alias_name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,49}$ ]] || die "请使用 1 到 50 位英文、数字、点、横线或下划线。"
  printf '分支名（直接回车使用 main） '
  IFS= read -r branch
  branch="${branch:-main}"
  [[ "$branch" =~ ^[a-zA-Z0-9_][a-zA-Z0-9._/-]{0,99}$ && ! "$branch" =~ (\.\.|//|/\.|\.lock(/|$)|[./]$) ]] || die "请核对分支名。"
  mkdir -p "$config"
  (set -C; printf 'DOT_CODEX_ENV=%s\nDOT_PROJECT=%s\nDOT_BRANCH=%s\nDOT_SUBMIT=0\n' "$env_id" "$alias_name" "$branch" >"$settings")
  wait_service --build
  echo '服务已在本机启动。下一步请运行 bash Manage.command --login。'
  exit 0
fi
[[ -f "$settings" ]] || die "尚未配置。请在 Cloud 目录运行 bash Manage.command --setup。"
case "$mode" in
  --start) wait_service ;;
  --stop) compose stop relay ;;
  --login)
    [[ -t 0 && -t 1 ]] || die "请仅在自己的交互式终端登录。"
    access_mode 0
    echo "只在官方页面输入本次显示的设备码。不要转发或保存验证码。"
    compose exec relay codex login --device-auth
    check_access ;;
  --check) check_access ;;
  --pair) [[ -t 1 ]] || die "请在自己的交互式终端查看。"
    compose exec relay node container.mjs pair ;;
  --enable)
    check_access
    access_mode 1
    check_access ;;
  --readonly) access_mode 0 ;;
  --rotate) compose exec -T relay node container.mjs rotate ;;
  --logout)
    access_mode 0
    compose exec -T relay node container.mjs rotate
    compose exec -T relay codex logout ;;
esac
