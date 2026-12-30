<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="HoverClip Icon" />
</p>

<h1 align="center">HoverClip</h1>

<p align="center">
  一款原生 SwiftUI / macOS 26 Liquid Glass 划词动作浮层工具。<br/>
  专注解决<strong>选字漏触发</strong>与<strong>和应用自带划词浮层互相遮挡</strong>两大痛点，并兼容开放的 <code>.popclipext</code> 扩展格式。
</p>

---

## 核心特性

1. **三层渐进高可靠取词引擎（全异步后台执行，不阻塞主线程）**
   - **L1 原生 AX 直读**：优先读取 `AXSelectedText` / `AXSelectedTextRange` 与选区屏幕坐标，跳过安全密码输入框（`AXSecureTextField`），零剪贴板副作用。
   - **L2 Electron / Chromium 无障碍树唤醒与短重试**：自动对 Chrome、Arc、Notion、飞书、Obsidian、VS Code 等应用启用 `AXManualAccessibility` 并短间隔补查，解决渲染进程同步延迟导致的漏触发。
   - **L3 静默 `Cmd+C` 兜底（尽力保护）**：仅在确认有效手势且允许兜底的应用内触发；串行备份与恢复 `NSPasteboard` 并附加 `org.nspasteboard.TransientType` 标记（注意：系统剪贴板仍可能被极少数不识别该标记的第三方工具观测，超大/延迟剪贴板项会自动放弃兜底以防丢失）。
   - **手动补触发**：集成 `KeyboardShortcuts` 全局快捷键录制 + 双击 `Option` 随时补触发 + 居中命令面板（默认 `⌃⌥Space`）。

2. **浮层融合合并 & 防遮挡体系**
   - **智能合并（Unified Merge）**：检测到目标应用弹出自身划词工具栏且全部按钮均可通过无障碍访问时，采集按钮并以 `AXPress` 无焦点透传，将「应用原生按钮 + HoverClip / 扩展动作」合为一条 Liquid Glass 胶囊；若点击透传失败会自动隐藏覆层让出原按钮。
   - **无缝贴边拼接（Docked Companion）**：当目标应用使用未暴露按钮的 Canvas、调色盘或复杂子菜单浮层时，保留原浮层并将一个紧凑的定制矢量玻璃胶囊紧贴吸附在其右边缘，悬停即展开扩展操作。
   - **微图标两段式（默认无浮层模式）**：选字后仅在鼠标右下方显示极小定制矢量悬浮图标，滑过展开、忽略即自动隐藏。
   - **按 App 独立规则**：直接在工具条右端设置按钮或偏好设置里为每个应用定制触发模式、融合策略与兜底开关。

3. **`.popclipext` 扩展兼容运行器**
   - 支持 `Config.yaml`（通过 `Yams`）、`Config.json`、`Config.js`、`Config.plist` 与 `#popclip` 代码片段；支持多动作 `actions:`、单动作 `action:` 与顶层写法。
   - 支持 **JavaScript**（`JavaScriptCore` 桥接 `popclip.*` API、非阻塞 async `fetch` / `require('axios')` 仅限 HTTP/HTTPS、`defineExtension` 与包内 `require` 路径限制）、**AppleScript**（单次词法替换 + stdin 执行）、**Shell**（并发管道防死锁 + 15s 超时与取消）、**URL**（RFC 3986 组件编码）、**KeyCombo**、**Shortcuts**、**Services** 及动态信息条（`{popclip wordcount}`）。
   - 支持只读同步本机 `~/Library/Application Support/PopClip/Extensions`，动态渲染扩展 `options`；其中 `.secret` 类型选项统一存入 **macOS 钥匙串（Keychain）**，不写入明文配置。
   - 注意：第三方脚本扩展具备用户级脚本/网络/按键能力，请仅安装并启用你信任来源的扩展；`iconify:` 图标会按需联网请求 `api.iconify.design` 并本地缓存。

4. **原生 macOS 26 质感与稳定配色**
   - macOS 26+ 浮层采用原生 `.glassEffect` Liquid Glass 叠加稳定亮度层，消除图标在明暗混合背景下的随机黑白闪烁；macOS 14–15 自动回退 `NSVisualEffectView`。
   - 集成成熟社区组件：[`sindresorhus/Settings`](https://github.com/sindresorhus/Settings)、[`sindresorhus/KeyboardShortcuts`](https://github.com/sindresorhus/KeyboardShortcuts)、[`jpsim/Yams`](https://github.com/jpsim/Yams)（均为 MIT 协议，打包产物随附完整许可声明）。

---

## 构建、验证与运行

环境要求：macOS 14+ 运行（体验原生 Liquid Glass 需 macOS 26+），构建需要支持 Swift 5.10+ / macOS 26 SDK 的工具链（Xcode 或 Command Line Tools）。

```bash
# 运行核心兼容与安全校验（在仅装 Command Line Tools 环境下亦可完整执行）
swift run HoverClipVerify

# 编译打包并签名 .app（默认 ad-hoc 签名用于本机运行；对外分发请传入 SIGN_IDENTITY="Developer ID Application: ..."）
./scripts/build_app.sh

# 启动应用
open build/HoverClip.app
```

首次启动后，请在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选 `HoverClip`；若使用 AppleScript 类插件（例如调用 Bob 翻译），首次触发时按提示允许「自动化」权限即可。

---

## 声明（Disclaimer）

HoverClip 是一个完全独立实现的开源 macOS 效率工具，代码、界面与图标均为原创编写与设计，不包含任何第三方闭源应用的二进制、资源或源码。本仓库仅出于互操作目的支持公开文档化的 `.popclipext` 扩展格式。**PopClip** 是 Pilotmoon Software 的注册商标，HoverClip 与 Pilotmoon Software 无任何隶属或背书关系。
