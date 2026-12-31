import AVFoundation
import EarpodsCore
import Foundation

/// 腾讯混元 Hy ASR 3.0 会话实现（同时支持「流式识别 WebSocket」与「一次识别 SentenceRecognition」）。
/// 支持：
/// 1) 腾讯云原生签名（AppID + SecretId + SecretKey）
/// 2) 自定义网关（自定义 API URL + 单 API Key Bearer 鉴权）
enum HyASRSessionBuilder {
    @MainActor
    static func make(settings: CloudASRSettings, credentials: CloudASRCredentials) -> RecognitionSession {
        switch settings.mode {
        case .streaming:
            return HyRealtimeWSASRSession(settings: settings, credentials: credentials)
        case .oneShot:
            return HyOneShotASRSession(settings: settings, credentials: credentials)
        }
    }
}

// MARK: - 1. Hy ASR 3.0 流式识别 (WebSocket)

@MainActor
final class HyRealtimeWSASRSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case converterUnavailable
        case invalidURL(String)
        case missingAPIKey
        case serverError(String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .converterUnavailable: return L10n("error.cannotInitPCM16k")
            case .invalidURL(let u): return L10n("error.hyStreamingInvalidURL", ["url": u])
            case .missingAPIKey: return L10n("error.hyMissingCredentials")
            case .serverError(let msg): return L10n("error.hyServiceError", ["message": msg])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let credentials: CloudASRCredentials
    private let ws = WebSocketConnection()
    // 16kHz 16-bit 单声道：40ms = 1280 字节（腾讯云官方推荐实时帧长）
    private let pipe = PCMChunkPipe(chunkBytes: 1280)
    private var aggregator = ASRProtocolCodec.HyRealtimeAggregator()

    private var sendTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var remoteError: Error?

    init(settings: CloudASRSettings, credentials: CloudASRCredentials) {
        self.settings = settings
        self.credentials = credentials
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }
        guard let converter = PCMConverter.makePCM16Mono16k() else {
            throw SessionError.converterUnavailable
        }

        // 1. 立即订阅音频流，使握手期间的预热与实时音频全部进入 PCMChunkPipe 缓冲队列，不丢字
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

        // 2. 构造握手请求（原生 HMAC-SHA1 URL 签名 或 自定义网关 Bearer Key）
        let request = try buildHandshakeRequest()
        events.onStatusNote(L10n("status.connectingHyStreaming"))
        try await ws.connect(request: request)
        events.onStatusNote(L10n("status.listeningHyStreaming"))
        DiagnosticsLog.shared.info(L10n("status.hyStreamingConnected", ["host": request.url?.host ?? ""]))

        // 3. 启动下行接收循环，实时刷新 HUD
        let wsConn = self.ws
        receiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let frame = try await wsConn.receiveData()
                    guard let self else { break }
                    if let evt = self.aggregator.ingest(jsonData: frame) {
                        switch evt {
                        case .handshakeOK:
                            break
                        case .partial(let text):
                            events.onPartialText(text)
                        case .finished(let text):
                            events.onPartialText(text)
                            return
                        case .serverError(let code, let msg):
                            self.remoteError = SessionError.serverError("[\(code)] \(msg)")
                            return
                        }
                    }
                } catch {
                    break
                }
            }
        }

        // 4. 启动上行音频分片发送循环（连接前积压的预热块以小间隔快速追平，之后自然跟随麦克风实时速率）
        let stream = pipe.stream
        sendTask = Task.detached {
            for await chunk in stream {
                if Task.isCancelled { break }
                do {
                    try await wsConn.sendBinary(chunk)
                } catch {
                    break
                }
            }
        }
    }

    func finish() async throws -> String? {
        // 等待所有本地采集的 PCM 分片发完
        await sendTask?.value
        // 发送腾讯云 ASR 结束指令帧
        try? await ws.sendJSON(["type": "end"])

        // 等待服务端返回 `final: 1`（最长等待 4 秒兜底）
        if let rTask = receiveTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await rTask.value }
                group.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000) }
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

    private func buildHandshakeRequest() throws -> URLRequest {
        let cfg = settings.hyConfig
        let rawURL = cfg.streamingURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = cfg.streamingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = TimeInterval(max(5, settings.timeoutSeconds))

        switch settings.hyAuthMode {
        case .tencentSignature:
            let now = Int(Date().timeIntervalSince1970)
            let nonce = Int.random(in: 100_000...999_999_999)
            let voiceID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let signedURL = try TencentCloudSigner.buildRealtimeWebSocketURL(
                endpointTemplate: rawURL,
                appID: settings.hyAppID,
                secretID: credentials.tencentSecretID,
                secretKey: credentials.tencentSecretKey,
                engineModelType: model.isEmpty ? "Hy-ASR" : model,
                voiceID: voiceID,
                timestamp: now,
                nonce: nonce
            )
            var req = URLRequest(url: signedURL)
            req.timeoutInterval = timeout
            return req

        case .apiKeyGateway:
            guard !credentials.apiKey.isEmpty else {
                throw SessionError.missingAPIKey
            }
            let substituted = rawURL
                .replacingOccurrences(of: "{appid}", with: settings.hyAppID)
                .replacingOccurrences(of: "<appid>", with: settings.hyAppID)
            guard var comps = URLComponents(string: substituted) else {
                throw SessionError.invalidURL(rawURL)
            }
            if !model.isEmpty {
                var items = comps.queryItems ?? []
                if !items.contains(where: { $0.name == "model" || $0.name == "engine_model_type" }) {
                    items.append(URLQueryItem(name: "engine_model_type", value: model))
                }
                comps.queryItems = items
            }
            guard let url = comps.url else {
                throw SessionError.invalidURL(rawURL)
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = timeout
            let header = settings.authHeaderName.trimmingCharacters(in: .whitespaces)
            if !header.isEmpty {
                req.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: header)
            }
            return req
        }
    }
}

// MARK: - 2. Hy ASR 3.0 一次识别 (SentenceRecognition API 3.0 / 自定义网关)

@MainActor
final class HyOneShotASRSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case converterUnavailable
        case invalidURL(String)
        case missingAPIKey
        case httpError(Int, String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .converterUnavailable: return L10n("error.cannotInitPCM16k")
            case .invalidURL(let u): return L10n("error.hyOneShotInvalidURL", ["url": u])
            case .missingAPIKey: return L10n("error.hyMissingCredentials")
            case .httpError(let code, let msg):
                return msg.isEmpty ? L10n("error.hyHTTPFailed", ["code": "\(code)"]) : L10n("error.hyHTTPError", ["code": "\(code)", "message": msg])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: CloudASRSettings
    private let credentials: CloudASRCredentials
    private let accumulator = PCMAccumulator()
    private var events = SessionEvents()

    init(settings: CloudASRSettings, credentials: CloudASRCredentials) {
        self.settings = settings
        self.credentials = credentials
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }
        let rawURL = settings.hyConfig.oneShotURL.trimmingCharacters(in: .whitespacesAndNewlines)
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

        let cfg = settings.hyConfig
        let rawURL = cfg.oneShotURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL) else {
            throw SessionError.invalidURL(rawURL)
        }

        events.onStatusNote(L10n("status.requestingHyOneShot"))
        let wavData = WAVEncoder.encode(pcm16: pcmBytes, sampleRate: 16_000, channels: 1)
        let model = cfg.oneShotModel.trimmingCharacters(in: .whitespacesAndNewlines)

        switch settings.hyAuthMode {
        case .tencentSignature:
            let payload = try ASRProtocolCodec.buildTencentSentenceRecognitionBody(
                wavData: wavData,
                engineServiceType: model.isEmpty ? "Hy-ASR" : model
            )
            let now = Int(Date().timeIntervalSince1970)
            let headers = try TencentCloudSigner.buildTC3Headers(
                endpoint: rawURL,
                secretID: credentials.tencentSecretID,
                secretKey: credentials.tencentSecretKey,
                payload: payload,
                timestamp: now
            )
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
            for (k, v) in headers where k.lowercased() != "host" {
                request.setValue(v, forHTTPHeaderField: k)
            }
            request.httpBody = payload

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let msg = ResponseTextExtractor.errorMessage(from: data) ?? ""
                throw SessionError.httpError(http.statusCode, msg)
            }
            return try ASRProtocolCodec.extractTencentSentenceResult(from: data)

        case .apiKeyGateway:
            guard !credentials.apiKey.isEmpty else {
                throw SessionError.missingAPIKey
            }
            // 自定义网关优先走通用 OpenAI Multipart 兼容上传，兼容绝大多数自建混元 ASR 网关
            var form = MultipartFormData()
            form.addFile(name: "file", filename: "speech.wav", mimeType: "audio/wav", data: wavData)
            form.addField(name: "model", value: model.isEmpty ? "Hy-ASR" : model)
            if !settings.language.trimmingCharacters(in: .whitespaces).isEmpty {
                form.addField(name: "language", value: settings.language.trimmingCharacters(in: .whitespaces))
            }
            if !settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                form.addField(name: "prompt", value: settings.prompt)
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = TimeInterval(max(5, settings.timeoutSeconds))
            request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            let header = settings.authHeaderName.trimmingCharacters(in: .whitespaces)
            if !header.isEmpty {
                request.setValue("\(settings.authValuePrefix)\(credentials.apiKey)", forHTTPHeaderField: header)
            }
            request.httpBody = form.finalized()

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let msg = ResponseTextExtractor.errorMessage(from: data) ?? ""
                throw SessionError.httpError(http.statusCode, msg)
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["Response"] != nil {
                return try ASRProtocolCodec.extractTencentSentenceResult(from: data)
            }
            return try ResponseTextExtractor.extract(from: data, path: settings.responseTextPath)
        }
    }

    func cancel() {
        accumulator.markFinished()
    }
}
