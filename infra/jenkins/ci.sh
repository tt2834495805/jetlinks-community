#!/bin/bash
# JetLinks 本地 CI/CD 流水线（Jenkins Freestyle 任务的实际工作体，参考 AquariusPlus 的 infra/jenkins/ci.sh）
# 流程：Maven 打包 → 构建镜像 → 推送本地私库(127.0.0.1:5000) → kubectl apply 到 k3s(ds) → rollout → 访问验证
#
# 可用环境变量覆盖：REPO_URL / GIT_REF / TAG / SKIP_BUILD / SKIP_DEPLOY / VERIFY_HOST
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/tt2834495805/jetlinks-community.git}"
GIT_REF="${GIT_REF:-main}"
WORK=/home/zs/ds-ci/jetlinks-build
SRC="${CI_SRC:-$WORK/src}"
M2_REPO=/mnt/d/dev/envi/maven/.m2/repository
REGISTRY_PUSH=127.0.0.1:5000        # 宿主 daemon 侧
REGISTRY_PULL=172.17.1.1:5000       # k3s 节点拉取侧
VERIFY_HOST=${VERIFY_HOST:-172.17.0.1}   # Jenkins 容器到宿主 Docker 网关（host.docker.internal 在 Kiri 下不通）
NS=ds
APP=jetlinks
NODE_PORT=30084
TAG="${TAG:-build-${BUILD_NUMBER:-manual}}"
SKIP_BUILD="${SKIP_BUILD:-false}"
SKIP_DEPLOY="${SKIP_DEPLOY:-false}"
TIMESTAMP="$(date '+%Y-%m-%d %H:%M:%S')"

# Jenkins 容器里自带的 kubeconfig 指向 kiri:6443（容器网络不一定通），
# 直接在 kiri-k8s 容器里执行 kubectl 最稳（docker CLI 与宿主 docker.sock 已挂载）。
kc() { docker exec kiri-k8s kubectl "$@"; }

echo "===================== 0. 环境 ====================="
docker version --format 'docker server {{.Server.Version}}'
kc version --client=true | head -2
echo "TAG=$TAG  SRC=$SRC  commit=$(git -C "$SRC" log -1 --oneline 2>/dev/null || echo unknown)"
[ -d "$SRC" ] || { echo "错误：源码目录 $SRC 不存在"; exit 1; }

echo "===================== 1. Maven 打包 ====================="
if [ "$SKIP_BUILD" = "true" ]; then
  echo "SKIP_BUILD=true，跳过 Maven / 镜像构建 / 推送"
  [ -f "$SRC/jetlinks-standalone/target/application.jar" ] || { echo "错误：缺少已有产物 application.jar"; exit 1; }
else
  echo "开始 Maven 构建（使用宿主机本地 m2 缓存）..."
  docker run --rm \
    -v "$M2_REPO:/root/.m2/repository" \
    -v "$SRC:/src" \
    -w /src \
    maven:3.9-eclipse-temurin-17 \
    mvn -B -s infra/jenkins/maven-settings.xml \
      -Dmaven.repo.local=/root/.m2/repository \
      -Dmaven.test.skip=true \
      -Dmaven.build.timestamp="$TIMESTAMP" \
      package
  ls -lh "$SRC/jetlinks-standalone/target/application.jar"

  echo "===================== 2. 构建镜像 ====================="
  cd "$SRC"
  docker build -f deploy/Dockerfile \
    -t "${REGISTRY_PUSH}/ds/${APP}:${TAG}" \
    -t "${REGISTRY_PUSH}/ds/${APP}:latest" \
    jetlinks-standalone/target
  docker images | grep "${REGISTRY_PUSH}/ds/${APP}" || true

  echo "===================== 3. 推送到本地私库 ====================="
  docker push "${REGISTRY_PUSH}/ds/${APP}:${TAG}"
  docker push "${REGISTRY_PUSH}/ds/${APP}:latest"
  echo "pushed ${REGISTRY_PUSH}/ds/${APP}:${TAG}  (latest 同步)"
fi

echo "===================== 4. 发布到 k3s（命名空间 ${NS}） ====================="
if [ "$SKIP_DEPLOY" = "true" ]; then
  echo "SKIP_DEPLOY=true，跳过部署"
  exit 0
fi

# 本次要部署的镜像（SKIP_BUILD=true 时由调用方指定已存在的 TAG）
IMG="${REGISTRY_PULL}/ds/${APP}:${TAG}"
echo "部署镜像: $IMG"

sed -E "s|^([[:space:]]*)image:.*/ds/${APP}:.*|\1image: ${IMG}|" "$SRC/deploy/k8s/jetlinks.yaml" \
  | docker exec -i kiri-k8s kubectl apply -f -
kc -n "$NS" rollout status deploy/"$APP" --timeout=900s
kc -n "$NS" get pods -l app="$APP" -o wide

echo "===================== 5. 访问验证 ====================="
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${VERIFY_HOST}:${NODE_PORT}/" || true)
echo "JetLinks 首页 http://${VERIFY_HOST}:${NODE_PORT}/ -> HTTP ${code:-超时}（期望 200）"

echo "===================== 6. 清理旧镜像（只留本次 tag 与 latest） ====================="
set +e
if [ "$SKIP_BUILD" != "true" ]; then
  stale=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep "/ds/${APP}:build-" | grep -v ":${TAG}$" || true)
  if [ -n "$stale" ]; then
    echo "$stale" | xargs -r docker rmi >/dev/null 2>&1 || true
    echo "宿主已删旧镜像: $(echo "$stale" | tr '\n' ' ')"
  else
    echo "宿主没有更早的 build-* 镜像"
  fi
fi

echo "DONE tag=$TAG commit=$(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)"