# EarpodsVoice

原生 macOS 菜单栏工具：通过辅助功能事件拦截（或 IOKit HID 独占）接管 **EarPods 线控中间按钮** 的长按动作——**长按开始语音识别，松开（经过可配置的延迟阈值后）自动结束并将文字上屏**，短按依旧保留系统原本的「播放 / 暂停」功能。

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple)
![Swift 6+](https://img.shields.io/badge/Swift-6%2B-orange?logo=swift)
[![Release](https://img.shields.io/github/v/release/buduan/EarpodsVoice)](https://github.com/buduan/EarpodsVoice/releases)

---

## 目录

- [核心特性](#核心特性)
- [系统要求与权限](#系统要求与权限)
- [安装与使用](#安装与使用)
- [从源码构建与运行](#从源码构建与运行)
- [发布流程（GitHub Actions）](#发布流程github-actions)
- [目录结构](#目录结构)
- [国际化 (i18n)](#国际化-i18n)
- [项目文档](#项目文档)

---

## 核心特性

### 原生按键接管与精准时序状态机
- **事件拦截模式（默认）**：基于 `CGEventTap` 辅助功能 API 全局拦截 `NX_KEYTYPE_PLAY`，阻止长按误触音乐播放。
- **HID 独占模式（可选）**：基于 `IOHIDManager` 仅独占名称匹配的耳机设备（默认匹配 `EarPods`），不影响键盘 F8，耳机音量与切歌键自动转发给系统。
- **自定义阈值**：支持配置「长按判定阈值」（150–1500 ms）与「松开结束延迟阈值」（0–3000 ms）；松开延迟期内再次按下可无缝续接同一段语音。
- **按下瞬间麦克风预热**：按下即在内存缓存音频，长按成立或云端 WebSocket 握手完成后自动回放补发给识别器，零首字丢失；短按自动丢弃缓存并把点击透传回系统。

### 云端 ASR 服务接入（支持「流式识别」与「一次识别」双模式）
- **Hy ASR 3.0（腾讯混元语音识别）**
  - **流式识别**：实时 WebSocket v2 (`wss://asr.cloud.tencent.com/asr/v2/{appid}`，模型默认 `Hy-ASR`)，40ms 16kHz PCM 分片实时上行，边说边在底部 HUD 实时出字。
  - **一次识别**：腾讯云 API 3.0 `SentenceRecognition` (`https://asr.tencentcloudapi.com`，`EngSerViceType=Hy-ASR`)。
  - **双鉴权支持**：既支持腾讯云原生 `AppID + SecretId + SecretKey`（内置 `HMAC-SHA1` 与 `TC3-HMAC-SHA256` 签名），也支持**自定义代理网关 URL + 单一 API Key**。
- **Qwen ASR（通义千问 / 阿里云百炼 DashScope）**
  - **流式识别**：Realtime WebSocket (`wss://dashscope.aliyuncs.com/api-ws/v1/realtime`，模型默认 `qwen3-asr-flash-realtime`)，实时推送 Base64 PCM16 并回显 `stash/text` 增量文字；内置北京 / 新加坡节点快捷切换，也支持任意自定义 URL。
  - **一次识别**：OpenAI 兼容多模态接口 (`/compatible-mode/v1/chat/completions`，模型默认 `qwen3-asr-flash`)，支持 ITN 逆文本标准化与语言/上下文提示。
- **Whisper 服务 & 自定义兼容 API**
  - **流式识别**：流式 URL 为 `wss://` 时走 OpenAI Realtime Transcription WebSocket（24kHz PCM16 实时推送）；流式 URL 为 `https://` 时自动开启 Multipart `stream=true` 解析 SSE (`text/event-stream`) 增量输出。
  - **一次识别**：标准 Multipart `/v1/audio/transcriptions` WAV 上传，内置 OpenAI、Groq、SiliconFlow、本地 `whisper.cpp` 一键模板，支持自定义鉴权 Header 与返回 JSON 字段路径。
- 所有服务商的自定义 URL、模型与密钥（安全存储于 macOS 钥匙串）均**按服务商独立保存**，在菜单栏即可一键切换服务商和「流式 / 一次识别」模式。

### 系统语音识别 & 输入法绑定
- **系统语音识别**：macOS 26+ 优先使用全新设备端 `SpeechAnalyzer` / `DictationTranscriber`（自动按需下载模型，失败平滑回退），兼容 macOS 14+ `SFSpeechRecognizer`。
- **输入法绑定**：支持录制任意组合键或**单独修饰键**（如 `fn`、左/右 `Control`、右 `Option`），支持「按住型」与「切换型（可设连按次数）」，内置「微信输入法 · 按住 fn 说话」与「系统听写 · 按两下 Control」预设。

### 高兼容文本输出与交互反馈
- 支持**剪贴板粘贴（自动备份并恢复原剪贴板）**、**辅助功能 `AXSelectedText` 直写（失败回退粘贴）**、**Unicode 模拟键入**。
- 屏幕底部非激活毛玻璃 HUD 浮窗（实时音量波形 + 流式转写预览，不抢焦点）、提示音、实时诊断日志面板与无需耳机的模拟测试录音。

---

## 系统要求与权限

- **系统版本**：macOS 14.0 或更高版本（macOS 26+ 可启用 `SpeechAnalyzer` 设备端识别）
- **必需权限**（首次使用按引导在「系统设置 → 隐私与安全性」中授权）：
  - **辅助功能 (Accessibility)**：用于拦截媒体键以及模拟按键/粘贴上屏。
  - **麦克风 (Microphone)**：用于采集语音音频。
  - **语音识别 (Speech Recognition)**：仅在使用系统语音识别模式时需要。
  - **输入监控 (Input Monitoring)**：仅在启用 HID 独占模式时需要。

---

## 安装与使用

1. 前往 [GitHub Releases](https://github.com/buduan/EarpodsVoice/releases) 下载最新版本的 `EarpodsVoice-<version>-<arch>.dmg`。
2. 双击打开 DMG，将 `EarpodsVoice.app` 拖入 `Applications` 文件夹。
3. 首次打开若遇到 macOS Gatekeeper 提示：
   - **App Store 和受认可的开发者**：双击打开一次 → 点击「完成」→ 前往 **系统设置 → 隐私与安全性** 点击「仍要打开 / 允许（Open Anyway / Allow）」即可启动。
   - **任何来源（允许未知来源）**：直接双击打开即可。
4. 启动后可在菜单栏找到 EarpodsVoice 图标，完成权限授权并选择识别后端（系统语音识别 / 云端 ASR / 输入法绑定）。

---

## 从源码构建与运行

无需安装完整 Xcode，仅需 macOS **Command Line Tools**（Swift 6+）：

```bash
# 1. 运行核心逻辑与云端签名/协议解析单元测试
make test

# 2. 编译 Release 并打包签名到 dist/EarpodsVoice.app
make app

# 3. 构建拖拽安装 DMG 到 dist/EarpodsVoice-<version>-<arch>.dmg
make dmg
# 或者直接一步构建 app + dmg：
./scripts/build-app.sh --dmg

# 4. 启动应用
open dist/EarpodsVoice.app
```

> **签名与公证说明**：
> - 未配置 Apple Developer ID 证书时，脚本默认使用清理后的 Ad-hoc 签名（`codesign --force --deep --sign -`）并通过 `codesign --verify --deep --strict` 校验，避免出现「应用已损坏」提示。
> - 若本地频繁重新编译，可使用固定自签名证书避免每次重新勾选辅助功能权限：
>   ```bash
>   CODESIGN_IDENTITY="EarpodsVoice Dev" make app
>   ```
> - 若需要正式公证分发，可指定 Developer ID 证书与 `notarytool` keychain profile：
>   ```bash
>   CODESIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="your-profile" make dmg
>   ```

---

## 发布流程（GitHub Actions）

项目已配置自动化发布流水线 [`.github/workflows/release.yml`](.github/workflows/release.yml)：

1. 当推送匹配 `v*` 的 tag（例如 `v1.0.0`、`v1.1.0-beta.1`）时自动触发（也支持在 Actions 页面通过 `workflow_dispatch` 手动触发并指定 tag）。
2. 自动从该 tag 切出并推送对应的发布分支 `release/<tag>`（如 `release/v1.0.0`）。
3. 在 `macos-26` Runner 上：
   - 同步 `Info.plist` 中的版本号与 tag 保持一致；
   - 执行 `swift test` 单元测试；
   - 使用 `SKIP_DMG_UI=1 ./scripts/build-app.sh --dmg` 构建 Release `.app` 并打包 `.dmg`；
   - 生成 `SHA256SUMS.txt` 校验文件。
4. 自动创建/更新 GitHub Release（含自动生成的 Release Notes，带 `-` 后缀的 tag 自动标记为 Prerelease）并上传 `.dmg` 与 `SHA256SUMS.txt`。

发布新版本示例：

```bash
git tag v1.0.0
git push origin v1.0.0
```

---

## 目录结构

```text
.
├── .github/workflows/release.yml   # Tag 触发切出 release 分支、构建并发布 Release
├── Package.swift                   # SwiftPM 包定义
├── Makefile                        # 常用构建/测试/打包快捷命令
├── Sources/
│   ├── EarpodsCore/                # 核心状态机、ASR 协议编解码、签名、i18n 等纯逻辑
│   └── EarpodsVoice/               # macOS 菜单栏应用（输入拦截、音频采集、识别、输出、UI）
├── Tests/EarpodsCoreTests/         # 单元测试
├── Resources/                      # Info.plist、应用图标、i18n JSON 文案
├── scripts/
│   ├── build-app.sh                # 编译并组装签名 .app
│   └── build-dmg.sh                # 构建拖拽安装 .dmg
└── docs/                           # 需求、技术设计与实施计划文档
```

---

## 国际化 (i18n)

界面文案通过 JSON 配置文件管理，首批提供简体中文、繁体中文与英文：

- `Resources/i18n/zh-Hans.json` — 简体中文（默认回退语言）
- `Resources/i18n/zh-Hant.json` — 繁体中文
- `Resources/i18n/en.json` — 英文

配置文件为嵌套 JSON，按 `.` 展开为 key（例如 `settings.general.language`）；三份文件的 key 与 `{占位符}` 需保持一致。代码中通过 `L10n("key", ["name": value])` 或 `I18n.shared.localize(...)` 取文案，缺失 key 依次回退到简中配置和 key 本身。`I18n` 会根据 macOS 首选语言自动选择，也可通过 `I18n.shared.setLocale(.en)` / `setPreferredLanguage("system")` 切换并持久化到 UserDefaults（`EarpodsVoice.i18n.locale`）。

> 目前已完成配置与加载机制，现有 UI 文案仍为硬编码中文，后续可按 key 逐步替换。

---

## 项目文档

- [01-requirements.md](docs/01-requirements.md) — 需求梳理与边界定义
- [02-technical-design.md](docs/02-technical-design.md) — 技术评审与架构方案
- [03-implementation-plan.md](docs/03-implementation-plan.md) — 分阶段实施方案与验收清单
