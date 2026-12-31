# EarpodsVoice 技术评审与技术方案 (v1.1)

## 1. 按键接管、状态机与本地架构

- **双接管源**：默认 `CGEventTap`（辅助功能权限拦截 `NX_KEYTYPE_PLAY`），可选 `IOHIDManager`（按产品名独占 EarPods，转发音量/切歌键）。
- **纯逻辑状态机 (`PressStateMachine`)**：解耦计时器与副作用，覆盖短按透传、长按启动、松开延迟（延迟期再按续录）、最长时长兜底。
- **预热回放音频流 (`AudioCapture` / `AudioRun`)**：按下瞬间采集并内存缓存，订阅时**先按序回放预热缓存、再推送实时 PCM 帧**。这一机制对**云端流式 ASR** 尤为关键：WebSocket 握手建立期间（通常 100~300 ms）用户已经开口说出的音频帧全部保存在 `AudioRun` 队列中，握手完成后瞬间回放补发，做到**零首字丢失**。

---

## 2. 云端 ASR（流式识别 vs 一次识别）技术方案评审

### 2.1 统一架构设计

新增 `CloudASRSettings`（按服务商隔离存储各自的 URL / 模型，同时保留向后兼容解码）与钥匙串多账号凭证存储（按 Provider 分别保存 `API Key` / `SecretKey`，切换服务商无需重复输入密钥）。

```mermaid
flowchart TD
    Ctrl["AppController"] --> Factory["CloudASRSessionFactory"]
    Factory -- "一次识别 (One-Shot)" --> OneShot
    Factory -- "流式识别 (Streaming)" --> Stream

    subgraph OneShot["一次识别会话 (松开后整段请求)"]
        W1["WhisperMultipartSession\n(Multipart WAV)"]
        Q1["QwenChatASRSession\n(Chat input_audio Base64 WAV)"]
        H1["HySentenceASRSession\n(TC3-HMAC-SHA256 / Bearer Gateway)"]
    end

    subgraph Stream["流式识别会话 (边说边推 PCM + 实时 HUD)"]
        WS_RT["RealtimeWSASRSession\n(Qwen Realtime / Whisper Realtime WS)"]
        WS_HY["HyRealtimeWSASRSession\n(Tencent ASR v2 WSS + HMAC-SHA1)"]
        SSE_W["WhisperMultipartSession (stream=true)\n(HTTP Multipart + SSE delta)"]
    end
```

### 2.2 各服务商协议细节与自定义 URL/KEY 支持

#### (1) Hy ASR 3.0（腾讯混元语音识别）
- **鉴权双模式自适应**：
  - **腾讯云原生凭证模式**（填写了 `AppID` + `SecretId` + `SecretKey`）：
    - **流式识别（WebSocket v2）**：默认端点模板 `wss://asr.cloud.tencent.com/asr/v2/{appid}`（支持用户自定义主机或完整 URL）。按腾讯云规范拼装 `engine_model_type=Hy-ASR`（可改）、`voice_format=1`（16k PCM16）、`needvad=1`、`secretid`、`timestamp`、`expired`、`nonce`、`voice_id`，对无协议头的 `host/path?sorted_query` 执行 **HMAC-SHA1 + Base64 + URL 编码** 生成 `signature`。连接后按 ~40ms（1280 字节）切块发送二进制 PCM 帧，实时解析服务端 JSON 的 `result.voice_text_str` 与 `result.slice_type`（`slice_type == 2` 时固化该句，多句自动拼接并在 HUD 实时展示）；松开后发送文本帧 `{"type":"end"}` 并等待 `final == 1`。
    - **一次识别（SentenceRecognition API 3.0）**：默认端点 `https://asr.tencentcloudapi.com`（可自定义代理域名）。构造 JSON 请求体 `{"EngSerViceType":"Hy-ASR","SourceType":1,"VoiceFormat":"wav","Data":"<base64>","DataLen":<len>}`，纯 Swift CryptoKit 实现标准 **TC3-HMAC-SHA256** 签名头（`Authorization`、`X-TC-Action: SentenceRecognition`、`X-TC-Version: 2019-06-14`、`X-TC-Timestamp`），解析 `Response.Result`。
  - **自定义网关 / 单 API Key 模式**（未填 SecretId，仅填写了自定义 `API URL` 和 `API Key`）：
    - 自动使用 `Authorization: Bearer <API_KEY>` 请求头接入企业的混元 ASR 代理网关（WebSocket 流式或 HTTP Multipart/JSON 一次识别）。

#### (2) Qwen ASR（阿里云百炼 / 通义千问语音识别）
- **流式识别（DashScope Realtime WebSocket）**：
  - 默认 URL：`wss://dashscope.aliyuncs.com/api-ws/v1/realtime`（自动附带 `?model=qwen3-asr-flash-realtime` 若 URL 未含 `model=`，支持自定义为北京/新加坡/专属 Workspace 域名如 `wss://{ws}.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime`）。
  - Header：`Authorization: Bearer <API_KEY>`。
  - 交互流程：连接建立后发送 `session.update`（配置 `input_audio_format: "pcm"`、`sample_rate: 16000`、`input_audio_transcription: { model, language }`、`turn_detection: server_vad`）；音频采集线程将 16k PCM16 切块 Base64 编码后持续发送 `{"type":"input_audio_buffer.append","audio":"..."}`；实时监听 `conversation.item.input_audio_transcription.text`（读取 `text` + `stash`）与 `.delta` 更新 HUD，`.completed` 固化句子；用户松开按键后依次发送 `input_audio_buffer.commit` 与 `session.finish`，收到 `session.finished`（或超时保护）后汇总结算文本。
- **一次识别（OpenAI 兼容多模态 Chat Completions）**：
  - 默认 URL：`https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions`（可自定义任意地域或网关 URL），默认模型 `qwen3-asr-flash`。
  - 请求体：`messages: [{ role: "user", content: [{ type: "input_audio", input_audio: { data: "data:audio/wav;base64,..." } }] }]` + `asr_options: { enable_itn: true, language }`。响应提取 `choices.0.message.content`。

#### (3) Whisper 服务（OpenAI / Groq / SiliconFlow / 自建服务）
- **一次识别**：标准 Multipart `POST /v1/audio/transcriptions`（默认 URL `https://api.openai.com/v1/audio/transcriptions`，模型 `gpt-4o-mini-transcribe` 或 `whisper-1`，可一键填 Groq / SiliconFlow / 本地 `whisper.cpp` 或任意自定义 URL + Key）。
- **流式识别（智能双协议支持）**：
  - 当流式 URL 为 **`wss://` 或 `ws://`**（默认 `wss://api.openai.com/v1/realtime?intent=transcription`）：采用 OpenAI Realtime Transcription WebSocket 协议（携带 `Authorization: Bearer <KEY>` 与 `OpenAI-Beta: realtime=v1`），发送 `transcription_session.update`（`input_audio_format: "pcm16"`，24kHz PCM16 实时重采样上行，`input_audio_transcription: { model, language, prompt }`），实时消费 `conversation.item.input_audio_transcription.delta` 与 `.completed`，松开后发送 `input_audio_buffer.commit` 收尾。
  - 当流式 URL 为 **`https://` 或 `http://`**（例如 `https://api.openai.com/v1/audio/transcriptions`）：自动在 Multipart 请求中附带 `stream=true`，通过 `URLSession.bytes` 实时解析 **Server-Sent Events (`text/event-stream`)** 的 `transcript.text.delta` / `choices.0.delta.content` 边收边刷 HUD，最终返回完整文本。

---

## 3. 核心可测试模块扩展 (`EarpodsCore`)

为保证所有签名与协议解析零偏差，把无网络依赖的算法全部放入 `EarpodsCore` 并编写单元测试：
- `TencentCloudSigner.swift`：
  - ASR WebSocket v2 的字典序查询串构造 + `HMAC-SHA1` + Base64 + RFC3986 严格 URL 编码。
  - 腾讯云 API v3 `TC3-HMAC-SHA256` 完整签名生成（CanonicalRequest → StringToSign → 派生 SigningKey → Authorization Header）。
- `ASRProtocolCodec.swift`：
  - 腾讯实时 ASR JSON 帧解析与多句 `slice_type` 文本聚合状态机。
  - OpenAI / Qwen Realtime WebSocket 事件解析器（兼容 `.text` / `stash`、`.delta`、`.completed`、`error`、`session.finished`）。
  - OpenAI / Whisper / Chat Completions SSE (`data: ...`) 行解析器。
  - Qwen `input_audio` JSON 请求体构造器。
