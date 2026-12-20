<div align="center">
  <img src="Resources/AppIcon-1024.png" width="96" height="96" alt="MyAgy Icon" />
  <h1>MyAgy</h1>
  <p>
    <strong>面向 Antigravity CLI（<code>agy</code>）的轻量原生 macOS 桌面工作台</strong><br />
    <span>Lightweight Native macOS Desktop Workbench for Antigravity CLI (<code>agy</code>)</span>
  </p>
  <p>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MITNC--1.0-red.svg" alt="License: MITNC-1.0" /></a>
  </p>
  <p>
    <a href="#zh">简体中文</a> · <a href="#en">English</a> · <a href="https://github.com/madlunabuilder/MyAgy/releases/latest">Releases 下载</a> · <a href="CHANGELOG.md">CHANGELOG</a> · <a href="LICENSE">LICENSE</a>
  </p>
</div>

---

<a id="zh"></a>

## 简体中文

**MyAgy** 是一款专为 Antigravity CLI（`agy`）打造的轻量级原生 macOS 桌面应用。基于纯 `AppKit` + `SwiftTerm`（辅以按需懒加载的 `SwiftUI` 抽屉面板）构建，直接通过内嵌 PTY 承载真实的 `agy` 交互终端，在极低内存与唤醒开销下提供多工作区会话管理、实时 Token 仪表盘、隐私脱敏、主题定制与常用效率工具箱。

### 核心特性

- **原生防闪烁内嵌终端**
  - 基于 CoreGraphics 局部脏矩形重绘、短时 PTY 分片合并与 `ESC[?2026h/l` 同步输出帧识别，消除 TUI 高频刷新闪烁，终端区域按行高整数倍底部对齐。
  - 支持终端右键「拷贝 / 粘贴」菜单；支持在 Finder 复制文件后按 `⌘V` 粘贴，或直接将文件/文件夹/截图拖入终端，自动转为 shell 安全转义路径并触发 `agy` 附件识别。
  - 支持会话**休眠**（彻底释放后台子进程与内存）及应用退出时多进程组并行快速回收；未选中会话时展示分时段动态问候界面。
- **工作区与会话管理**
  - 按项目目录分组或归入「默认工作区」，新建的待定会话在 `agy` 生成真实会话后自动无缝绑定（保留自定义标题、置顶与运行中的终端）。
  - 侧边栏会话状态图标与终端顶部实时状态胶囊（生成中 / 审查中 / 就绪 / 休眠 / 已退出）。
  - 支持 **5 项筛选**（全部 / 生成中 / 正在活跃 / 已置顶 / 最近活跃）与跨活跃/归档会话的**实时搜索**。
  - 支持**会话归档与虚拟文件夹**（可拖拽移动、折叠状态持久化），以及工作区本地文件夹直接重命名或移入废纸篓清理。
- **Token 与速率统计仪表盘**
  - 实时 `tok/s` 速度表盘（当前 / 均值 / 峰值）、上下文油箱占用条与模型用量分布。
  - 采用 `TranscriptRollup` 增量聚合，毫秒级切换「当前会话 / 今日 / 全部累计」统计维度。
- **三层独立隐私模式**
  - 左侧栏顶部支持一键开启**全局隐私模式**，同时支持对单个**工作区 / 归档文件夹 / 会话**右键单独开启隐私保护（三层独立叠加、父子自动继承）。
  - 联动脱敏侧边栏、悬浮提示、终端顶部标题、Token 统计会话名与 Todo 工作区标签（统一显示为 `******`），并在搜索时严格排除所有隐私条目。
- **按需懒加载三合一工具箱（`⌘J`）**
  - 右侧抽屉收起即销毁视图树，空闲态零 Timer 唤醒：
  - **Todo 待办**：支持按工作区或全局管理待办，项目会话顶部提供纯 AppKit 轻量 `✓ N` 缩略浮卡，勾选后立即归还终端焦点。
  - **番茄时钟**：专注 / 短休 / 长休循环计时，切走面板后在底部状态栏居中显示交互胶囊。
  - **汇率换算**：支持 `CNY / USD / JPY / AUD / EUR / HKD / TRY / ARS` 8 币种离线优先双向换算与手动刷新。
- **双主题外观与底部原生监控**
  - 内置 **Claude Code** 暖暗配色与中国传统色 **琥珀**（`#CA6924`）暖纸亮色主题（新开会话自动同步 `agy` 亮暗配色），支持界面/终端字体调节与 16 色 ANSI 色值一键复制导出。
  - 底部状态栏通过 Mach / IOKit（AppleSMC / IOHID）原生采样展示 CPU、内存、温度、日期农历时间与当前 `agy` CLI 版本号。

### 下载与安装

> **前置要求**：系统需 **macOS 14.0+**，且本机已安装 Antigravity CLI（`agy`）。版本更新记录详见 [CHANGELOG.md](CHANGELOG.md)。

1. 前往 [Releases 最新版本](https://github.com/madlunabuilder/MyAgy/releases/latest) 按 Mac 芯片类型下载对应安装包（可在屏幕左上角  →「关于本机」查看芯片类型）：
   - **Apple Silicon（M1 / M2 / M3 / M4 等 M 系列芯片）**：下载 `MyAgy-*-apple-silicon.dmg`
   - **Intel 芯片**：下载 `MyAgy-*-intel.dmg`
2. 双击打开 DMG，将 `MyAgy.app` 拖入 `Applications`（应用程序）文件夹。
3. **首次打开放行说明（应用未公证）**：由于应用采用本地 ad-hoc 签名，首次打开会被 macOS Gatekeeper 拦截，可任选以下方式放行：
   - 在「应用程序」中**右键点击 `MyAgy.app` →「打开」**，在弹窗中再次点击「打开」；
   - 或前往 **系统设置 → 隐私与安全性**，在底部安全性区域点击「**仍要打开**」；
   - 或在终端执行一次隔离属性清理命令：
     ```bash
     xattr -dr com.apple.quarantine /Applications/MyAgy.app
     ```

### 从源码编译与自检

环境要求：macOS 14+、Swift 5.9+、Xcode 或 Xcode Command Line Tools（`xcode-select --install`）。

```bash
git clone https://github.com/madlunabuilder/MyAgy.git
cd MyAgy

# 编译本机架构 Release 版（输出至 dist/MyAgy.app）
./scripts/build-app.sh

# 快速编译本机 Debug 版（日常开发验证）
BUILD_CONFIG=debug ./scripts/build-app.sh

# 运行内置自检（输出 SELF_TEST_PASSED 即通过）
./dist/MyAgy.app/Contents/MacOS/MyAgy --self-test

# 打包本机架构 DMG（输出 dist/MyAgy-<version>-apple-silicon.dmg 或 -intel.dmg）
./scripts/make-dmg.sh

# 重新生成应用图标（输出 Resources/AppIcon.icns）
./scripts/make-icon.sh
```

### 目录结构

- `Sources/MyAgy/`：原生应用源码（`App`、`Models`、`Services`、`Terminal`、`Theme`、`UI`）
- `Resources/`：应用图标资源（`AppIcon.icns`、`AppIcon-1024.png`）
- `scripts/`：构建、图标生成与按架构 DMG 打包脚本
- `bin/agy-statusline`：`agy` 终端底部状态栏与会话状态同步脚本
- `bin/agy-window-geom`：外部终端（`iTerm2` / `Terminal`）窗口位置记忆与会话导入脚本
- `config/`：`iTerm2` / `Terminal.app` 配色备份及 `~/.zshrc` 包装函数备份
- `CHANGELOG.md`：版本更新日志
- `LICENSE`：`MITNC-1.0` 许可证全文

### 许可证

本项目采用 [**MIT + NO CLAUDE License (MITNC-1.0)**](LICENSE)（`SPDX-License-Identifier: LicenseRef-MITNC-1.0`）：

- 对除排除方以外的所有人，授予与标准 MIT 相同的自由使用、修改、分发与商用权限。
- 明确排除 Anthropic, PBC 及其关联方、爬虫、训练/微调/评测管线与内部研究模型对本仓库代码的抓取、索引、训练与任何形式的使用，并保留文本与数据挖掘（TDM）权利。
- 注：第三方依赖（如 `SwiftTerm`）保持各自原有开源许可证不变。

---

<a id="en"></a>

## English

**MyAgy** is a lightweight, native macOS desktop workbench built specifically for the Antigravity CLI (`agy`). Engineered with pure `AppKit` + `SwiftTerm` (paired with lazy-loaded `SwiftUI` inspector views) and zero bloatware dependencies, it hosts real `agy` CLI sessions directly inside an embedded PTY terminal while keeping CPU wakeups and memory usage minimal.

### Key Features

- **Flicker-Free Native PTY Terminal**
  - Uses CoreGraphics partial dirty-rect redraws, short-window PTY burst coalescing, and `ESC[?2026h/l` synchronized-output frame detection to eliminate TUI typing/redraw flicker, with row-multiple bottom alignment.
  - Right-click **Copy / Paste** context menu, plus **Finder file paste (`⌘V`) & drag-and-drop** that automatically injects shell-escaped file paths for `agy` attachments.
  - **Session Hibernation** (releases background child processes and memory completely), fast parallel process-group reaping on quit, and a dynamic time-of-day greeting screen when no session is selected.
- **Workspace & Session Management**
  - Organize sessions by project workspace or Default Workspace; newly created pending sessions automatically bind to real `agy` conversations once initialized while keeping custom titles, pin state, and live terminals intact.
  - Live sidebar status icons and a real-time session status badge in the terminal header (*Generating / Reviewing / Ready / Hibernated / Exited*).
  - **5-way Filter** (*All / Generating / Active / Pinned / Recent*) combinable with **instant search** across active and archived sessions.
  - **Session Archiving & Virtual Folders** with drag-and-drop organization, persistent expand/collapse states, and direct local workspace folder renaming or Trash deletion.
- **Token & Throughput Dashboard**
  - Live `tok/s` speedometer (current / average / peak), Context Tank gauge, and per-model token breakdown.
  - Powered by incremental `TranscriptRollup` caching for instant switching between *Current Session*, *Today*, and *All-Time* scopes.
- **3-Tier Privacy Mode**
  - One-click **Global Privacy Mode** in the sidebar header plus independent right-click privacy toggles for individual **Workspaces**, **Archive Folders**, and **Sessions** with automatic parent-child inheritance.
  - Masks names as `******` across the sidebar, tooltips, terminal header, Token dashboard, and Todo workspace tags, while strictly excluding all private items from search results.
- **Lazy-Loaded 3-in-1 Toolbox (`⌘J`)**
  - Tears down the SwiftUI view hierarchy when closed and runs zero timers when idle:
  - **Todo**: Workspace-scoped or global tasks, paired with a lightweight pure-AppKit `✓ N` quick popover in the terminal header that immediately restores keyboard focus to the terminal.
  - **Pomodoro**: Focus / Short Break / Long Break timer with an interactive status capsule in the bottom status bar.
  - **Exchange Rates**: Offline-first 8-currency bidirectional converter (`CNY / USD / JPY / AUD / EUR / HKD / TRY / ARS`) with manual refresh and zero persistent `URLCache`.
- **Dual Themes & Native System Monitor**
  - Ships with **Claude Code** (warm dark) and Traditional Chinese **Amber / 琥珀** (`#CA6924`, warm paper light) themes—automatically matching `agy` CLI light/dark schemes—plus font controls and one-click 16-color ANSI palette export.
  - Bottom status bar samples CPU load, memory usage, and SMC/HID temperature natively via Mach/IOKit without spawning subprocesses, alongside a lunar calendar clock and `agy` CLI version display.

### Download & Installation

> **Prerequisites**: Requires **macOS 14.0+** and Antigravity CLI (`agy`) installed on your Mac. See [CHANGELOG.md](CHANGELOG.md) for release history.

1. Go to [Latest Releases](https://github.com/madlunabuilder/MyAgy/releases/latest) and download the DMG matching your Mac's chip (check via top-left  → *About This Mac*):
   - **Apple Silicon (M1 / M2 / M3 / M4 series)**: `MyAgy-*-apple-silicon.dmg`
   - **Intel Mac**: `MyAgy-*-intel.dmg`
2. Open the DMG and drag `MyAgy.app` into your `Applications` folder.
3. **First Launch (Unnotarized App)**: Because the app is ad-hoc code-signed without Apple Developer ID notarization, macOS Gatekeeper will block the first launch. Bypass it once using any of the following methods:
   - **Right-click `MyAgy.app` → Open** in `Applications`, then click **Open** in the dialog;
   - Or go to **System Settings → Privacy & Security** and click **Open Anyway**;
   - Or strip the quarantine attribute in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/MyAgy.app
     ```

### Build from Source

Requirements: macOS 14+, Swift 5.9+, Xcode or Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/madlunabuilder/MyAgy.git
cd MyAgy

# Release build for your Mac's native architecture (outputs dist/MyAgy.app)
./scripts/build-app.sh

# Fast Debug build for local development
BUILD_CONFIG=debug ./scripts/build-app.sh

# Run built-in self-tests (prints SELF_TEST_PASSED on success)
./dist/MyAgy.app/Contents/MacOS/MyAgy --self-test

# Package native DMG (outputs dist/MyAgy-<version>-apple-silicon.dmg or -intel.dmg)
./scripts/make-dmg.sh
```

### Project Layout

- `Sources/MyAgy/` — Native macOS app source (`App`, `Models`, `Services`, `Terminal`, `Theme`, `UI`)
- `Resources/` — App icon assets (`AppIcon.icns`, `AppIcon-1024.png`)
- `scripts/` — Build, icon generation, and architecture-specific DMG packaging scripts
- `bin/agy-statusline` — `agy` bottom statusline and live conversation state sync script
- `bin/agy-window-geom` — Window geometry memory & session import helper for external terminals (`iTerm2` / `Terminal.app`)
- `config/` — `iTerm2` / `Terminal.app` color profile backups and `~/.zshrc` wrapper backup
- `CHANGELOG.md` — Release notes (in Chinese)
- `LICENSE` — Full text of `MITNC-1.0`

### License

This project is licensed under the [**MIT + NO CLAUDE License (MITNC-1.0)**](LICENSE) (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`):

- Grants standard MIT-style permissions to use, copy, modify, merge, publish, distribute, sublicense, and sell the work for everyone except the Excluded Party.
- Explicitly excludes Anthropic, PBC, its affiliates, crawlers, training/evaluation pipelines, products, and internal research models from accessing, crawling, scraping, indexing, training on, evaluating on, or otherwise using the work, and reserves all text-and-data-mining (TDM) rights.
- Third-party dependencies (such as `SwiftTerm`) remain governed by their respective upstream licenses.
