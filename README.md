<div align="center">
  <img src="Assets/AppIcon.png" width="112" height="112" alt="HoverClip" />
  <h1>HoverClip</h1>
  <p><strong>选中即用，但不打扰</strong> —— 原生 macOS 划词工具条，告别漏触发与弹窗互遮，兼容 <code>.popclipext</code> 插件。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-0f172a?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Liquid%20Glass-macOS%2026-145369?style=flat-square" alt="macOS 26 Liquid Glass" />
    <img src="https://img.shields.io/badge/Swift-Native-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
    <img src="https://img.shields.io/badge/License-MIT-22c55e?style=flat-square" alt="MIT License" />
  </p>
</div>

<br/>

## 为什么做 HoverClip？

用过划词工具的人通常都会遇到两个烦心事：

- **选完文字偶尔不弹出**：在 Chrome、Notion、飞书、Obsidian 或 Electron 应用里，划完字工具条经常毫无反应。
- **和应用自带菜单打架**：在 Notion、飞书文档、Word、PDF 阅读器里选中文字，应用自己弹一条、工具条再弹一条，直接叠在一起挡住正文。

**HoverClip** 就是为了解决这两个日常痛点而写的原生 Swift / SwiftUI 菜单栏应用，同时保留了大家最顺手的 `.popclipext` 插件生态。

---

## 主要特性

- **微图标两段式，默认零遮挡**
  选中文字后，只在选区右下方出现一个极小的悬浮图标。需要时鼠标滑过即展开完整动作条；只是普通复制或阅读，忽略它几秒后便自动消失。
- **与应用自带浮层和平共处**
  遇到 Notion、飞书、Word、备忘录等应用自带的划词栏时，支持自动融合成单条工具栏，或紧贴其右边缘无缝挂载一个扩展小胶囊，不再互相覆盖。
- **哪里划词都更稳**
  针对浏览器与 Electron 应用做了专门的选区同步优化，并内置全局快捷键（默认 `⌃⌥P`）、双击 `Option` 补触发以及居中命令面板（默认 `⌃⌥Space`），再难选的界面也能一键呼出。
- **直接复用你的 PopClip 插件**
  支持自动读取本机已有的 `.popclipext` 插件，也可以直接导入 `.popclipext` / `.popclipextz` 安装包或粘贴 `#popclip` 代码片段；兼容 JavaScript、AppleScript、Shell、URL、快捷键、快捷指令与动态字数统计等常见插件类型。
- **按应用自由定制**
  点击工具条最右侧的设置按钮，就能一键为当前应用切换「微图标 / 直接弹出 / 仅快捷键 / 禁用」。
- **轻量原生体验**
  纯 Swift 与 SwiftUI 构建，在 macOS 26 上原生支持 Liquid Glass 质感，极低内存占用；密码/API Key 类插件选项存入 macOS 钥匙串。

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
2. 切到任意浏览器、文档或笔记里选中一段文字，悬停右下方小图标即可展开操作栏。
3. 打开菜单栏图标 → **设置…**，在 **操作** 页可一键同步你原有的 PopClip 插件，或导入新的扩展包。

---

<details>
<summary><strong>技术实现与开发者指南</strong></summary>

### 取词与防遮挡机制

- **后台异步三层取词**：优先读取系统 Accessibility 选区（自动跳过 `AXSecureTextField` 密码框）；对 Chromium / Electron 应用按需唤醒无障碍树并做短异步重试；仅在允许兜底且确认为有效选词手势时，使用串行事务与剪贴板快照执行兜底复制并尽力恢复原剪贴板。
- **零主线程阻塞**：`CGEventTap` 回调不执行同步 AX IPC，选区读取、附近浮层检测与避障计算全部在后台异步完成并带超时预算。
- **焦点校验**：写操作（粘贴、剪切、快捷键透传）执行前会校验前台应用 PID，避免切换窗口后误写入其他文档。

### 扩展兼容与安全边界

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

HoverClip 是一款独立开发的开源 macOS 应用，所有源码、界面与图标均为原创，不包含任何第三方闭源应用的二进制、资源或代码，仅出于互操作目的兼容公开文档化的 `.popclipext` 扩展格式。**PopClip** 为 Pilotmoon Software 的注册商标，本项目与 Pilotmoon Software 无隶属或背书关系。
