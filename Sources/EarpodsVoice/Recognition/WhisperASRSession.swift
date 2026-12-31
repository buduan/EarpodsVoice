import AVFoundation
import EarpodsCore
import Foundation

/// Whisper 及通用自定义兼容 ASR 会话实现：
/// - 一次识别：标准 Multipart `/v1/audio/transcriptions` 整段 WAV 上传（兼容 OpenAI / Groq / SiliconFlow / 本地 whisper.cpp / 任意自定义 JSON 路径）。
/// - 流式识别：
///   1) 当流式 URL 为 `wss://` 或 `ws://`（如 `wss://api.openai.com/v1/realtime?intent=transcription`）时，走 OpenAI Realtime Transcription WebSocket，24kHz PCM16 实时上行并实时回显 `delta`；
///   2) 当流式 URL 为 `https://` 或 `http://`（如 `https://api.openai.com/v1/audio/transcriptions`）时，自动启用 Multipart `stream=true` Server-Sent Events 流式接收。
enum WhisperASRSessionBuilder {
    @MainActor
    static func make(
        settings: CloudASRSettings,
        endpointConfig: ProviderEndpointConfig,
        credentials: CloudASRCredentials,
        providerLabel: String
    ) -> RecognitionSession {
        switch settings.mode {
        case .streaming:
            let rawURL = endpointConfig.streamingURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if rawURL.hasPrefix("ws://") || rawURL.hasPrefix("wss://") {
                return WhisperRealtimeWSSession(
                    settings: settings,
                    endpointConfig: endpointConfig,
                    credentials: credentials,
                    providerLabel: providerLabel
                )
            }
            return WhisperMultipartSession(
                settings: settings,
                endpointConfig: endpointConfig,
                credentials: credentials,
                streamSSE: true,
                providerLabel: providerLabel
            )
        case .oneShot:
            return WhisperMultipartSession(
                settings: settings,
                endpointConfig: endpointConfig,
                credentials: credentials,
                streamSSE: false,
                providerLabel: providerLabel
            )
        }
    }
}

// MARK: - 1. Whisper / OpenAI Realtime WebSocket 流式识别

@MainActor
final class WhisperRealtimeWSSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case invalidURL(String)
        case converterUnavailable
        case serverError(String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .invalidURL(let u): return L10n("error.whisperStreamingInvalidURL", ["url": u])
            case .converterUnavailable: return L10n("error.cannotInitPCM24k")
            case .serverError(let msg): return L10n("error.realtimeServiceError", ["message": msg])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let endpointConfig: ProviderEndpointConfig
    private let credentials: CloudASRCredentials
    private let providerLabel: String

    private let ws = WebSocketConnection()
    // 24kHz 16-bit mono: 100ms = 4800 bytes
    private let pipe = PCMChunkPipe(chunkBytes: 4800)
    private var aggregator = ASRProtocolCodec.RealtimeWSAggregator()

    private var sendTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var finishedWaiter: CheckedContinuation<Void, Never>?
    private var isCompletedReceived = false
    private var remoteError: Error?

    init(
        settings: CloudASRSettings,
        endpointConfig: ProviderEndpointConfig,
        credentials: CloudASRCredentials,
        providerLabel: String
    ) {
        self.settings = settings
        self.endpointConfig = endpointConfig
        self.credentials = credentials
        self.providerLabel = providerLabel
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }
        guard let format24k = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: true
        ) else {
            throw SessionError.converterUnavailable
        }
        let converter = PCMConverter(outputFormat: format24k)

        let rawURL = endpointConfig.streamingURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL) else {
            throw SessionError.invalidURL(rawURL)
        }

        // 先挂载音频缓存，确保握手期间零丢字
        let chunkPipe = self.pipe
        audio.subscribe { buffer in
            if let buffer {
                if let pcm = converter.convert(buffer),
                   let bytes = PCMConverter.extractInt16Data(from: pcm) {
                    chunkPipe.push(bytes)
                }
            } else {
                chunkPipe.finish()
            }
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
        let headerName = settings.authHeaderName.trimmingCharacters(in: .whitespaces)
        if !credentials.apiKey.isEmpty, !headerName.isEmpty {
            request.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: headerName)
        }
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")

        events.onStatusNote(L10n("status.connectingProviderStreaming", ["provider": providerLabel]))
        try await ws.connect(request: request)

        let model = endpointConfig.streamingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var transcriptionObj: [String: Any] = [
            "model": model.isEmpty ? "gpt-4o-mini-transcribe" : model,
        ]
        let lang = settings.language.trimmingCharacters(in: .whitespaces)
        if !lang.isEmpty { transcriptionObj["language"] = lang }
        let prompt = settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty { transcriptionObj["prompt"] = prompt }

        // 判断 URL 是否为专用 transcription intent
        let isTranscriptionIntent = rawURL.contains("intent=transcription")
        let updatePayload: [String: Any]
        if isTranscriptionIntent {
            updatePayload = [
                "type": "transcription_session.update",
                "session": [
                    "input_audio_format": "pcm16",
                    "input_audio_transcription": transcriptionObj,
                    "turn_detection": [
                        "type": "server_vad",
                        "silence_duration_ms": 400,
                    ],
                ],
            ]
        } else {
            updatePayload = [
                "type": "session.update",
                "session": [
                    "modalities": ["text"],
                    "input_audio_format": "pcm16",
                    "input_audio_transcription": transcriptionObj,
                    "turn_detection": [
                        "type": "server_vad",
                        "silence_duration_ms": 400,
                    ],
                ],
            ]
        }
        try await ws.sendJSON(updatePayload)
        events.onStatusNote(L10n("status.listeningProviderStreaming", ["provider": providerLabel]))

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
                        case .partial(let text):
                            events.onPartialText(text)
                        case .utteranceCompleted(let text):
                            events.onPartialText(text)
                            if self.finishedWaiter != nil {
                                self.isCompletedReceived = true
                                self.resumeWaiter()
                            }
                        case .sessionFinished(let text):
                            events.onPartialText(text)
                            self.isCompletedReceived = true
                            self.resumeWaiter()
                            return
                        case .serverError(let msg):
                            self.remoteError = SessionError.serverError(msg)
                            self.resumeWaiter()
                            return
                        }
                    }
                } catch {
                    self?.resumeWaiter()
                    break
                }
            }
        }

        let stream = pipe.stream
        sendTask = Task.detached {
            for await chunk in stream {
                if Task.isCancelled { break }
                do {
                    try await wsConn.sendJSON([
                        "type": "input_audio_buffer.append",
                        "audio": chunk.base64EncodedString(),
                    ])
                } catch {
                    break
                }
            }
        }
    }

    func finish() async throws -> String? {
        await sendTask?.value
        try? await ws.sendJSON(["type": "input_audio_buffer.commit"])

        // 等待最后一句的 completed 事件返回（最长 2.5s 超时保护）
        if !isCompletedReceived && remoteError == nil {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    guard let self, !self.isCompletedReceived, self.remoteError == nil else { return }
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.finishedWaiter = cont
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
                await group.next()
                group.cancelAll()
                self.resumeWaiter()
            }
        }

        receiveTask?.cancel()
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
        resumeWaiter()
        ws.close()
    }

    private func resumeWaiter() {
        if let w = finishedWaiter {
            finishedWaiter = nil
            w.resume()
        }
    }
}

// MARK: - 2. Whisper / 自定义 Multipart 一次识别 (& HTTP SSE 流式输出)

@MainActor
final class WhisperMultipartSession: RecognitionSession {
    enum APIError: LocalizedError {
        case missingAudio
        case invalidEndpoint(String)
        case converterUnavailable
        case httpError(Int, String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .invalidEndpoint(let url): return L10n("error.whisperInvalidURL", ["url": url])
            case .converterUnavailable: return L10n("error.cannotInitPCM16k")
            case .httpError(let code, let detail):
                return detail.isEmpty ? L10n("error.httpFailed", ["code": "\(code)"]) : L10n("error.httpError", ["code": "\(code)", "detail": detail])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let endpointConfig: ProviderEndpointConfig
    private let credentials: CloudASRCredentials
    private let streamSSE: Bool
    private let providerLabel: String
    private let accumulator = PCMAccumulator()
    private var events = SessionEvents()

    init(
        settings: CloudASRSettings,
        endpointConfig: ProviderEndpointConfig,
        credentials: CloudASRCredentials,
        streamSSE: Bool,
        providerLabel: String
    ) {
        self.settings = settings
        self.endpointConfig = endpointConfig
        self.credentials = credentials
        self.streamSSE = streamSSE
        self.providerLabel = providerLabel
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw APIError.missingAudio }
        let rawURL = (streamSSE ? endpointConfig.streamingURL : endpointConfig.oneShotURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard URL(string: rawURL) != nil else {
            throw APIError.invalidEndpoint(rawURL)
        }
        guard let converter = PCMConverter.makePCM16Mono16k() else {
            throw APIError.converterUnavailable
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

        let rawURL = (streamSSE ? endpointConfig.streamingURL : endpointConfig.oneShotURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL) else {
            throw APIError.invalidEndpoint(rawURL)
        }
        let model = (streamSSE ? endpointConfig.streamingModel : endpointConfig.oneShotModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        events.onStatusNote(L10n("status.requestingProvider", ["provider": providerLabel]))

        let wavData = WAVEncoder.encode(pcm16: pcmBytes, sampleRate: 16_000, channels: 1)
        var form = MultipartFormData()
        form.addFile(name: "file", filename: "speech.wav", mimeType: "audio/wav", data: wavData)
        if !model.isEmpty {
            form.addField(name: "model", value: model)
        }
        if !settings.language.trimmingCharacters(in: .whitespaces).isEmpty {
            form.addField(name: "language", value: settings.language.trimmingCharacters(in: .whitespaces))
        }
        if !settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            form.addField(name: "prompt", value: settings.prompt)
        }
        if streamSSE {
            form.addField(name: "stream", value: "true")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")

        let headerName = settings.authHeaderName.trimmingCharacters(in: .whitespaces)
        if !credentials.apiKey.isEmpty, !headerName.isEmpty {
            request.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: headerName)
        }
        request.httpBody = form.finalized()

        if streamSSE {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var errData = Data()
                for try await b in bytes { errData.append(b) }
                let msg = ResponseTextExtractor.errorMessage(from: errData) ?? ""
                throw APIError.httpError(http.statusCode, msg)
            }
            let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            if contentType.contains("event-stream") {
                var sse = ASRProtocolCodec.SSETranscriptAggregator()
                for try await line in bytes.lines {
                    if let updated = try sse.ingest(line: line) {
                        events.onPartialText(updated)
                    }
                    if sse.isDone { break }
                }
                return sse.accumulatedText
            } else {
                // 服务端未开启 SSE（例如本地 whisper.cpp），自动降级为整包解析
                var fullData = Data()
                for try await b in bytes { fullData.append(b) }
                return try ResponseTextExtractor.extract(from: fullData, path: settings.responseTextPath)
            }
        } else {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let msg = ResponseTextExtractor.errorMessage(from: data) ?? ""
                throw APIError.httpError(http.statusCode, msg)
            }
            return try ResponseTextExtractor.extract(from: data, path: settings.responseTextPath)
        }
    }

    func cancel() {
        accumulator.markFinished()
    }
}
