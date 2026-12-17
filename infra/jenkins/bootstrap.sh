#!/bin/bash
# JetLinks Jenkins 任务入口：同步 GitHub 源码到 WSL 原生盘，然后执行 ci.sh
# 与 AquariusPlus 的 infra/jenkins/bootstrap.sh 同款思路。
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/tt2834495805/jetlinks-community.git}"
GIT_REF="${GIT_REF:-main}"
WORK=/home/zs/ds-ci/jetlinks-build
SRC="${CI_SRC:-$WORK/src}"
TOKEN_FILE=/home/zs/ds-ci/.git-token

GIT_ENV=()
if [ -s "$TOKEN_FILE" ]; then
  GIT_TOKEN=$(tr -d '\r\n' < "$TOKEN_FILE")
  cat > /tmp/gh-askpass.sh <<'EOS'
#!/bin/sh
case "$1" in
  *Username*) echo "x-access-token" ;;
  *Password*) echo "$GIT_TOKEN" ;;
esac
EOS
  chmod 700 /tmp/gh-askpass.sh
  export GIT_TOKEN
  GIT_ENV=(-c "credential.helper=!" -c "core.askPass=/tmp/gh-askpass.sh")
fi

git_run() { git "${GIT_ENV[@]}" "$@"; }

retry() {
  local n=$1 i=1
  shift
  while [ "$i" -le "$n" ]; do
    if "$@"; then return 0; fi
    echo "  git 网络操作第 ${i}/${n} 次失败，5 秒后重试…"
    i=$((i + 1))
    sleep 5
  done
  return 1
}

if [ -z "${CI_SRC:-}" ]; then
  mkdir -p "$WORK"
  if [ -d "$SRC/.git" ]; then
    git_run -C "$SRC" remote set-url origin "$REPO_URL"
    retry 4 git_run -C "$SRC" fetch --depth 1 origin "$GIT_REF"
    git_run -C "$SRC" reset --hard FETCH_HEAD >/dev/null
    git_run -C "$SRC" clean -fdx >/dev/null
  else
    rm -rf "$SRC"
    retry 4 git_run clone --depth 1 --branch "$GIT_REF" "$REPO_URL" "$SRC"
  fi
else
  echo "复用任务入口已克隆的源码目录: $SRC"
fi
echo "commit: $(git -C "$SRC" log -1 --oneline)"
[ -f "$SRC/pom.xml" ] || { echo "错误：源码结构不对，缺 pom.xml"; exit 1; }

export CI_SRC="$SRC"
exec bash "$SRC/infra/jenkins/ci.sh"