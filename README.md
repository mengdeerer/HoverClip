<div align="center">
  <img src="Assets/AppIcon.png" width="112" height="112" alt="HoverClip" />
  <h1>HoverClip</h1>
  <p><strong>选中即用，但不打扰</strong> —— 原生 macOS 划词工具条，专注防遮挡、高可靠取词与开放脚本扩展。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-0f172a?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Liquid%20Glass-macOS%2026-145369?style=flat-square&logo=apple&logoColor=white" alt="macOS 26 Liquid Glass" />
    <img src="https://img.shields.io/badge/Swift-Native-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
    <img src="https://img.shields.io/badge/License-MIT-22c55e?style=flat-square" alt="MIT License" />
  </p>
</div>

<br/>

## 为什么做 HoverClip？

日常在 macOS 上划词处理文字时，最常见的两个困扰是：

- **选完文字偶尔不触发**：在 Chrome、Notion、飞书、Obsidian、WPS 等非原生界面里，划完字工具条经常毫无反应。
- **和应用自带浮层互相遮挡**：在 Notion、飞书文档、WPS、Word 或 PDF 阅读器中选中文字，应用自带的格式栏和划词工具条直接叠在一起，反而挡住正文。

**HoverClip** 是一个完全独立开发的轻量原生 Swift / SwiftUI 菜单栏应用，围绕这两个痛点重新设计了触发与交互体验。

---

## 主要特性

- **微图标两段式，默认零遮挡**
  选中文字后，只在选区角落出现一个极小的定制矢量悬浮图标。需要时鼠标滑过才展开动作条；普通复制或阅读时直接忽略，几秒后自动隐藏。
- **与应用自带浮层和平共处**
  遇到 Notion、飞书、WPS、Word、备忘录等应用的浮动工具条时，支持自动融合成单条工具栏，或紧贴其右边缘无缝挂载一个扩展胶囊，告别弹窗打架。
- **多引擎高可靠取词**
  针对浏览器、Electron 和 Qt/Office 应用（如 WPS、Word）做了专门适配，并内置全局快捷键（默认 `⌃⌥P`）、双击 `Option` 补触发以及居中命令面板（默认 `⌃⌥Space`）。
- **开放且兼容的扩展系统**
  原生支持 `.hoverclipext` 扩展包及 `#hoverclip` 脚本片段（YAML、JavaScript、AppleScript、Shell、URL、快捷键、快捷指令），同时也支持用户**手动导入**开放社区（MIT 生态）的 `.popclipext` / `.popclipextz` 扩展包；HoverClip 不会自动扫描或读取任何其他应用的私有目录。
- **按应用自由定制**
  点击工具条最右侧的设置按钮，即可为当前应用切换「微图标 / 直接弹出 / 仅快捷键 / 禁用」。
- **原生 macOS 质感与隐私保护**
  纯 Swift / SwiftUI 构建，在 macOS 26 上原生支持 Liquid Glass 质感；密钥类扩展选项存入 macOS 钥匙串，自动跳过密码输入框。

---

## 安装与使用

### 方式一：直接下载（推荐）

前往 [GitHub Releases](https://github.com/mengdeerer/HoverClip/releases/latest) 下载最新的 `HoverClip-*-arm64.dmg`（Apple Silicon），打开后将 **HoverClip** 拖入 **Applications** 即可。

> **首次打开提示说明**：当前版本使用本地 ad-hoc 签名（暂未经过 Apple 公证）。若 macOS 提示「无法验证开发者」或「已损坏」，在终端执行一次以下命令即可正常打开：
> ```bash
> xattr -cr /Applications/HoverClip.app
> ```

### 方式二：从源码构建并安装

环境要求：macOS 14 或更高版本（体验原生 Liquid Glass 需 macOS 26+），已安装 Xcode 或 Command Line Tools。

```bash
git clone https://github.com/mengdeerer/HoverClip.git
cd HoverClip
./scripts/build_app.sh --install
open /Applications/HoverClip.app
```

### 首次上手

1. 启动后按提示前往 **系统设置 → 隐私与安全性 → 辅助功能** 勾选 **HoverClip**。
2. 切到任意浏览器、文档或笔记里选中一段文字，悬停角落小图标即可展开操作栏。
3. 打开菜单栏图标 → **设置 → 操作**，点击「导入…」可手动导入 `.hoverclipext` 或兼容的 `.popclipext` 扩展包，也可粘贴自定义脚本片段。

### 官方维护扩展

仓库 [`Extensions/`](Extensions/README.md) 目录内置了 2 个开箱即用的效率扩展，可一键复制或手动导入：

- **备忘录（`AppendToNotes.hoverclipext`）**：提供「文字到备忘录」（默认 `划词摘录`）与「截屏到备忘录」（默认 `划词截屏`）两个独立模式，分别静默追加、零额外配置，并自动保护含附件、富文本、链接或共享状态的原笔记。
- **Gemini（`SendToGemini.hoverclipext`）**：一键将选中内容填入 Gemini 桌面端的新对话或当前对话（默认仅填入不自动发送，自动回车需在设置中显式开启）。

---

<details>
<summary><strong>技术实现与开发者指南</strong></summary>

### 取词与防遮挡机制

- **后台异步三层取词**：优先读取系统 Accessibility 选区（自动跳过 `AXSecureTextField` 密码框）；对 Chromium / Electron 应用按需唤醒无障碍树并做短异步重试；对不暴露 `AXSelectedText` 的 Qt/Office 画布应用（如 WPS、Word）直接走串行事务剪贴板兜底并尽力恢复原剪贴板。
- **零主线程阻塞**：`CGEventTap` 回调不执行同步 AX IPC，选区读取、附近浮层检测与避障计算全部在后台异步完成并带超时预算。
- **焦点校验**：写操作（粘贴、剪切、快捷键透传）执行前校验前台应用 PID，避免切换窗口后误写入其他文档。

### 扩展格式与安全边界

- 所有扩展仅保存在 `~/Library/Application Support/HoverClip/Extensions`，完全由用户手动导入或创建。
- 配置加载顺序：`Config.yaml` → `Config.json` → `Config.js` → `Config.plist`，支持多动作 `actions`、单动作 `action` 与顶层写法。
- JavaScript 运行时基于系统 `JavaScriptCore`，提供异步 `fetch` / `require('axios')`（仅限 HTTP/HTTPS）与包内相对 `require` 路径限制；Shell / AppleScript 均带超时、并发管道防死锁与单次词法替换。
- 请仅安装和启用你信任来源的第三方脚本扩展；`iconify:` 图标会按需联网请求 `api.iconify.design` 并本地缓存。

### 常用开发命令

```bash
# 运行核心兼容与安全校验（仅装 Command Line Tools 亦可运行）
swift run HoverClipVerify

# 仅构建打包至 build/HoverClip.app（对外分发可通过 SIGN_IDENTITY 指定开发者证书）
./scripts/build_app.sh

# 构建并安装到 /Applications/HoverClip.app
./scripts/build_app.sh --install

# 打包 Release 所需的 DMG、ZIP 与 SHA256SUMS.txt
./scripts/package_release.sh 0.2.1
```

### 致谢

HoverClip 集成了以下优秀的开源组件（MIT License）：

- [sindresorhus/Settings](https://github.com/sindresorhus/Settings) — 原生 macOS 偏好设置窗口
- [sindresorhus/KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) — 全局快捷键与录制器
- [jpsim/Yams](https://github.com/jpsim/Yams) — Swift YAML 解析器

</details>

---

## 协议与声明

本项目基于 [MIT License](LICENSE) 开源。

HoverClip 是一款独立开发的开源 macOS 应用，所有源码、界面与图标均为原创，不包含任何第三方闭源应用的二进制、资源或代码，也不会自动读取任何其他应用的私有目录。仅出于用户互操作便利，支持手动导入公开文档化的 `.popclipext` 扩展格式。PopClip 为 Pilotmoon Software 的注册商标，本项目与 Pilotmoon Software 无任何隶属或背书关系。
