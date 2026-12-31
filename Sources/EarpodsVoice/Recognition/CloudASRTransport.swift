import AVFoundation
import EarpodsCore
import Foundation

/// 云端凭证集合（从钥匙串读取后传入识别会话）
struct CloudASRCredentials: Sendable {
    var apiKey: String = ""
    var tencentSecretID: String = ""
    var tencentSecretKey: String = ""
}

/// 线程安全的 PCM 字节累积器（供所有一次识别与 HTTP SSE 流式会话共享）
final class PCMAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func append(_ chunk: Data) {
        lock.lock()
        if !finished {
            data.append(chunk)
        }
        lock.unlock()
    }

    func markFinished() {
        var toResume: [CheckedContinuation<Void, Never>] = []
        lock.lock()
        if !finished {
            finished = true
            toResume = waiters
            waiters.removeAll()
        }
        lock.unlock()
        for w in toResume { w.resume() }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished {
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// 按固定帧大小（例如 40ms = 1280B 或 100ms = 3200B）对实时 PCM 流切块的异步管道
final class PCMChunkPipe: @unchecked Sendable {
    private let chunkBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private let continuation: AsyncStream<Data>.Continuation
    let stream: AsyncStream<Data>

    init(chunkBytes: Int) {
        self.chunkBytes = max(320, chunkBytes)
        var cont: AsyncStream<Data>.Continuation!
        self.stream = AsyncStream<Data> { c in cont = c }
        self.continuation = cont
    }

    func push(_ bytes: Data) {
        var chunks: [Data] = []
        lock.lock()
        buffer.append(bytes)
        while buffer.count >= chunkBytes {
            let head = Data(buffer.prefix(chunkBytes))
            buffer.removeFirst(chunkBytes)
            chunks.append(head)
        }
        lock.unlock()

        for c in chunks {
            continuation.yield(c)
        }
    }

    func finish() {
        var tail: Data?
        lock.lock()
        if !buffer.isEmpty {
            tail = buffer
            buffer.removeAll()
        }
        lock.unlock()

        if let tail {
            continuation.yield(tail)
        }
        continuation.finish()
    }
}

/// 轻量级 `URLSessionWebSocketTask` 异步包装，支持等待握手成功后再收发帧。
final class WebSocketConnection: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var isOpened = false
    private var isClosed = false

    func connect(request: URLRequest) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval
        let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let wsTask = sess.webSocketTask(with: request)
        self.session = sess
        self.task = wsTask

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.openContinuation = cont
            lock.unlock()
            wsTask.resume()
        }
    }

    func sendText(_ text: String) async throws {
        guard let task else { return }
        try await task.send(.string(text))
    }

    func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await sendText(String(decoding: data, as: UTF8.self))
    }

    func sendBinary(_ data: Data) async throws {
        guard let task else { return }
        try await task.send(.data(data))
    }

    func receiveData() async throws -> Data {
        guard let task else {
            throw URLError(.networkConnectionLost)
        }
        let msg = try await task.receive()
        switch msg {
        case .string(let s):
            return Data(s.utf8)
        case .data(let d):
            return d
        @unknown default:
            return Data()
        }
    }

    func close() {
        lock.lock()
        let alreadyClosed = isClosed
        isClosed = true
        let pending = openContinuation
        openContinuation = nil
        lock.unlock()

        pending?.resume(throwing: CancellationError())
        if !alreadyClosed {
            task?.cancel(with: .normalClosure, reason: nil)
            session?.invalidateAndCancel()
        }
        task = nil
        session = nil
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        lock.lock()
        isOpened = true
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        lock.lock()
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
