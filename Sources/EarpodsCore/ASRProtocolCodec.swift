import Foundation

/// 云端流式 / 一次识别的协议编解码与增量文本聚合器（纯逻辑，可独立单测）。
public enum ASRProtocolCodec {

    // MARK: - 1. 腾讯混元 Hy ASR 3.0 实时 WebSocket 响应聚合器

    /// 腾讯云实时 ASR 按句子 `index` 下发 `slice_type` (0=开始, 1=识别中, 2=稳态结束) 与 `voice_text_str`。
    /// 本聚合器负责将历史已稳态的句子与当前活跃句拼接为完整实时文本。
    public struct HyRealtimeAggregator: Sendable {
        public enum Event: Equatable, Sendable {
            case handshakeOK
            case partial(String)
            case finished(String)
            case serverError(code: Int, message: String)
        }

        private var segments: [Int: String] = [:]
        private var fallbackUnindexed: String = ""

        public init() {}

        public var composedText: String {
            if segments.isEmpty {
                return fallbackUnindexed
            }
            return segments.keys.sorted().compactMap { segments[$0] }.joined()
        }

        public mutating func ingest(jsonData: Data) -> Event? {
            guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                return nil
            }
            let code = (obj["code"] as? Int) ?? 0
            if code != 0 {
                let msg = (obj["message"] as? String) ?? L10n("error.statusCode", ["code": "\(code)"])
                return .serverError(code: code, message: msg)
            }

            if let result = obj["result"] as? [String: Any] {
                let text = (result["voice_text_str"] as? String) ?? ""
                if let idx = result["index"] as? Int {
                    segments[idx] = text
                } else {
                    fallbackUnindexed = text
                }
            } else if let directText = obj["text"] as? String {
                // 兼容自定义代理网关直接推 {"text": "..."}
                fallbackUnindexed = directText
            }

            let isFinal = ((obj["final"] as? Int) == 1) || ((obj["is_final"] as? Bool) == true)
            if isFinal {
                return .finished(composedText)
            }
            if obj["result"] != nil || obj["text"] != nil {
                return .partial(composedText)
            }
            return .handshakeOK
        }
    }

    // MARK: - 2. Qwen ASR / OpenAI Whisper Realtime WebSocket 事件聚合器

    /// 同时兼容阿里云百炼 `qwen3-asr-flash-realtime` 与 OpenAI `/v1/realtime?intent=transcription` 的 JSON 事件流。
    public struct RealtimeWSAggregator: Sendable {
        public enum Event: Equatable, Sendable {
            case sessionReady
            case partial(String)
            case utteranceCompleted(String)
            case sessionFinished(String)
            case serverError(String)
        }

        private var completedUtterances: [String] = []
        /// Qwen Realtime 的 `.text` 事件携带当前句已确认前缀 `text` + 临时尾部 `stash`
        private var currentQwenPrefix: String = ""
        private var currentQwenStash: String = ""
        /// OpenAI Realtime 的 `.delta` 事件以纯增量片段追加
        private var currentDeltaBuffer: String = ""

        public init() {}

        public var composedText: String {
            let committed = completedUtterances.joined()
            let active: String
            if !currentQwenPrefix.isEmpty || !currentQwenStash.isEmpty {
                active = currentQwenPrefix + currentQwenStash
            } else {
                active = currentDeltaBuffer
            }
            return committed + active
        }

        public mutating func ingest(jsonData: Data) -> Event? {
            guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let type = obj["type"] as? String else {
                return nil
            }

            switch type {
            case "session.created", "session.updated", "transcription_session.created", "transcription_session.updated":
                return .sessionReady

            case "error":
                if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                    return .serverError(msg)
                }
                if let msg = obj["message"] as? String {
                    return .serverError(msg)
                }
                return .serverError(L10n("error.realtimeUnknown"))

            case "conversation.item.input_audio_transcription.text":
                // Qwen ASR Realtime 增量事件：{"text": "已稳定前缀", "stash": "临时预测后缀"}
                currentQwenPrefix = (obj["text"] as? String) ?? ""
                currentQwenStash = (obj["stash"] as? String) ?? ""
                return .partial(composedText)

            case "conversation.item.input_audio_transcription.delta", "transcript.text.delta":
                if let delta = obj["delta"] as? String {
                    currentDeltaBuffer += delta
                    return .partial(composedText)
                }
                return nil

            case "conversation.item.input_audio_transcription.completed", "transcript.text.done":
                let finalPiece = (obj["transcript"] as? String)
                    ?? (obj["text"] as? String)
                    ?? (!currentQwenPrefix.isEmpty || !currentQwenStash.isEmpty
                        ? currentQwenPrefix + currentQwenStash
                        : currentDeltaBuffer)
                if !finalPiece.isEmpty {
                    completedUtterances.append(finalPiece)
                }
                currentQwenPrefix = ""
                currentQwenStash = ""
                currentDeltaBuffer = ""
                return .utteranceCompleted(composedText)

            case "session.finished":
                return .sessionFinished(composedText)

            default:
                return nil
            }
        }
    }

    // MARK: - 3. HTTP Server-Sent Events (SSE) 流式响应聚合器

    /// 解析 OpenAI `/v1/audio/transcriptions` (`stream=true`) 或 Chat Completions (`stream=true`) 的 `data: ...` 行。
    public struct SSETranscriptAggregator: Sendable {
        public private(set) var accumulatedText: String = ""
        public private(set) var isDone: Bool = false

        public init() {}

        /// 输入单行文本；当文本发生变化时返回最新完整文本。
        @discardableResult
        public mutating func ingest(line: String) throws -> String? {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { return nil }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                isDone = true
                return accumulatedText
            }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }

            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                throw NSError(domain: "CloudASRSSE", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
            }

            // 1) OpenAI Audio Transcription SSE:
            //    {"type": "transcript.text.delta", "delta": "..."}
            //    {"type": "transcript.text.done", "text": "..."}
            if let type = obj["type"] as? String {
                if type == "transcript.text.delta", let delta = obj["delta"] as? String {
                    accumulatedText += delta
                    return accumulatedText
                }
                if type == "transcript.text.done", let full = obj["text"] as? String {
                    accumulatedText = full
                    isDone = true
                    return accumulatedText
                }
            }

            // 2) OpenAI / Qwen Chat Completions SSE:
            //    {"choices": [{"delta": {"content": "..."}}]}
            if let choices = obj["choices"] as? [[String: Any]],
               let first = choices.first {
                if let delta = first["delta"] as? [String: Any] {
                    if let content = delta["content"] as? String {
                        accumulatedText += content
                        return accumulatedText
                    }
                    if let contentArr = delta["content"] as? [[String: Any]] {
                        let joined = contentArr.compactMap { $0["text"] as? String }.joined()
                        if !joined.isEmpty {
                            accumulatedText += joined
                            return accumulatedText
                        }
                    }
                }
            }

            // 3) 简单 JSON 行：{"text": "..."}
            if let text = obj["text"] as? String {
                accumulatedText = text
                return accumulatedText
            }

            return nil
        }
    }

    // MARK: - 4. 请求体构造辅助

    /// 构造 Qwen ASR (`/compatible-mode/v1/chat/completions`) 的多模态 `input_audio` JSON 请求体
    public static func buildQwenChatCompletionBody(
        wavData: Data,
        model: String,
        language: String,
        prompt: String,
        enableITN: Bool,
        stream: Bool
    ) throws -> Data {
        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        var contentItems: [[String: Any]] = [
            [
                "type": "input_audio",
                "input_audio": [
                    "data": dataURI,
                    "format": "wav",
                ],
            ],
        ]
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPrompt.isEmpty {
            contentItems.append([
                "type": "text",
                "text": cleanPrompt,
            ])
        }

        var asrOptions: [String: Any] = ["enable_itn": enableITN]
        let cleanLang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLang.isEmpty {
            asrOptions["language"] = cleanLang
        }

        let body: [String: Any] = [
            "model": model.isEmpty ? "qwen3-asr-flash" : model,
            "messages": [
                [
                    "role": "user",
                    "content": contentItems,
                ],
            ],
            "stream": stream,
            "asr_options": asrOptions,
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// 构造腾讯云 `SentenceRecognition` 一句话识别 JSON 请求体
    public static func buildTencentSentenceRecognitionBody(
        wavData: Data,
        engineServiceType: String,
        hotwordList: String = ""
    ) throws -> Data {
        var body: [String: Any] = [
            "EngSerViceType": engineServiceType.isEmpty ? "Hy-ASR" : engineServiceType,
            "SourceType": 1,
            "VoiceFormat": "wav",
            "Data": wavData.base64EncodedString(),
            "DataLen": wavData.count,
        ]
        let trimmedPrompt = hotwordList.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            body["HotwordList"] = trimmedPrompt
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// 从 Qwen / OpenAI Chat Completions 同步响应中提取文本
    public static func extractChatCompletionText(from data: Data) throws -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = obj["choices"] as? [[String: Any]],
           let first = choices.first,
           let message = first["message"] as? [String: Any] {
            if let content = message["content"] as? String {
                return content
            }
            if let arr = message["content"] as? [[String: Any]] {
                return arr.compactMap { $0["text"] as? String }.joined()
            }
        }
        return try ResponseTextExtractor.extract(from: data, path: "choices.0.message.content")
    }

    /// 从腾讯云 `SentenceRecognition` 响应中提取 `Response.Result` 或抛出 `Response.Error`
    public static func extractTencentSentenceResult(from data: Data) throws -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resp = obj["Response"] as? [String: Any] else {
            return try ResponseTextExtractor.extract(from: data, path: "text")
        }
        if let err = resp["Error"] as? [String: Any] {
            let code = (err["Code"] as? String) ?? "UnknownError"
            let msg = (err["Message"] as? String) ?? L10n("error.tencentAPI")
            throw NSError(domain: "TencentASR", code: -1, userInfo: [NSLocalizedDescriptionKey: "[\(code)] \(msg)"])
        }
        return (resp["Result"] as? String) ?? ""
    }
}
