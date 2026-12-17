# JetLinks 本地 Jenkins 流水线

参考 `AquariusPlus/infra/jenkins` 那套（Jenkins Freestyle + Execute shell + 本地 `registry:2` + k3s），
把 JetLinks 改造成"从 GitHub 拉代码 → Maven 构建 → 打镜像 → 推私库 → 部署到 k3s ds 命名空间 → 访问验证"的流水线。

## 文件

| 文件 | 作用 |
|---|---|
| `deploy/Dockerfile` | JetLinks 运行时镜像（基础镜像 `eclipse-temurin:17-jre`，构建上下文 `jetlinks-standalone/target`） |
| `deploy/k8s/jetlinks.yaml` | Deployment + Service（NodePort 30084），连集群内 `postgres.ds.svc` / `redis.ds.svc` 的 `jetlinks` 库 |
| `infra/jenkins/maven-settings.xml` | CI 用 Maven settings（华为云镜像 + 放行 `hsweb-nexus`） |
| `infra/jenkins/bootstrap.sh` | 任务入口：确认源码目录并执行 `ci.sh` |
| `infra/jenkins/ci.sh` | 实际流水线：Maven → docker build/push → kubectl apply → rollout → HTTP 验证 → 清理旧镜像 |
| `infra/jenkins/jetlinks-cicd-config.xml` | Jenkins 任务 `jetlinks-cicd` 的配置（3 个参数：TAG / SKIP_BUILD / SKIP_DEPLOY） |

## 前置条件（已在当前环境具备）

- Jenkins 容器 `ds-jenkins` 运行中（宿主机 8090），挂了宿主 `docker.sock`、`/home/zs/ds-ci`、Maven 本地仓库
- 本地私有镜像仓库 `ds-registry`（宿主机 5000，k3s 侧 `172.17.1.1:5000`）
- k3s 里命名空间 `ds` 下的 postgres / redis，以及 JetLinks 库 `jetlinks`（含 TimescaleDB 兼容函数）

## 创建/刷新 Jenkins 任务

```powershell
curl.exe -u admin:admin123 -X POST -H "Content-Type: application/xml" `
  --data-binary "@infra/jenkins/jetlinks-cicd-config.xml" `
  "http://172.26.112.1:8090/createItem?name=jetlinks-cicd"
# 已存在时改用 config.xml：
# curl.exe -u admin:admin123 -X POST -H "Content-Type: application/xml" `
#   --data-binary "@infra/jenkins/jetlinks-cicd-config.xml" `
#   "http://172.26.112.1:8090/job/jetlinks-cicd/config.xml"
```

## 触发构建

```powershell
curl.exe -u admin:admin123 -X POST "http://172.26.112.1:8090/job/jetlinks-cicd/build"
# 带参数：
curl.exe -u admin:admin123 -X POST "http://172.26.112.1:8090/job/jetlinks-cicd/buildWithParameters?TAG=build-1&SKIP_BUILD=false&SKIP_DEPLOY=false"
```

访问地址：`http://<宿主IP>:30084/`（NodePort），默认账号 `admin / JetLinks.C0mmVn1ty`。