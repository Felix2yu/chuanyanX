# AGENTS.md（传言 / chuanyanX）

跨仓库契约以 `Felix2yu/.github` 为准，尤其是 `docs/code-style.md`、`docs/makefile.md`、
`docs/repo-baseline.md`、`docs/dependabot.md`。本仓是自研 Swift 客户端，登记名 `chuanyanX`，
`lang=swift`；2026-12-13 从 `ntfyx` 分支出，是 `ntfyx` 的继任者，后续只维护本仓。

## 项目概览

传言是 macOS 27+ 的原生推送通知客户端（Swift 6.4，SwiftPM）：按**传言协议**订阅主题，
接收来自自建服务器或公共 `ntfy.sh` 的推送并展示为富通知（SF Symbols 图标、图片、交互按钮、自动脚本）。
应用 `chuanyanX` 与后台 `serve` 共用一份核心库 `ChuanyanXCore`，并带 CLI `chuanyanxctl`。
依赖 `Yams`（YAML 配置）与 `GRDB.swift`（SQLite 消息库）。无 Docker 镜像：`docker` 目标按
`NO_DOCKER` 豁免；CI 走 `xcode-27` runner（自建 `.github/workflows/build.yml`），`ci_exempt` 已登记。

## 目录

- `Package.swift` / `Package.resolved`：target 与依赖（`ChuanyanXCore`、`chuanyanX`、`chuanyanxctl`、测试）
- `Sources/ChuanyanXCore/`：协议模型、连接/同步、历史库（GRDB）、配置（Yams）、通知与脚本执行、iCloud 合并
- `Sources/chuanyanX/`：菜单栏应用、设置与历史窗口、通知代理；`Sources/chuanyanxctl/`：CLI
- `Tests/ChuanyanXCoreTests/`：单元测试
- `Resources/`、`tools/`：资源与图标渲染脚本；`examples/`、`docs/`：示例与协议文档
- `install.sh`、`build-app.sh`、`setup-permissions.sh`：本机安装与打包脚本
- `.swift-format` / `.editorconfig` / `.gitattributes`：格式基线，由 `Felix2yu/.github` 分发，**禁止手改**
- `Makefile`：统一命令入口

## 命令

```bash
make build        # swift build
make dev          # swift run chuanyanX
make test         # swift test（ChuanyanXCoreTests）
make lint         # 编译期类型检查（swift build）
make lint-strict  # 追加 xcrun swift-format lint -r --strict Sources Tests
make fmt          # xcrun swift-format format -i -r Sources Tests
make clean        # swift package clean
make open-xcode   # 用 Xcode 打开包
```

- 统一用 `xcrun swift-format`，不要用 `command -v swift-format` 判空；`lint` 只管编译期检查，
  格式与严格规则在 `lint-strict`（存量告警尚未清零）。
- CI 还检查本地化目录（中英文键与格式符一致）：新增/修改界面文案后跑 `make test`。

## Swift 代码约定

- 缩进 4 空格、行宽 120；`NeverForceUnwrap` / `NeverUseForceTry` / `NeverUseImplicitlyUnwrappedOptionals` 已启用。
- 并发：app 入口与菜单栏 UI 使用 `defaultIsolation(MainActor.self)`；跨线程数据保持 `Sendable` 或值类型，
  不要用 `@unchecked Sendable` 绕过。
- **协议契约**：v1 线格式兼容 ntfy，但语义以传言协议为准（动作集超集、优先级映射、主题退役、跨设备已读/删除回写）。
  改线格式或语义前先读 `README.md` 的「传言协议」与 `docs/`，不要把它当作纯 ntfy 客户端改。
- 令牌只进 Keychain；配置里的密码/令牌不写进日志、测试与仓库。服务器地址只示例，不在代码里写死个人实例。
- 界面文案默认中英双语（`defaultLocalization: zh-Hans` + 本地化资源）；不要只加中文键而漏英文值或格式符。
- 服务端缓存/消息库路径与迁移用 GRDB migration 管理，不要手改表结构而不加迁移。

## 改动后自查

1. `make build`
2. `make test`（改到本地化时确认翻译目录测试通过）
3. 新增/修改的 Swift 文件：`xcrun swift-format lint -r --strict Sources Tests` 不应新增告警
4. 改到打包/安装脚本时 `make build` 后检查 `build-app.sh` 产物结构
5. 在 `~/Git/.github` 下跑 `python3 scripts/check-repo-hygiene.py chuanyanX` 与
   `python3 scripts/check-repo-baseline.py chuanyanX` 保持全绿

## 不要做

- 不要手改 `.swift-format` / `.editorconfig` / `.gitattributes`。
- 不要提交 `.build/`、`*.app`、`DerivedData/`、本机配置或真实消息数据库。
- 不要把令牌、密码、个人服务器地址、APNs/签名材料写进仓库与测试。
- 不要把 `ntfyx` 的旧行为当成事实继续沿用；本仓以传言协议与自身测试为准。
