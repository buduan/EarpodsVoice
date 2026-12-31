# EarpodsVoice 实施方案 (v1.1)

## 增量实施任务拆分（云端 ASR 流式 + 一次识别 & 多服务接入）

### 阶段 A：核心协议与签名库 (`EarpodsCore`)
- [ ] 扩展 `AppSettings.swift`：
  - 将原 `EngineKind.customAPI` 升级为云端 ASR 引擎（保留旧 JSON `"customAPI"` 向后兼容解码）。
  - 新增 `CloudASRProvider`（`hyASR`、`qwenASR`、`whisper`、`custom`）与 `CloudASRMode`（`streaming` 流式识别、`oneShot` 一次识别）。
  - 新增 `CloudASRSettings`：为每个 Provider 独立维护可编辑的 **一次识别 URL**、**流式识别 URL**、**模型/引擎名**、语言、提示词、超时等配置，并提供「恢复默认地址」能力。
- [ ] 新增 `TencentCloudSigner.swift`（基于 Apple `CryptoKit`，零第三方依赖）：
  - `signWebSocketV2(...)`：生成 `wss://.../asr/v2/{appid}?...&signature=...`
  - `signTC3(...)`：生成腾讯云 API 3.0 `TC3-HMAC-SHA256` 请求头字典
- [ ] 新增 `ASRProtocolCodec.swift`：
  - `HyRealtimeTranscriptAggregator`：处理 `index` / `slice_type` (0/1/2) / `voice_text_str` / `final`
  - `RealtimeEventParser`：统一解析 Qwen Realtime (`stash` + `text`) 与 OpenAI Realtime (`delta` + `completed`) 事件流
  - `SSETranscriptParser`：解析 HTTP `stream=true` 的 `data:` 事件流
  - `QwenChatPayloadBuilder`：构造 `input_audio` (`data:audio/wav;base64,...`) 请求 JSON
- [ ] 新增单元测试 `Tests/EarpodsCoreTests/CloudASRTests.swift` 校验所有签名向量、URL 编码、流式分片聚合与 SSE 解析。

### 阶段 B：流式与一次识别会话层 (`Sources/EarpodsVoice/Recognition/`)
- [ ] 新增 `WebSocketClient.swift`：基于 `URLSessionWebSocketTask` 的轻量异步封装（支持自定义 Header、连接握手等待、并发安全的文本/二进制发送与异步消息流）。
- [ ] 新增 `HyASRSession.swift`：
  - `HyRealtimeWSASRSession`（流式）：16k PCM16 实时 40ms (1280B) 分片发送 + 实时 HUD 回调 + `{"type":"end"}` 收尾等待 `final == 1`；兼容腾讯云签名与自定义网关 Bearer Key。
  - `HySentenceASRSession`（一次识别）：`SentenceRecognition` API 3.0（TC3 签名）或自定义网关 Bearer 请求。
- [ ] 新增 `QwenASRSession.swift`：
  - `QwenRealtimeWSASRSession`（流式）：DashScope Realtime WS `session.update` → 16k PCM16 Base64 `input_audio_buffer.append` → 实时 `stash/text` 刷新 HUD → `input_audio_buffer.commit` + `session.finish`。
  - `QwenOneShotASRSession`（一次识别）：OpenAI 兼容 Chat Completions `input_audio` Base64 WAV 上传（同时支持 `stream: false` 一次返回）。
- [ ] 升级 `WhisperASRSession.swift`（替代并增强原 `CustomAPISession`）：
  - `WhisperOneShotSession`：Multipart WAV 上传（支持 Whisper / Groq / SiliconFlow / 自定义 JSON 路径）。
  - `WhisperRealtimeWSSession`：当流式 URL 为 `ws(s)://` 时走 OpenAI Realtime Transcription WebSocket（24kHz PCM16 实时推送）。
  - `WhisperSSESession`：当流式 URL 为 `http(s)://` 时走 Multipart `stream=true` SSE 流式响应。
- [ ] 更新 `RecognitionSessionFactory`：按 `provider` × `mode` 路由到对应会话实现。

### 阶段 C：多服务商钥匙串管理与设置界面 (`Services/` & `UI/`)
- [ ] 扩展 `SettingsStore.swift`：按服务商隔离读写 Keychain 密钥（`apiKey(for: provider)`，以及 Hy ASR 专属的 `hySecretId` / `hySecretKey` / `hyBearerKey`），互不覆盖。
- [ ] 升级 `SettingsView.swift` 的「语音识别」标签页：
  - 云端 ASR 卡片支持选择 **服务商**（Hy ASR 3.0 / Qwen ASR / Whisper / 自定义兼容 API）与 **识别模式**（流式识别 / 一次识别）。
  - 直接暴露可自由编辑的 **API URL**（根据当前所选模式高亮当前生效的流式 URL 或一次识别 URL，也可同时查看/恢复默认 URL）与 **API Key / 腾讯云密钥** 输入框。
  - Whisper 服务商下保留 OpenAI / Groq / SiliconFlow / 本地 `whisper.cpp` 快捷模板按钮；Qwen ASR 下提供北京节点 / 新加坡节点快捷切换。

### 阶段 D：测试、打包与文档更新
- [ ] 运行 `make test` 验证全部单元测试通过。
- [ ] 运行 `make app` 重新打包签名 `dist/EarpodsVoice.app` 并更新 `README.md`。
