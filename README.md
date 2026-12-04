# MyAgy

面向 Antigravity CLI（`agy`）的轻量原生 macOS 桌面工作台，基于纯 AppKit + SwiftTerm 构建，内置会话管理、Token 统计仪表盘与主题外观切换，直接承载真实的 `agy` 终端。

## 下载安装

> **前置条件**：MyAgy 直接承载 `agy` 终端，请先在 Mac 上安装 Antigravity CLI（`agy`）。系统要求 macOS 14+。安装包分为 **Apple Silicon 版**和 **Intel 版**，请按芯片选择。

版本更新内容请查看 [CHANGELOG.md](CHANGELOG.md)。

1. 前往 [Releases 最新版本](https://github.com/madlunabuilder/MyAgy/releases/latest)，按芯片下载：M 系列芯片选 `MyAgy-*-apple-silicon.dmg`，Intel 芯片选 `MyAgy-*-intel.dmg`（左上角  →「关于本机」可查看芯片类型）。
2. 双击打开 DMG，将 `MyAgy.app` 拖入 `Applications`（应用程序）文件夹。
3. **首次打开提示处理**：由于应用未使用 Apple Developer ID 公证（ad-hoc 签名），macOS Gatekeeper 会在首次启动时拦截，可任选以下方式放行：
   - 在「应用程序」中**右键点击 `MyAgy.app` → 打开**，在弹窗中点击「打开」；
   - 或打开 **系统设置 → 隐私与安全性**，在安全性区域点击「**仍要打开**」；
   - 或在终端中执行一次移除隔离属性命令：
     ```bash
     xattr -dr com.apple.quarantine /Applications/MyAgy.app
     ```

### 从源码编译

环境要求：macOS 14+、Swift 5.9+、Xcode Command Line Tools（如未安装可运行 `xcode-select --install`）。

```bash
git clone https://github.com/madlunabuilder/MyAgy.git
cd MyAgy
./scripts/build-app.sh
```

如需构建 Intel + Apple Silicon 通用版，可加上环境变量：

```bash
UNIVERSAL=1 ./scripts/build-app.sh
```

## 构建与自检

```bash
# 生成应用图标（输出 Resources/AppIcon.icns）
./scripts/make-icon.sh

# Release 构建，产物输出到 dist/MyAgy.app
./scripts/build-app.sh

# 打包为可拖拽安装的 DMG（输出 dist/MyAgy-<version>.dmg）
./scripts/make-dmg.sh

# Debug 构建（用于快速验证）
BUILD_CONFIG=debug ./scripts/build-app.sh

# 运行内置自检
./dist/MyAgy.app/Contents/MacOS/MyAgy --self-test
```

## 目录说明

- `Sources/MyAgy/`：MyAgy 原生应用源码（AppKit + SwiftTerm + 右侧 SwiftUI 面板）
- `scripts/build-app.sh`：编译并打包签名 `dist/MyAgy.app`
- `bin/agy-statusline`：`agy` 终端底部状态栏脚本（在 MyAgy 内嵌终端中自动精简为单行状态与余量，在外部终端保持双行日期农历与账户标识）
- `bin/agy-window-geom`：外部终端（`iTerm2` / `Terminal`）会话窗口几何位置记忆与桌面会话自动导入脚本
- `config/ClaudeCode.json`：`iTerm2` Claude Code 暖暗配色 Dynamic Profile 备份
- `config/Claude-Code.terminal`：原生 `Terminal.app` Claude Code 配色配置备份
- `config/zshrc-agy.zsh`：`~/.zshrc` 中 `agy()` 包装函数备份

## 软链接映射

`~/.local/bin/` 下保留以下脚本软链接：

- `~/.local/bin/agy-statusline` -> `bin/agy-statusline`
- `~/.local/bin/agy-window-geom` -> `bin/agy-window-geom`
