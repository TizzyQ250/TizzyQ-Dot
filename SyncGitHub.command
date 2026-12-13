#!/bin/bash
# TizzyQ-Dot sync v3. A copy can be installed as this clone's post-commit hook.
set -euo pipefail
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin"
export GH_HOST=github.com GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0
umask 077
owner="TizzyQ250"
project="TizzyQ-Dot"
repository="$owner/$project"
endpoint="https://github.com/$repository.git"
base=455be019f518511cd00bf2d1a649b4ce7e617ad3
tags=(v3.3.0)
mode="${1:---push}"
source_file="$0"
fail() { printf 'TizzyQ Dot · %s\n' "$1" >&2; exit 1; }
help_sync() {
  cat <<'HELP'
bash SyncGitHub.command --setup    核验指定仓库，推送并启用本地同步（当前为公开发布）
bash SyncGitHub.command --check    只检查身份、可见性及远端状态
bash SyncGitHub.command --push     推送已提交的 main 和本地 v3.3.0 至 v3.6.0 发布标签
bash SyncGitHub.command --enable   为本地副本启用提交后同步
bash SyncGitHub.command --disable  关闭本地提交后同步，保留本地提交
HELP
}
if [[ "$(basename "$0")" == post-commit ]]; then
  [[ "$(git config --local --get tizzyq.syncEnabled || true)" == true ]] || exit 0
  [[ "$(git symbolic-ref -q --short HEAD || true)" == main ]] || exit 0
  mode=--push
  trap 'if [[ $? != 0 ]]; then echo "本次提交已保留在本地，未确认 GitHub 同步成功。请检查权限和分支，稍后运行 bash SyncGitHub.command --push。" >&2; fi' EXIT
else
  cd "$(dirname "$0")"
  source_file="$PWD/$(basename "$0")"
fi
case "$mode" in
  -h|--help) help_sync; exit 0 ;;
  --setup|--enable|--disable|--check|--push) ;;
  *) help_sync; exit 2 ;;
esac
[[ -d .git && -f 'TizzyQ Dot.xcodeproj/project.pbxproj' ]] || fail '请从本项目的完整 Git 副本运行。'
if [[ "$mode" == --disable ]]; then
  git config --local tizzyq.syncEnabled false
  echo '此副本的提交后同步已关闭。'
  exit 0
fi
[[ "$(git symbolic-ref -q --short HEAD || true)" == main ]] || fail '仅同步 main 分支。'
local_id="$(git rev-parse refs/heads/main)"
[[ "$(git rev-parse --verify 'refs/tags/v3.3.0^{commit}' 2>/dev/null || true)" == "$base" ]] || fail '缺少匹配的原始发布标签。'
git merge-base --is-ancestor "$base" "$local_id" || fail '本地 main 不包含原始发布版本。'
for version in v3.4.0 v3.5.0 v3.6.0; do
  if git show-ref --verify --quiet "refs/tags/$version"; then
    tags+=("$version")
  fi
done
refnames=(refs/heads/main)
objects=("$local_id")
pushspecs=("$local_id:refs/heads/main")
for tag in "${tags[@]}"; do
  ref="refs/tags/$tag"
  object="$(git rev-parse --verify "$ref")"
  commit="$(git rev-parse --verify "$object^{commit}" 2>/dev/null)" || fail "$tag 必须指向一个提交。"
  git merge-base --is-ancestor "$base" "$commit" && git merge-base --is-ancestor "$commit" "$local_id" ||
    fail "$tag 不在本地 main 的发布历史中。"
  refnames+=("$ref")
  objects+=("$object")
  pushspecs+=("$object:$ref")
done
if [[ "$mode" == --setup ]] && ! git remote | grep -qx origin; then
  git remote add origin "$endpoint"
fi
[[ "$(git remote get-url --push --all origin)" == "$endpoint" &&
   "$(git remote get-url --all origin)" == "$endpoint" ]] || fail '远端地址不匹配，请检查 origin。'
install_hook() {
  local hook=.git/hooks/post-commit
  if git config --get core.hooksPath >/dev/null; then
    fail '本机有自定义 hooksPath，已保留原设置。请使用 --push 手动同步。'
  fi
  mkdir -p .git/hooks
  if [[ -e "$hook" || -L "$hook" ]]; then
    [[ -f "$hook" && ! -L "$hook" ]] || fail '提交钩子路径异常，已保留。'
    if ! cmp -s "$source_file" "$hook"; then
      # Upgrade only our exact v2 hook. Never replace a custom hook.
      [[ "$(git hash-object --no-filters "$hook")" == c64882cf44249626bba6422786e482ca1aef7f11 ]] ||
        fail '已经存在其他提交钩子，未覆盖。可用 --push 手动同步。'
      local replacement
      replacement="$(mktemp .git/hooks/tizzyq.XXXXXX)"
      cat "$source_file" > "$replacement"
      chmod 700 "$replacement"
      mv "$replacement" "$hook"
    fi
  else
    (set -C; cat "$source_file" > "$hook")
  fi
  chmod 700 "$hook"
  git config --local tizzyq.syncEnabled true
  echo '已为这个副本开启 main 提交后同步。'
}
if [[ "$mode" == --enable ]]; then install_hook; exit 0; fi
command -v gh >/dev/null || fail '需要 GitHub CLI。可从 https://cli.github.com/ 安装，再用 gh auth login 登录。'
account="$(gh api --hostname github.com user --jq '.login' 2>/dev/null)" || fail '请在本机用 gh auth login --hostname github.com --web 登录。'
[[ "$account" == "$owner" ]] || fail '当前 GitHub 账号与项目所有者不一致，请切换到 TizzyQ250。'
repo_state() {
  gh api --hostname github.com "repos/$repository" --jq '[.full_name,.visibility,(.permissions.push|tostring),(.id|tostring)]|join(" ")'
}
info="$(repo_state)" || fail '无法访问仓库，请确认 GitHub 登录和仓库授权范围。'
# Check the immutable GitHub repository ID, including when a name is reused.
case "$info" in
  "$repository public true 1494915132") visibility=公开 ;;
  "$repository private true 1494915132") visibility=私有 ;;
  *) fail '仓库名称、编号、可见性或写入权限不符，已停止同步。' ;;
esac
echo "目标为${visibility}仓库 $repository"
github_git() {
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"
}
read_remote() {
  local refs i actual
  refs="$(github_git ls-remote --refs origin "${refnames[@]}")" || fail '无法读取远端引用。'
  in_sync=true
  for i in "${!refnames[@]}"; do
    actual="$(printf '%s\n' "$refs" | awk -v ref="${refnames[$i]}" '$2==ref {print $1}')"
    if [[ "$i" == 0 ]]; then
      remote_id="$actual"
    elif [[ -n "$actual" && "$actual" != "${objects[$i]}" ]]; then
      fail "远端 ${refnames[$i]} 标签不同，未覆盖。"
    fi
    [[ "$actual" == "${objects[$i]}" ]] || in_sync=false
  done
}
read_remote
if [[ "$mode" == --check ]]; then
  echo "本地 main  $local_id"
  echo "远端 main  ${remote_id:-尚未上传}"
  echo "核对标签  ${tags[*]}"
  echo "提交与标签均已同步  $in_sync"
  echo "提交后同步  $(git config --local --get tizzyq.syncEnabled || echo false)"
  exit 0
fi
if [[ -n "$remote_id" && "$remote_id" != "$local_id" ]]; then
  git merge-base --is-ancestor "$remote_id" "$local_id" 2>/dev/null ||
    fail '远端有本地尚未整合的更新。请先取回并核对，不会强行覆盖。'
fi
if [[ "$in_sync" != true ]]; then
  # Block accidental force-adds and private exports even when a later commit removed them.
  scan_range="$local_id"
  if [[ -n "$remote_id" ]]; then scan_range="$remote_id..$local_id"; fi
  paths="$(git -c core.quotePath=false log --format= --name-only --no-renames --full-history "$scan_range")" ||
    fail '无法检查更新中的文件路径。'
  if printf '%s\n' "$paths" | grep -Ei '(^|/)(Personal[^/]*\.xcconfig|Secrets[^/]*\.(plist|xcconfig)|\.env(\..*)?|conversations[^/]*\.json|chat\.html|export\.xml|TizzyQ-Dot-Health[^/]*\.json|node_modules|\.codex|cloud\.env|auth\.json|pairing|relay-data|xcuserdata|\.local-build|apple_health_export|DerivedData|\.secrets)(/|$)|\.(p12|p8|cer|pem|key|mobileprovision|provisionprofile|keychain|gpx|ipa|zip|bundle|log|sqlite|tizzyqhealth|health\.json)$' >/dev/null; then
    fail '更新历史包含个人配置、导出或构建文件，请先在本地检查。'
  fi
  # Only allowlisted release tags and the inspected main commit, even if followTags is configured.
  github_git -c push.followTags=false push --atomic origin "${pushspecs[@]}" ||
    fail '推送未成功。请检查 GitHub 对此仓库的写权限及远端更新。'
  read_remote
fi
[[ "$in_sync" == true ]] || fail '远端提交或标签未通过校验，请稍后重试。'
echo "已核对 https://github.com/$repository/commit/$local_id 及 ${tags[*]}"
if [[ "$mode" == --setup ]]; then
  git config --local branch.main.remote origin
  git config --local branch.main.merge refs/heads/main
  install_hook
fi
