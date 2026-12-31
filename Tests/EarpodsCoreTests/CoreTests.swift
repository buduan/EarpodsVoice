import Foundation
import Testing
@testable import EarpodsCore

@Suite("MediaKeyCodec")
struct MediaKeyCodecTests {
    @Test func decodePlayDownUp() {
        let down = MediaKeyCodec.decode(data1: (16 << 16) | (0x0A << 8))
        #expect(down == .init(keyCode: 16, isDown: true, isRepeat: false))
        #expect(down?.keyType == .play)
        let up = MediaKeyCodec.decode(data1: (16 << 16) | (0x0B << 8))
        #expect(up == .init(keyCode: 16, isDown: false, isRepeat: false))
    }

    @Test func decodeRepeatFlag() {
        let d = MediaKeyCodec.decode(data1: (0 << 16) | (0x0A << 8) | 1)
        #expect(d?.isRepeat == true)
        #expect(d?.keyType == .soundUp)
    }

    @Test func decodeInvalidState() {
        #expect(MediaKeyCodec.decode(data1: (16 << 16) | (0x05 << 8)) == nil)
    }

    @Test func encodeRoundTrip() {
        for key in MediaKeyCodec.KeyType.allCases {
            for isDown in [true, false] {
                let data1 = MediaKeyCodec.encode(keyCode: key.rawValue, isDown: isDown)
                let decoded = MediaKeyCodec.decode(data1: data1)
                #expect(decoded == .init(keyCode: key.rawValue, isDown: isDown, isRepeat: false))
            }
        }
    }

    @Test func hidUsageMapping() {
        #expect(MediaKeyCodec.isPlayPauseUsage(page: 0x0C, usage: 0xCD))
        #expect(!MediaKeyCodec.isPlayPauseUsage(page: 0x07, usage: 0xCD))
        #expect(MediaKeyCodec.forwardedKeyType(page: 0x0C, usage: 0xE9) == .soundUp)
        #expect(MediaKeyCodec.forwardedKeyType(page: 0x0C, usage: 0xEA) == .soundDown)
        #expect(MediaKeyCodec.forwardedKeyType(page: 0x0C, usage: 0xB5) == .next)
        #expect(MediaKeyCodec.forwardedKeyType(page: 0x0C, usage: 0x01) == nil)
    }
}

@Suite("KeyCombo")
struct KeyComboTests {
    @Test func modifierOnlyFn() {
        let fn = KeyCombo(keyCode: KeyCombo.Key.function)
        #expect(fn.isModifierOnly)
        #expect(fn.flagsWhenPressed & ModifierMask.function != 0)
        #expect(fn.flagsWhenReleased & ModifierMask.function == 0)
        #expect(fn.displayString == "fn")
    }

    @Test func rightOptionCarriesDeviceMask() {
        let ro = KeyCombo(keyCode: KeyCombo.Key.rightOption)
        #expect(ro.flagsWhenPressed & ModifierMask.option != 0)
        #expect(ro.flagsWhenPressed & ModifierMask.deviceRightOption != 0)
        #expect(ro.displayString == L10n("keyCombo.rightOption"))
    }

    @Test func regularCombo() {
        let combo = KeyCombo(keyCode: 49, modifiers: ModifierMask.control | ModifierMask.option)
        #expect(!combo.isModifierOnly)
        #expect(combo.displayString == "⌃⌥Space")
        #expect(combo.flagsWhenPressed == combo.flagsWhenReleased)
    }

    @Test func stripsNonModifierBits() {
        let combo = KeyCombo(keyCode: 0, modifiers: ModifierMask.command | 0x1)
        #expect(combo.modifiers == ModifierMask.command)
    }

    @Test func codableRoundTrip() throws {
        let combo = KeyCombo(keyCode: 96, modifiers: ModifierMask.shift)
        let data = try JSONEncoder().encode(combo)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: data) == combo)
    }
}

@Suite("AppSettings")
struct AppSettingsTests {
    @Test func decodesEmptyJSONWithDefaults() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(s == AppSettings())
    }

    @Test func decodesPartialAndMigratesLegacyCustomAPI() throws {
        let json = #"{"engine":"customAPI","customAPI":{"endpoint":"https://example.com/asr","model":"whisper-large"},"trigger":{"releaseDelayMs":800},"unknown":1}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(s.engine == .cloudASR)
        #expect(s.cloudASR.provider == .whisper)
        #expect(s.cloudASR.mode == .oneShot)
        #expect(s.cloudASR.whisperConfig.oneShotURL == "https://example.com/asr")
        #expect(s.cloudASR.whisperConfig.oneShotModel == "whisper-large")
        #expect(s.trigger.releaseDelayMs == 800)
        #expect(s.trigger.longPressThresholdMs == 350)
    }

    @Test func invalidEnumFallsBack() throws {
        let json = #"{"engine":"nope"}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(s.engine == .system)
    }

    @Test func pressConfigIsClamped() {
        var t = TriggerSettings()
        t.longPressThresholdMs = 10
        t.releaseDelayMs = 99999
        let c = t.pressConfig
        #expect(c.longPressThreshold == 0.15)
        #expect(c.releaseDelay == 3.0)
    }

    @Test func hidProductMatching() {
        var t = TriggerSettings()
        t.hidProductFilter = "EarPods, Headset"
        #expect(t.hidProductMatches("EarPods (USB-C)"))
        #expect(t.hidProductMatches("USB headset"))
        #expect(!t.hidProductMatches("Magic Keyboard"))
        #expect(!t.hidProductMatches(nil))
        t.hidProductFilter = " "
        #expect(!t.hidProductMatches("EarPods"))
    }
}

@Suite("Encoding helpers")
struct EncodingTests {
    @Test func wavHeader() {
        let pcm = Data(repeating: 0, count: 32000) // 1 秒 16k mono
        let wav = WAVEncoder.encode(pcm16: pcm, sampleRate: 16000)
        #expect(wav.count == 44 + 32000)
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
        let sampleRate = wav[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        #expect(UInt32(littleEndian: sampleRate) == 16000)
        #expect(WAVEncoder.duration(ofPCM16Bytes: 32000, sampleRate: 16000) == 1.0)
    }

    @Test func multipartBody() {
        var form = MultipartFormData(boundary: "B")
        form.addField(name: "model", value: "whisper-1")
        form.addFile(name: "file", filename: "a.wav", mimeType: "audio/wav", data: Data("xyz".utf8))
        let body = String(decoding: form.finalized(), as: UTF8.self)
        #expect(form.contentType == "multipart/form-data; boundary=B")
        #expect(body.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n"))
        #expect(body.contains("filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\nxyz\r\n"))
        #expect(body.hasSuffix("--B--\r\n"))
    }

    @Test func extractSimplePath() throws {
        let data = Data(#"{"text":"你好"}"#.utf8)
        #expect(try ResponseTextExtractor.extract(from: data, path: "text") == "你好")
    }

    @Test func extractNestedArrayPath() throws {
        let data = Data(#"{"results":[{"transcript":"hello"}]}"#.utf8)
        #expect(try ResponseTextExtractor.extract(from: data, path: "results.0.transcript") == "hello")
    }

    @Test func extractMissingPathThrows() {
        let data = Data(#"{"a":1}"#.utf8)
        #expect(throws: ResponseTextExtractor.ExtractError.pathNotFound("text")) {
            try ResponseTextExtractor.extract(from: data, path: "text")
        }
    }

    @Test func extractPlainText() throws {
        let data = Data("纯文本结果".utf8)
        #expect(try ResponseTextExtractor.extract(from: data, path: "text") == "纯文本结果")
    }

    @Test func errorMessageParsing() {
        let data = Data(#"{"error":{"message":"Invalid API key"}}"#.utf8)
        #expect(ResponseTextExtractor.errorMessage(from: data) == "Invalid API key")
    }

    @Test func postProcessing() {
        #expect(TextPostProcessor().process("  你好。 \n") == "你好。")
        #expect(TextPostProcessor(trimTrailingPunctuation: true).process("你好。。") == "你好")
        #expect(TextPostProcessor(trimTrailingPunctuation: true).process("Hello.") == "Hello")
    }
}
