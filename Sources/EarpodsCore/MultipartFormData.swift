import Foundation

/// 简单的 multipart/form-data 构造器。
public struct MultipartFormData: Sendable {
    public let boundary: String
    private var body = Data()

    public init(boundary: String = "EarpodsVoice-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public mutating func addField(name: String, value: String) {
        body.append(string: "--\(boundary)\r\n")
        body.append(string: "Content-Disposition: form-data; name=\"\(Self.escape(name))\"\r\n\r\n")
        body.append(string: value)
        body.append(string: "\r\n")
    }

    public mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        body.append(string: "--\(boundary)\r\n")
        body.append(string: "Content-Disposition: form-data; name=\"\(Self.escape(name))\"; filename=\"\(Self.escape(filename))\"\r\n")
        body.append(string: "Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.append(string: "\r\n")
    }

    public func finalized() -> Data {
        var result = body
        result.append(string: "--\(boundary)--\r\n")
        return result
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }
}

extension Data {
    mutating func append(string: String) {
        append(contentsOf: Array(string.utf8))
    }
}
