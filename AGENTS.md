# MyAgy 开发规则（Agent 必读）

本仓库在两台 Mac 上开发，代码通过 GitHub（`git@github.com:madlunabuilder/MyAgy.git`）同步。开始任何工作前，先运行 `uname -m` 判断当前是哪台机器：

| `uname -m` | 机器 | 职责 |
|---|---|---|
| `x86_64` | MacBook Air（Intel，随身携带） | 日常开发、本地测试；发版时只打 **Intel 版** DMG |
| `arm64` | Mac mini M4 | 开发、Apple Silicon 相关优化；发版时只打 **Apple Silicon 版** DMG |

## 一、默认工作方式：本地编译验证并自动安装到「应用程序」，不打包发版

功能做完后：
1. 编译本机架构 Release 版：`./scripts/build-app.sh`（不要加 `UNIVERSAL=1`）
2. 运行自检：`./dist/MyAgy.app/Contents/MacOS/MyAgy --self-test`，必须输出 `SELF_TEST_PASSED`
3. 替换安装到本机「应用程序」：`rm -rf /Applications/MyAgy.app && cp -R dist/MyAgy.app /Applications/MyAgy.app`（禁止关闭或 kill 正在运行的 MyAgy 进程，避免中断当前会话）
4. 告诉用户改了什么，并提醒用户退出后重新打开「应用程序」里的 MyAgy 以生效。

除非用户明确说出第二节里对应的指令，否则**禁止**：
- 用 `UNIVERSAL=1` 构建（两台机器各打各的架构，不再做通用版）
- 运行 `./scripts/make-dmg.sh`
- `git push`、`gh release create`、`gh release upload`

## 二、用户指令

### 「本地提交」
1. 确认 `scripts/build-app.sh` 中的 `CFBundleShortVersionString` / `CFBundleVersion` 已经是新版本。如果这个版本的 tag 已存在（`git tag -l vX.Y.Z`），先问用户要不要升版本号，不要自己决定。
2. 在 `CHANGELOG.md` 顶部写这个版本的中文更新记录，格式沿用已有条目：`## [X.Y.Z] - YYYY-MM-DD`，按「新增 / 优化 / 修复 / 其他」分类。如果文件里有 `## [未发布]` 小节，把它的内容并入这个版本，然后删除该小节。
3. `git add -A`，检查 `git status -s`，不能包含 `.build/`、`dist/`、`.DS_Store`。
4. `git commit -m "vX.Y.Z：<中文摘要>" -m "详见 CHANGELOG.md"`，然后 `git tag -a vX.Y.Z -m "MyAgy X.Y.Z"`。
5. 不编译 Release 版，不打包，不推送。

### 「临时提交」（功能没做完，但要换电脑继续）
1. `git add -A`，检查 `git status -s`，不能包含 `.build/`、`dist/`、`.DS_Store`。
2. `git commit -m "wip：<中文说明进度>"`。不改版本号，不写 CHANGELOG，不打 tag。
3. 接着按「推送」的步骤推到 GitHub，方便另一台电脑「拉取」后继续开发。
4. 等功能做完再「本地提交」时，正常升版本号、写 CHANGELOG，中间的 wip 提交保留在历史里就行，不需要合并。

### 「推送」（把代码同步给另一台电脑）
1. `git fetch origin --tags`；如果远端有新提交，先 `git pull --rebase`，遇到冲突就停下来告诉用户。
2. `git push --follow-tags`。只推送代码和 tag，不打包，不发 Release。

### 「拉取」（开始工作前同步另一台电脑的代码）
运行 `git pull --rebase` 和 `git fetch --tags`，然后简要汇报拉到了哪些提交。如果工作区有未提交的改动，先告诉用户，不要擅自 stash 或丢弃。

### 「发版」（或「上传」）
在当前机器上为最新的版本 tag（`git describe --tags --abbrev=0`，下面记为 vX.Y.Z）打本机架构的安装包：
1. 先按「推送」的步骤把代码推上去，并确认 HEAD 就是 vX.Y.Z 对应的提交；如果不是，先问用户。
2. 编译本机架构的 Release 版：`./scripts/build-app.sh`（不要加 `UNIVERSAL=1`）。
3. 验证：`lipo -archs dist/MyAgy.app/Contents/MacOS/MyAgy` 只包含本机架构；Info.plist 中的版本号等于 X.Y.Z；`--self-test` 通过。
4. 打包：`./scripts/make-dmg.sh`，脚本会按架构自动生成 `dist/MyAgy-X.Y.Z-intel.dmg` 或 `dist/MyAgy-X.Y.Z-apple-silicon.dmg`。
5. 发布：
   - 如果 `gh release view vX.Y.Z` 显示不存在：`gh release create vX.Y.Z <dmg> --title "MyAgy X.Y.Z" --notes-file <说明文件>`。说明 = CHANGELOG 中上次正式发版之后所有版本的条目 + 下面的安装说明。
   - 如果已经存在（另一台电脑先发了）：`gh release upload vX.Y.Z <dmg> --clobber`，不要改动已有的说明。
6. 汇报 Release 链接，并提醒用户到另一台电脑上也说一次「发版」，补上另一个架构的 DMG。

安装说明模板：
- 提供两个安装包：`MyAgy-X.Y.Z-apple-silicon.dmg`（M 系列芯片）和 `MyAgy-X.Y.Z-intel.dmg`（Intel 芯片），可以在左上角  →「关于本机」查看芯片类型。M 系列芯片的 Mac 也能通过 Rosetta 运行 Intel 版，但推荐使用 Apple Silicon 版。
- 系统要求 macOS 14+，并且需要已安装 Antigravity CLI（`agy`）。
- 首次打开（应用未公证）：右键点击「打开」；或在「系统设置 → 隐私与安全性」里点「仍要打开」；或在终端执行 `xattr -dr com.apple.quarantine /Applications/MyAgy.app`。

## 三、分支与双机同步
- 两台电脑都**直接在 `main` 分支上工作**，不开其他分支（同一个人，两台电脑轮流用）。
- **换电脑的标准流程**：离开当前电脑前，先「本地提交」（或「临时提交」）再「推送」；到另一台电脑开始工作前，先「拉取」。
- 同步一律用 `git pull --rebase`，保持提交历史是一条直线，不产生 merge 提交。rebase 遇到冲突就停下来，告诉用户冲突在哪些文件，不要自己选择保留哪一边。
- 防止版本号撞车：「本地提交」之前先运行 `git fetch origin --tags`；如果远端已经有这个版本的 tag，或者远端 main 有本地没有的提交，先「拉取」，再和用户确认版本号。
- 不要使用 `git push --force`、`git reset --hard`、`git stash`，也不要删除 tag，除非用户明确要求。

## 四、技术红线与架构约定

### 安全与分工边界
- **禁止使用 `agy acp`**，必须通过嵌入式 PTY 运行真实 `agy` CLI。
- **禁止修改 `~/.gemini/antigravity-cli/settings.json` 与 `~/.zshrc`**；应用自身数据统一落盘到 `~/Library/Application Support/MyAgy/`（如 `preferences.json`、`todos.json`、`fx_cache.json`）。
- **禁止关闭或 kill 正在运行的 MyAgy 进程**（当前开发会话可能正运行在其中）；自检通过后允许通过 `rm -rf /Applications/MyAgy.app && cp -R dist/MyAgy.app /Applications/MyAgy.app` 替换安装包体，由用户重启生效。
- **零新增第三方依赖**：除现有 `SwiftTerm` 外，只使用原生 `Foundation` / `AppKit` / `SwiftUI`。
- **主题与外观文件边界**：`Sources/MyAgy/Theme/AppTheme.swift`、`Sources/MyAgy/Theme/AppFonts.swift`、`Sources/MyAgy/UI/AppearanceInspectorView.swift` 由专门对话维护，未经用户确认不要修改；新 UI 直接复用 `PanelTheme`、`AppTheme` 与 `AppFonts`。

### 性能、省内存与跨架构铁律
- **终端默认渲染器保持 CoreGraphics**：保留 `disableFullRedrawOnAnyChanges = true` 与 `MyAgyTerminalView` PTY 分片合并；不要默认开启 SwiftTerm 1.21.0 实验性 Metal 渲染器（Intel 核显打字会丢帧闪烁，仅保留 `MYAGY_ENABLE_METAL=1` 供手动测试）。
- **懒加载与状态隔离**：右侧抽屉收起时销毁 SwiftUI 视图树，新增功能 Store（如 `ToolboxContainer` 下各 Store）按需懒初始化，**严禁**将高频更新 Store 以 `@ObservedObject` 挂在 `RightInspectorRootView` 顶层；终端区浮层只用纯 AppKit 轻量 `NSView`（禁用 `NSVisualEffectView` 动态毛玻璃与额外 `NSHostingView`），交互完成后立即将 `FirstResponder` 归还活跃终端。
- **低唤醒与零常驻 `URLCache`**：空闲或暂停态必须销毁 Timer（0 唤醒），窗口不可见（`occlusionState`）时停高频 UI 刷新；网络请求使用 `URLSessionConfiguration.ephemeral` 并显式设 `urlCache = nil`。
- **跨架构与底层细节防坑**：SwiftUI 复杂 `body` 必须拆分成小视图，几何数值显式标注 `CGFloat`（勿混用 `Double` 与 `CGFloat`），防止 M4 `arm64` 下 SwiftUI type-check 超时；`SystemMonitorService` 中的 `AppleSMC` 保持 80 字节显式缓冲区 C ABI，不要改回普通 Swift 嵌套 struct；本机未装 `rg`，搜索代码使用 `grep`。

### 其他约定
- 编译或自检失败时，不要为了绕过失败而擅自改业务逻辑，停下来向用户汇报。
- **终端沙盒拦截原因与跨机处理规范**（`git` 写操作 / 联网推送 / `hdiutil` / `gh`）：
  - **原因**：终端标准沙盒默认同时限制「`.git/` 目录写权限」和「外网访问」。因此 `git add` / `commit` / `tag` / `fetch` 等通常会立即报错 `Operation not permitted`；而 `git push` / `git fetch` / `gh` 等联网命令在沙盒阻断网络、系统钥匙串凭证或本地代理时，**可能不会立刻报错退出，而是静默挂起超过等待时间被转入后台任务**（例如使用 HTTPS remote `https://github.com/...` 时）。
  - **双机差异**：另一台电脑**不一定出现完全相同的现象**——若另一台电脑改用 SSH（`git@github.com:...`）、不同代理配置，可能立即报错而不是挂起；若用户在该机已放行权限白名单或未启用沙盒，则在沙盒内可直接成功。
  - **解决措施（跨机通用）**：仍坚持「先在标准沙盒中尝试，受阻再提权」，避免在已放行环境的机器上多余弹授权；一旦遇到 `Operation not permitted`，或联网类 `git`/`gh` 命令在沙盒中超过等待时间无输出被转入后台，**不要干等后台任务超时**，应立即用 `manage_task` 取消卡住的后台任务，再仅对该单条命令使用 `BypassSandbox: true` 重试（不连带提权整条命令链）。

## 五、M4 首次配置（只需做一次）
1. 安装命令行工具：`xcode-select --install`
2. 安装 GitHub CLI 并登录：`gh auth login`（选择 SSH，账号 madlunabuilder）
3. 克隆仓库：`git clone git@github.com:madlunabuilder/MyAgy.git`，之后在仓库目录里工作。
4. 设置拉取默认用 rebase：`git config --global pull.rebase true`；并确认提交身份和 Air 一致：`git config --global user.name "madluna"`、`git config --global user.email "360188960+madlunabuilder@users.noreply.github.com"`。
