# EarpodsVoice 需求说明

> 版本：v1.1　日期：2026-12-30　状态：已更新（新增云端 ASR 流式识别与一次识别，内置 Hy ASR 3.0 / Qwen ASR / Whisper）

## 1. 背景与目标

在 macOS 上把 **EarPods 线控中间按钮** 变成一个"按住说话"的全局语音输入键：

- 长按中间键 → 开始语音识别；松开 → 结束识别并把文字输入到当前光标处。
- 识别后端可选：**系统语音识别**、**云端 ASR 服务（支持流式识别 & 一次识别）**、**绑定第三方输入法（如微信输入法）的语音输入**。
- 不影响 EarPods 原有的短按"播放/暂停"体验。

原始及增量需求逐条拆解：

| # | 原始描述 | 需求解读 |
|---|---|---|
| R1 | 原生 macOS 工具 | Swift 原生 App，菜单栏常驻，无 Dock 图标 |
| R2 | 通过辅助控制 API 接管中间按钮长按动作 | 借助辅助功能权限下的事件拦截（CGEventTap）或可选 HID 独占，截获中间键产生的"播放/暂停"事件并吞掉，避免误触音乐播放 |
| R3 | 长按开始语音识别，松开后结束 | 按下超过「长按阈值」才算长按；短按仍然作为播放/暂停透传给系统 |
| R4 | 松开后结束支持自定义延迟阈值 | 松开后再等待「松开延迟」才真正结束，用来收录句尾；延迟期内再次按下视为继续同一段录音 |
| R5 | 支持系统语音识别 | Apple Speech 框架（macOS 26 用 SpeechAnalyzer/DictationTranscriber，旧系统用 SFSpeechRecognizer） |
| R6 | 云端 API 对接 ASR 服务支持**流式识别**和**一次识别**两种 | 云端引擎统一支持 **流式识别（Streaming，边说边传边出字）** 与 **一次识别（One-Shot，松开后整段上传识别）** 两种模式自由切换 |
| R7 | 支持 **Hy ASR 3.0**、**Qwen ASR**、**Whisper** 服务接入，支持自定义 API URL 和 KEY | 为三家主流服务及通用自定义服务提供原生协议适配，同时**每个服务均支持自定义覆盖 API URL（一次识别 URL / 流式 URL）和 API Key / 密钥凭证** |
| R8 | 支持与微信输入法等输入法的语音识别绑定 | 长按时（可选地）切换到指定输入法，并模拟该输入法的语音快捷键（按住型或切换型），松开时结束，文字由输入法自己上屏 |

## 2. 功能需求

### 2.1 按键接管与时序（P0）
- 全局截获 EarPods 中间键按下/松开；支持「事件拦截（CGEventTap）」与「HID 独占耳机」两种模式。
- **长按阈值**（150–1500 ms，默认 350 ms）、**松开延迟**（0–3000 ms，默认 300 ms，延迟期再按无缝续录）、**最长时长**（默认 120 s）、**麦克风预热**（按下即内存缓存，不吞首字）。

### 2.2 云端 ASR 服务矩阵（P0，v1.1 核心升级）

用户可在设置中选择云端服务商（Provider）与识别模式（**流式识别 Streaming** / **一次识别 One-Shot**），并且**所有服务商均可自定义修改 API URL、模型名与 API Key**：

| 服务商 | 流式识别（Streaming） | 一次识别（One-Shot） | 凭证与自定义能力 |
|---|---|---|---|
| **Hy ASR 3.0**（腾讯混元 ASR） | WebSocket 实时语音识别 v2（`wss://asr.cloud.tencent.com/asr/v2/{appid}`，16k PCM 分片实时上行 + `{"type":"end"}` 结束帧，`slice_type` 实时稳态/非稳态文字合并）。支持腾讯云原生 HMAC-SHA1 签名，也支持自定义网关 Bearer API Key 直连 | 腾讯云 API 3.0 `SentenceRecognition`（`https://asr.tencentcloudapi.com`，`EngSerViceType=Hy-ASR`，支持 TC3-HMAC-SHA256 原生签名；若填自定义网关 URL + 单 API Key 也兼容 Bearer JSON/Multipart） | 支持填写 `AppID + SecretId + SecretKey`（或单 `API Key` 网关模式），URL 与引擎模型（默认 `Hy-ASR`）均可自定义 |
| **Qwen ASR**（通义千问 / 百炼 DashScope） | WebSocket Realtime API（默认 `wss://dashscope.aliyuncs.com/api-ws/v1/realtime`，模型 `qwen3-asr-flash-realtime`）：实时发送 Base64 PCM16 帧（`input_audio_buffer.append`），实时接收 `stash` / `delta` 中间文字与 `completed` 最终文本，松开后 `commit` + `session.finish` | OpenAI 兼容多模态 Chat 接口（默认 `https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions`，模型 `qwen3-asr-flash`），以 `input_audio` (`data:audio/wav;base64,...`) 上传整段音频并提取识别结果 | 自定义流式 WSS URL、一次识别 HTTP URL、API Key（钥匙串独立存储）、模型名、语言提示 |
| **Whisper / OpenAI 兼容**（OpenAI / Groq / SiliconFlow / 本地服务） | 支持两种流式：1) **Realtime WebSocket**（如 `wss://api.openai.com/v1/realtime?intent=transcription`，实时推 24kHz/16kHz PCM16）；2) 若流式 URL 填为 `http(s)://`（如 `/v1/audio/transcriptions`），自动启用 `stream=true` **SSE 流式输出** | 标准 Multipart `/v1/audio/transcriptions` 整段 WAV 上传，返回 JSON/纯文本 | 自定义一次识别 URL、流式 URL、API Key、模型名、提示词、自定义鉴权 Header 与 JSON 提取路径 |
| **自定义兼容服务** | 支持任意兼容 OpenAI Realtime WebSocket 或 HTTP SSE 的自建/第三方流式网关 | 支持任意兼容 Multipart 音频上传的 HTTP 接口，可自定义 JSON 返回字段路径（如 `result.text`） | 完全自定义 URL、Header、前缀、API Key、JSON Path |

### 2.3 系统语音识别 & 输入法绑定 & 文本输出（P0）
- **系统语音识别**：`SpeechAnalyzer`（macOS 26+）与 `SFSpeechRecognizer` 自动切换。
- **输入法绑定**：支持微信输入法（按住 `fn`）、系统听写（双击 `Control`）等一键预设与任意单修饰键/组合键录制。
- **文本输出**：剪贴板粘贴（备份并恢复原剪贴板）、辅助功能直写（失败回退粘贴）、Unicode 模拟键入。
- **反馈与诊断**：屏幕底部非激活毛玻璃 HUD（流式识别时实时滚动展示云端返回的中间文字）、提示音、实时诊断日志面板与无耳机模拟测试录音。
