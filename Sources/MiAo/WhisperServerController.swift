// Copyright (c) 2026 FanXeon@Poemcoder with Codex
import Darwin
import Foundation

/// Manages a resident whisper-server child process. Keeping the model loaded
/// in memory removes the per-utterance cold start (model load + Metal warmup,
/// several seconds) that the whisper-cli-per-utterance path pays every time.
///
/// Failure policy: after `circuitThreshold` consecutive transcription failures
/// the server is skipped for the rest of the session and callers fall back to
/// whisper-cli, so a wedged server never makes transcription slower than the
/// CLI path it replaces.
final class WhisperServerController: @unchecked Sendable {
    static let defaultPort = 18223
    private static let circuitThreshold = 2

    private let executablePath: String
    private let modelPath: String
    private let threads: Int
    private let port: Int
    private let logFileURL: URL?
    private let log: @Sendable (String) -> Void

    private let stateLock = NSLock()
    private var process: Process?
    private var consecutiveFailures = 0
    private var stopping = false
    private var inFlightTask: URLSessionUploadTask?

    init(
        executablePath: String,
        modelPath: String,
        threads: Int = min(8, ProcessInfo.processInfo.processorCount),
        port: Int = WhisperServerController.defaultPort,
        logFileURL: URL? = nil,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.executablePath = executablePath
        self.modelPath = modelPath
        self.threads = max(1, threads)
        self.port = port
        self.logFileURL = logFileURL
        self.log = log
    }

    private var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return process?.isRunning ?? false
    }

    private var isCircuitOpen: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopping || consecutiveFailures >= Self.circuitThreshold
    }

    func start() throws {
        stop()
        reapOrphanedServer()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = [
            "-m", modelPath,
            "-t", "\(threads)",
            "--host", "127.0.0.1",
            "--port", "\(port)",
        ]
        process.standardOutput = FileHandle.nullDevice
        if let logFileURL {
            try? FileManager.default.createDirectory(
                at: logFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: logFileURL.path) {
                FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
            }
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                process.standardError = handle
            }
        }
        try process.run()
        stateLock.lock()
        self.process = process
        consecutiveFailures = 0
        stopping = false
        stateLock.unlock()
        if let logFileURL {
            log("常驻转写服务启动中（端口 \(port)，日志 \(logFileURL.path)）")
        } else {
            log("常驻转写服务启动中（端口 \(port)）")
        }
    }

    func stop() {
        stateLock.lock()
        stopping = true
        let process = self.process
        let task = inFlightTask
        self.process = nil
        inFlightTask = nil
        stateLock.unlock()
        task?.cancel()
        process?.terminate()
    }

    /// Waits until the server answers HTTP 2xx, meaning the model is loaded.
    /// Returns false immediately when the circuit is open or a shutdown is in
    /// progress, so transcription never stalls behind a wedged server.
    func waitUntilReady(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isCircuitOpen || !isRunning { return false }
            if probeOnce() { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    private func probeOnce() -> Bool {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var answered = false
            func set(_ value: Bool) { lock.lock(); answered = value; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return answered }
        }
        let box = Box()
        var request = URLRequest(url: baseURL)
        request.timeoutInterval = 1
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { _, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            box.set(ok)
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 1.5)
        return box.get()
    }

    func transcribe(wavURL: URL, language: String, prompt: String?) throws -> String {
        guard !isCircuitOpen else {
            throw BridgeError.transcription("常驻转写服务已被连续失败熔断，本会话回退 whisper-cli")
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("inference"))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        let boundary = "MiAoBoundary-\(UUID().uuidString)"
        request.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type"
        )

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.appendString("--\(boundary)\r\n")
            body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.appendString("\(value)\r\n")
        }

        body.appendString("--\(boundary)\r\n")
        body.appendString(
            "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n"
        )
        body.appendString("Content-Type: audio/wav\r\n\r\n")
        body.append(try Data(contentsOf: wavURL))
        body.appendString("\r\n")
        appendField("response_format", "text")
        appendField("language", language)
        if let prompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.appendString("--\(boundary)--\r\n")

        do {
            let (data, response) = try syncUpload(request: request, body: body)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw BridgeError.transcription("常驻转写服务响应异常（HTTP \(code)）")
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw BridgeError.transcription("常驻转写服务返回了无法解析的内容")
            }
            noteSuccess()
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            noteFailure()
            throw error
        }
    }

    private func noteSuccess() {
        stateLock.lock()
        consecutiveFailures = 0
        stateLock.unlock()
    }

    private func noteFailure() {
        stateLock.lock()
        consecutiveFailures += 1
        let failures = consecutiveFailures
        stateLock.unlock()
        if failures >= Self.circuitThreshold {
            log("常驻转写服务连续 \(failures) 次失败，本会话改用 whisper-cli；重启米遥可恢复常驻模式")
        }
    }

    /// Kills a leftover whisper-server still bound to our port from a previous
    /// run that ended abnormally. Verifies the process is actually named
    /// whisper-server before terminating it, so unrelated listeners on the
    /// port are never killed.
    private func reapOrphanedServer() {
        guard
            let lsofOutput = try? Process.runAndCapture(
                "/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
            )
        else { return }
        for line in lsofOutput.split(separator: "\n") {
            guard let pid = Int32(line.trimmingCharacters(in: .whitespaces)) else { continue }
            guard let name = try? Process.runAndCapture("/bin/ps", ["-p", "\(pid)", "-o", "comm="]),
                name.contains("whisper-server")
            else { continue }
            kill(pid, SIGTERM)
        }
    }

    private func syncUpload(request: URLRequest, body: Data) throws -> (Data, URLResponse) {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var result: Result<(Data, URLResponse), Error>?
            func set(_ value: Result<(Data, URLResponse), Error>) {
                lock.lock()
                result = value
                lock.unlock()
            }
            func get() -> Result<(Data, URLResponse), Error>? {
                lock.lock()
                defer { lock.unlock() }
                return result
            }
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.uploadTask(with: request, from: body) { data, response, error in
            if let error {
                box.set(.failure(error))
            } else if let response {
                box.set(.success((data ?? Data(), response)))
            } else {
                box.set(.failure(BridgeError.transcription("常驻转写服务无响应")))
            }
            semaphore.signal()
        }
        stateLock.lock()
        inFlightTask = task
        stateLock.unlock()
        task.resume()
        let waitResult = semaphore.wait(timeout: .now() + request.timeoutInterval + 5)
        stateLock.lock()
        if inFlightTask === task { inFlightTask = nil }
        stateLock.unlock()
        if waitResult == .timedOut {
            task.cancel()
            throw BridgeError.transcription("常驻转写服务请求超时")
        }
        switch box.get() {
        case .success(let value): return value
        case .failure(let error): throw error
        case nil: throw BridgeError.transcription("常驻转写服务没有返回结果")
        }
    }
}

private extension Process {
    static func runAndCapture(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Used only for lsof/ps probes whose output is a few bytes, far below
        // the pipe buffer, so reading to EOF before reaping cannot deadlock.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        append(string.data(using: .utf8)!)
    }
}
