import AVFoundation
import EarpodsCore
import Foundation

/// 通义千问 Qwen ASR 会话实现：
/// - 流式识别：DashScope Realtime WebSocket (`qwen3-asr-flash-realtime`)，实时推送 Base64 PCM16 并回显 `stash` / `text`；
///   若用户将流式 URL 填为 `http(s)://`（如 `/compatible-mode/v1/chat/completions`），自动切换为 HTTP SSE `stream=true` 流式输出。
/// - 一次识别：OpenAI 兼容多模态 Chat Completions `input_audio` (`qwen3-asr-flash`)。
enum QwenASRSessionBuilder {
    @MainActor
    static func make(settings: CloudASRSettings, credentials: CloudASRCredentials) -> RecognitionSession {
        switch settings.mode {
        case .streaming:
            let url = settings.qwenConfig.streamingURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if url.hasPrefix("http://") || url.hasPrefix("https://") {
                return QwenHTTPASRSession(settings: settings, credentials: credentials, streamResponse: true)
            }
            return QwenRealtimeWSASRSession(settings: settings, credentials: credentials)
        case .oneShot:
            return QwenHTTPASRSession(settings: settings, credentials: credentials, streamResponse: false)
        }
    }
}

// MARK: - 1. Qwen ASR 流式识别 (Realtime WebSocket)

@MainActor
final class QwenRealtimeWSASRSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case missingAPIKey
        case invalidURL(String)
        case converterUnavailable
        case serverError(String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .missingAPIKey: return L10n("error.qwenMissingAPIKey")
            case .invalidURL(let u): return L10n("error.qwenStreamingInvalidURL", ["url": u])
            case .converterUnavailable: return L10n("error.cannotInitPCM16k")
            case .serverError(let msg): return L10n("error.qwenServiceError", ["message": msg])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let credentials: CloudASRCredentials
    private let ws = WebSocketConnection()
    // 16kHz 16-bit mono: 100ms = 3200 bytes
    private let pipe = PCMChunkPipe(chunkBytes: 3200)
    private var aggregator = ASRProtocolCodec.RealtimeWSAggregator()

    private var sendTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var remoteError: Error?

    init(settings: CloudASRSettings, credentials: CloudASRCredentials) {
        self.settings = settings
        self.credentials = credentials
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }
        guard !credentials.apiKey.isEmpty else { throw SessionError.missingAPIKey }
        guard let converter = PCMConverter.makePCM16Mono16k() else {
            throw SessionError.converterUnavailable
        }

        // 先挂载音频缓存，防止握手期间丢字
        let chunkPipe = self.pipe
        audio.subscribe { buffer in
            if let buffer {
                if let pcm16 = converter.convert(buffer),
                   let bytes = PCMConverter.extractInt16Data(from: pcm16) {
                    chunkPipe.push(bytes)
                }
            } else {
                chunkPipe.finish()
            }
        }

        let cfg = settings.qwenConfig
        let model = cfg.streamingModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "qwen3-asr-flash-realtime"
            : cfg.streamingModel.trimmingCharacters(in: .whitespacesAndNewlines)

        let rawURL = cfg.streamingURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: rawURL) else {
            throw SessionError.invalidURL(rawURL)
        }
        var qItems = comps.queryItems ?? []
        if !qItems.contains(where: { $0.name == "model" }) {
            qItems.append(URLQueryItem(name: "model", value: model))
        }
        comps.queryItems = qItems
        guard let url = comps.url else {
            throw SessionError.invalidURL(rawURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
        let headerName = settings.authHeaderName.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Authorization"
            : settings.authHeaderName.trimmingCharacters(in: .whitespaces)
        request.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: headerName)

        events.onStatusNote(L10n("status.connectingQwenStreaming"))
        try await ws.connect(request: request)

        // 发送 session.update 配置 16kHz PCM 输入及语言选项
        var transcriptionCfg: [String: Any] = ["model": model]
        let lang = settings.language.trimmingCharacters(in: .whitespaces)
        if !lang.isEmpty {
            transcriptionCfg["language"] = lang
        }
        let sessionUpdate: [String: Any] = [
            "event_id": "evt_\(UUID().uuidString.prefix(8))",
            "type": "session.update",
            "session": [
                "modalities": ["text"],
                "input_audio_format": "pcm",
                "sample_rate": 16000,
                "input_audio_transcription": transcriptionCfg,
                "turn_detection": [
                    "type": "server_vad",
                    "silence_duration_ms": 400,
                ],
            ],
        ]
        try await ws.sendJSON(sessionUpdate)
        events.onStatusNote(L10n("status.listeningQwenStreaming"))
        DiagnosticsLog.shared.info(L10n("status.qwenStreamingConnected", ["host": url.host ?? ""]))

        let wsConn = self.ws
        receiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let frame = try await wsConn.receiveData()
                    guard let self else { break }
                    if let evt = self.aggregator.ingest(jsonData: frame) {
                        switch evt {
                        case .sessionReady:
                            break
                        case .partial(let text), .utteranceCompleted(let text):
                            events.onPartialText(text)
                        case .sessionFinished(let text):
                            events.onPartialText(text)
                            return
                        case .serverError(let msg):
                            self.remoteError = SessionError.serverError(msg)
                            return
                        }
                    }
                } catch {
                    break
                }
            }
        }

        let stream = pipe.stream
        sendTask = Task.detached {
            var idx = 0
            for await chunk in stream {
                if Task.isCancelled { break }
                idx += 1
                let payload: [String: Any] = [
                    "event_id": "aud_\(idx)",
                    "type": "input_audio_buffer.append",
                    "audio": chunk.base64EncodedString(),
                ]
                do {
                    try await wsConn.sendJSON(payload)
                } catch {
                    break
                }
            }
        }
    }

    func finish() async throws -> String? {
        await sendTask?.value
        // 提交缓冲区并通知会话结束
        try? await ws.sendJSON([
            "event_id": "evt_commit",
            "type": "input_audio_buffer.commit",
        ])
        try? await ws.sendJSON([
            "event_id": "evt_finish",
            "type": "session.finish",
        ])

        if let rTask = receiveTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await rTask.value }
                group.addTask { try? await Task.sleep(nanoseconds: 3_500_000_000) }
                await group.next()
                group.cancelAll()
            }
        }

        ws.close()
        let final = aggregator.composedText
        if final.isEmpty, let err = remoteError {
            throw err
        }
        return final
    }

    func cancel() {
        pipe.finish()
        sendTask?.cancel()
        receiveTask?.cancel()
        ws.close()
    }
}

// MARK: - 2. Qwen ASR 一次识别 (& HTTP SSE 流式兼容)

@MainActor
final class QwenHTTPASRSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case missingAPIKey
        case invalidURL(String)
        case converterUnavailable
        case httpError(Int, String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .missingAPIKey: return L10n("error.qwenMissingAPIKeyShort")
            case .invalidURL(let u): return L10n("error.qwenInvalidURL", ["url": u])
            case .converterUnavailable: return L10n("error.cannotInitPCM16k")
            case .httpError(let code, let msg):
                return msg.isEmpty ? L10n("error.qwenHTTPFailed", ["code": "\(code)"]) : L10n("error.qwenHTTPError", ["code": "\(code)", "message": msg])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let credentials: CloudASRCredentials
    private let streamResponse: Bool
    private let accumulator = PCMAccumulator()
    private var events = SessionEvents()

    init(settings: CloudASRSettings, credentials: CloudASRCredentials, streamResponse: Bool) {
        self.settings = settings
        self.credentials = credentials
        self.streamResponse = streamResponse
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }
        guard !credentials.apiKey.isEmpty else { throw SessionError.missingAPIKey }
        let rawURL = (streamResponse ? settings.qwenConfig.streamingURL : settings.qwenConfig.oneShotURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard URL(string: rawURL) != nil else {
            throw SessionError.invalidURL(rawURL)
        }
        guard let converter = PCMConverter.makePCM16Mono16k() else {
            throw SessionError.converterUnavailable
        }
        self.events = events

        let acc = accumulator
        audio.subscribe { buffer in
            if let buffer {
                if let pcm16 = converter.convert(buffer),
                   let bytes = PCMConverter.extractInt16Data(from: pcm16) {
                    acc.append(bytes)
                }
            } else {
                acc.markFinished()
            }
        }
    }

    func finish() async throws -> String? {
        await accumulator.waitUntilFinished()
        let pcmBytes = accumulator.snapshot()
        let duration = WAVEncoder.duration(ofPCM16Bytes: pcmBytes.count, sampleRate: 16_000)
        guard duration >= 0.12 else { return "" }

        let cfg = settings.qwenConfig
        let rawURL = (streamResponse ? cfg.streamingURL : cfg.oneShotURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL) else {
            throw SessionError.invalidURL(rawURL)
        }
        let model = (streamResponse ? cfg.streamingModel : cfg.oneShotModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        events.onStatusNote(L10n("status.requestingQwenOneShot"))
        let wavData = WAVEncoder.encode(pcm16: pcmBytes, sampleRate: 16_000, channels: 1)
        let body = try ASRProtocolCodec.buildQwenChatCompletionBody(
            wavData: wavData,
            model: model.isEmpty ? "qwen3-asr-flash" : model,
            language: settings.language,
            prompt: settings.prompt,
            enableITN: settings.enableITN,
            stream: streamResponse
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let headerName = settings.authHeaderName.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Authorization"
            : settings.authHeaderName.trimmingCharacters(in: .whitespaces)
        request.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: headerName)
        request.httpBody = body

        if streamResponse {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var errData = Data()
                for try await b in bytes { errData.append(b) }
                let msg = ResponseTextExtractor.errorMessage(from: errData) ?? ""
                throw SessionError.httpError(http.statusCode, msg)
            }
            var sse = ASRProtocolCodec.SSETranscriptAggregator()
            for try await line in bytes.lines {
                if let updated = try sse.ingest(line: line) {
                    events.onPartialText(updated)
                }
                if sse.isDone { break }
            }
            return sse.accumulatedText
        } else {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let msg = ResponseTextExtractor.errorMessage(from: data) ?? ""
                throw SessionError.httpError(http.statusCode, msg)
            }
            return try ASRProtocolCodec.extractChatCompletionText(from: data)
        }
    }

    func cancel() {
        accumulator.markFinished()
    }
}
