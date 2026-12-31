import Foundation
import Testing
@testable import EarpodsCore

@Suite("CloudASR Signer & Protocol Codecs")
struct CloudASRTests {

    @Test func tencentRealtimeWebSocketV2Signing() throws {
        let url = try TencentCloudSigner.buildRealtimeWebSocketURL(
            endpointTemplate: "wss://asr.cloud.tencent.com/asr/v2/{appid}",
            appID: "1300001234",
            secretID: "AKIDtest123",
            secretKey: "SKtest456",
            engineModelType: "Hy-ASR",
            voiceID: "vid0001",
            timestamp: 1_700_000_000,
            nonce: 123456
        )
        let str = url.absoluteString
        #expect(str.hasPrefix("wss://asr.cloud.tencent.com/asr/v2/1300001234?"))
        #expect(str.contains("engine_model_type=Hy-ASR"))
        #expect(str.contains("secretid=AKIDtest123"))
        #expect(str.contains("&signature="))
    }

    @Test func tencentRealtimeWebSocketMissingAppIDThrows() {
        #expect(throws: TencentCloudSigner.SignError.missingAppID) {
            _ = try TencentCloudSigner.buildRealtimeWebSocketURL(
                endpointTemplate: "wss://asr.cloud.tencent.com/asr/v2/{appid}",
                appID: "",
                secretID: "id",
                secretKey: "key",
                engineModelType: "Hy-ASR",
                voiceID: "v1",
                timestamp: 1_700_000_000,
                nonce: 1
            )
        }
    }

    @Test func tencentTC3HeadersGeneration() throws {
        let body = Data(#"{"EngSerViceType":"Hy-ASR","SourceType":1}"#.utf8)
        let headers = try TencentCloudSigner.buildTC3Headers(
            endpoint: "https://asr.tencentcloudapi.com",
            secretID: "AKIDexample",
            secretKey: "SKexample",
            payload: body,
            timestamp: 1_700_000_000
        )
        #expect(headers["X-TC-Action"] == "SentenceRecognition")
        #expect(headers["X-TC-Version"] == "2019-06-14")
        #expect(headers["X-TC-Timestamp"] == "1700000000")
        let auth = headers["Authorization"] ?? ""
        #expect(auth.hasPrefix("TC3-HMAC-SHA256 Credential=AKIDexample/2023-11-14/asr/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature="))
    }

    @Test func hyRealtimeAggregatorMergesMultiUtterances() {
        var agg = ASRProtocolCodec.HyRealtimeAggregator()

        // 握手帧
        let f0 = Data(#"{"code":0,"message":"success","voice_id":"v1"}"#.utf8)
        #expect(agg.ingest(jsonData: f0) == .handshakeOK)

        // 第一句非稳态 -> 稳态
        let f1 = Data(#"{"code":0,"result":{"index":0,"slice_type":1,"voice_text_str":"今天天气"}}"#.utf8)
        #expect(agg.ingest(jsonData: f1) == .partial("今天天气"))

        let f2 = Data(#"{"code":0,"result":{"index":0,"slice_type":2,"voice_text_str":"今天天气真好，"}}"#.utf8)
        #expect(agg.ingest(jsonData: f2) == .partial("今天天气真好，"))

        // 第二句接续
        let f3 = Data(#"{"code":0,"result":{"index":1,"slice_type":1,"voice_text_str":"出去走走"}}"#.utf8)
        #expect(agg.ingest(jsonData: f3) == .partial("今天天气真好，出去走走"))

        // 最终结束帧
        let f4 = Data(#"{"code":0,"final":1,"result":{"index":1,"slice_type":2,"voice_text_str":"出去走走吧。"}}"#.utf8)
        #expect(agg.ingest(jsonData: f4) == .finished("今天天气真好，出去走走吧。"))
    }

    @Test func hyRealtimeAggregatorReportsServerError() {
        var agg = ASRProtocolCodec.HyRealtimeAggregator()
        let errFrame = Data(#"{"code":4002,"message":"鉴权签名错误"}"#.utf8)
        #expect(agg.ingest(jsonData: errFrame) == .serverError(code: 4002, message: "鉴权签名错误"))
    }

    @Test func qwenRealtimeWSAggregatorHandlesTextStashAndCompleted() {
        var agg = ASRProtocolCodec.RealtimeWSAggregator()

        let created = Data(#"{"type":"session.created"}"#.utf8)
        #expect(agg.ingest(jsonData: created) == .sessionReady)

        let p1 = Data(#"{"type":"conversation.item.input_audio_transcription.text","text":"你好","stash":"世界"}"#.utf8)
        #expect(agg.ingest(jsonData: p1) == .partial("你好世界"))

        let c1 = Data(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"你好，世界！"}"#.utf8)
        #expect(agg.ingest(jsonData: c1) == .utteranceCompleted("你好，世界！"))

        let p2 = Data(#"{"type":"conversation.item.input_audio_transcription.text","text":"第二句","stash":""}"#.utf8)
        #expect(agg.ingest(jsonData: p2) == .partial("你好，世界！第二句"))

        let fin = Data(#"{"type":"session.finished"}"#.utf8)
        #expect(agg.ingest(jsonData: fin) == .sessionFinished("你好，世界！第二句"))
    }

    @Test func whisperRealtimeWSAggregatorHandlesDeltas() {
        var agg = ASRProtocolCodec.RealtimeWSAggregator()
        _ = agg.ingest(jsonData: Data(#"{"type":"conversation.item.input_audio_transcription.delta","delta":"Hello "}"#.utf8))
        let r = agg.ingest(jsonData: Data(#"{"type":"conversation.item.input_audio_transcription.delta","delta":"EarPods"}"#.utf8))
        #expect(r == .partial("Hello EarPods"))
        let done = agg.ingest(jsonData: Data(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"Hello EarPods."}"#.utf8))
        #expect(done == .utteranceCompleted("Hello EarPods."))
    }

    @Test func sseAggregatorParsesWhisperAndChatDeltas() throws {
        var whisperSSE = ASRProtocolCodec.SSETranscriptAggregator()
        #expect(try whisperSSE.ingest(line: #"data: {"type":"transcript.text.delta","delta":"流式"}"#) == "流式")
        #expect(try whisperSSE.ingest(line: #"data: {"type":"transcript.text.delta","delta":"转写"}"#) == "流式转写")
        #expect(try whisperSSE.ingest(line: "data: [DONE]") == "流式转写")
        #expect(whisperSSE.isDone)

        var chatSSE = ASRProtocolCodec.SSETranscriptAggregator()
        #expect(try chatSSE.ingest(line: #"data: {"choices":[{"delta":{"content":"千问"}}]}"#) == "千问")
        #expect(try chatSSE.ingest(line: #"data: {"choices":[{"delta":{"content":"语音"}}]}"#) == "千问语音")
    }

    @Test func qwenAndTencentOneShotPayloadAndResponse() throws {
        let wav = WAVEncoder.encode(pcm16: Data(repeating: 0, count: 64), sampleRate: 16_000)
        let qwenReq = try ASRProtocolCodec.buildQwenChatCompletionBody(
            wavData: wav,
            model: "qwen3-asr-flash",
            language: "zh",
            prompt: "专有名词",
            enableITN: true,
            stream: false
        )
        let qwenObj = try JSONSerialization.jsonObject(with: qwenReq) as? [String: Any]
        #expect(qwenObj?["model"] as? String == "qwen3-asr-flash")
        #expect(qwenObj?["stream"] as? Bool == false)

        let chatResp = Data(#"{"choices":[{"message":{"content":"识别出的句子"}}]}"#.utf8)
        #expect(try ASRProtocolCodec.extractChatCompletionText(from: chatResp) == "识别出的句子")

        let tcResp = Data(#"{"Response":{"Result":"混元一句话识别结果","RequestId":"req-1"}}"#.utf8)
        #expect(try ASRProtocolCodec.extractTencentSentenceResult(from: tcResp) == "混元一句话识别结果")
    }

    @Test func providerIndependentURLOverrides() {
        var cloud = CloudASRSettings()
        cloud.provider = .hyASR
        cloud.mode = .streaming
        cloud.activeURL = "wss://my-hy-proxy.example.com/ws"
        cloud.mode = .oneShot
        cloud.activeURL = "https://my-hy-proxy.example.com/v1/asr"

        cloud.provider = .qwenASR
        cloud.mode = .streaming
        #expect(cloud.activeURL == "wss://dashscope.aliyuncs.com/api-ws/v1/realtime")
        cloud.activeURL = "wss://my-qwen.example.com/realtime"

        // 切回 Hy ASR 时自定义地址完好保留
        cloud.provider = .hyASR
        cloud.mode = .streaming
        #expect(cloud.activeURL == "wss://my-hy-proxy.example.com/ws")
        cloud.resetActiveProviderDefaults()
        #expect(cloud.activeURL == "wss://asr.cloud.tencent.com/asr/v2/{appid}")
    }
}
