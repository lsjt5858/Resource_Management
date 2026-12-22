# Resource Management · 资源管理

<img src="desktop/Sources/ResourceManagement/Resources/ProjectLogo.png" alt="Resource Management（资源管理）毛绒玩偶标志" width="120">

面向自用的 macOS 资源管理工具。SwiftUI 桌面端采用独立名称和界面，底层复用 Mole 开源命令行工具的部分功能。与已安装的官方桌面应用相互独立。

## 当前可用

- **系统状态**：按需查看健康分、CPU、内存和磁盘卷。缺失的数据不会显示为零。
- **磁盘分析**：按占用浏览目录，切换到「最大文件」，可将扫描范围内仍存在的项目在访达中显示。区分完整、部分与无法测量。
- **已装软件**：查看 CLI 能识别的应用，按名称或 Bundle ID 搜索，筛选来源，按名称或估算大小升降序排列。大小未知始终排在末尾；清单不含所有命令行工具。
- **清理与回收（只读审查）**：手动选一个本地项目目录，查看候选的识别依据、估算占用、进程占用和 Git 跟踪状态。发现占用、Git 跟踪，或证据无法核实时，候选仍可查看，但不加入审查清单。其他候选可按推荐、类别或逐项勾选。重新扫描会重查并清空选择；估算占用不代表可释放空间。
- **启动项（只读）**：手动盘点当前用户和本机三个 LaunchAgents / LaunchDaemons 目录中的配置；发现配置不代表服务正在运行。不会启停或写入服务。
- **软件更新（单渠道）**：先选本地 App，再显式查询中国区 Mac App Store 的公开版本。打开页面、选 App 时不联网；只比较版本，不下载或升级。

AI 数据、系统维护与工具仍有待开发入口。桌面端没有删除、卸载或提权操作；不要把上游 CLI 已有功能理解为桌面已完成。

## 本地运行

### 环境要求

- macOS 14 或更新版本
- Swift 6 工具链（Xcode 或 Command Line Tools）
- Go 工具链：`go.mod` 指定的 Go 1.26.10
- 完整 CLI 测试需要 `bats-core`、`shellcheck`、`shfmt` 等工具，见[贡献指南](docs/CONTRIBUTING.md)

以下命令均在项目根目录执行。

### 1. 构建 CLI

桌面端会从项目根目录调用 `mole`、`bin/analyze-go` 和 `bin/status-go`，首次运行前先构建：

```bash
make build
```

若本机 Go 构建遇到信号崩溃，使用[基线与复验](docs/基线与复验.md)记录的兼容参数：

```bash
GOTOOLCHAIN=go1.26.10 CGO_ENABLED=0 GOMAXPROCS=2 GODEBUG=asyncpreemptoff=1 make build
```

### 2. 启动桌面开发版

```bash
swift run --package-path desktop ResourceManagement
```

- 这会启动本地开发版，不会安装到系统应用目录。
- 桌面端会从当前目录向上查找同时包含 `mole` 与 `desktop/Package.swift` 的仓库根目录；如果从其他目录启动，可设置 `RESOURCE_MANAGEMENT_ROOT="/path/to/Resource_Management"`。
- 仅编译不运行：`swift build --package-path desktop`

### 3. 本地使用 CLI

```bash
./mole                    # 主菜单
./mole --help             # 查看全部命令
./mole status --json      # 系统状态（JSON）
./mole analyze --json     # 磁盘分析（JSON）
./mole uninstall --list   # 已装软件清单
```

`./mo` 是 `./mole` 的别名。预览清理、优化、卸载等操作（不修改系统）：

```bash
MOLE_TEST_NO_AUTH=1 ./mole clean --dry-run
MOLE_TEST_NO_AUTH=1 ./mole optimize --dry-run
MOLE_TEST_NO_AUTH=1 ./mole uninstall --dry-run
```

单独运行 Mole CLI (macOS) 需要 macOS 12 或更新版本，相关构建要求见[贡献指南](docs/CONTRIBUTING.md)。

## 测试与验证

桌面端：

```bash
swift test --package-path desktop
```

附加真实只读检查（后台读取真实状态、测试目录和应用清单，不执行修改）：

```bash
RESOURCE_LIVE_CHECKOUT="$PWD" swift test --package-path desktop
```

按受影响的一级模块验证（不会回落全量）：

```bash
python3 scripts/verify-module.py --list
python3 scripts/verify-module.py clean-orbit
```

CLI 与工程检查：

```bash
make format     # 等价于 ./scripts/check.sh --format（格式化）
make check      # 等价于 ./scripts/check.sh --no-format（lint 与审计）
make test-go    # go test ./...
make verify     # check + test-go
make test       # 完整 Bats 测试：MOLE_TEST_NO_AUTH=1 ./scripts/test.sh
```

## 功能进度

- [Mole 功能全览](docs/Mole%20功能全览.html)：可离线打开，按「已开发」筛选；每项有现状和下一步。
- [功能对齐矩阵](docs/功能对齐矩阵.md)：按稳定编号记录实现路线与验收范围。
- [开发计划](docs/项目开发计划.md)：阶段目标和危险操作的验收边界。

## 工程目录

`desktop/` 是 SwiftUI 桌面端（含测试），`cmd/` 和 `internal/` 是 Go 源码，`bin/` 和 `lib/` 是命令行入口脚本及共享模块，`scripts/` 和 `tests/` 存放工程脚本与测试。根目录的 `mo`、`mole`、`install.sh` 是命令行与安装入口；本地 Go 构建产物写入 `bin/`。

开发与发布相关文档统一放在 `docs/`：参见[贡献指南](docs/CONTRIBUTING.md)、[安全政策](docs/SECURITY.md)、[安全审计](docs/SECURITY_AUDIT.md)和[商标说明](docs/TRADEMARK.md)。

## 来源与许可

本项目基于 [Mole 开源 CLI](https://github.com/tw93/Mole)，保留其版权、许可声明及对应源码，遵循 [GPL-3.0](LICENSE)。上游名称用于说明来源，不表示官方出品或背书。本项目不包含官方专有桌面 App 的代码、Logo 或素材。上游 CLI 的自更新、安装和维护命令不由桌面端触发。
