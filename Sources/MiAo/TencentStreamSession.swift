import Foundation
import Darwin

// Opt-in transport only. Submission remains owned by SpeechJobQueue.
final class TencentStreamSession: @unchecked Sendable {
    static var enabled: Bool { ProcessInfo.processInfo.environment["MI_AO_TENCENT_STREAM_ENABLED"] == "1" }
    private let queue = DispatchQueue(label: "com.fanx.miao.tencent-stream")
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private let process = Process()
    private let input = Pipe()
    private var output: FileHandle?
    private var directory: URL?
    private var failure: String?
    private var result: String?
    private var finished = false
    private var count = 0

    init() {
        do {
            let env = ProcessInfo.processInfo.environment
            guard let python = env["MI_AO_STREAM_PYTHON"], let script = env["MI_AO_STREAM_SCRIPT"],
                  let account = env["MI_AO_STREAM_ACCOUNT"] else {
                throw BridgeError.transcription("流式测试入口配置不完整")
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("miao-stream-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            directory = dir
            let path = dir.appendingPathComponent("result.json")
            guard FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw BridgeError.transcription("无法创建流式结果文件")
            }
            output = try FileHandle(forWritingTo: path)
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [script, "--account", account]
            if let dns = env["MI_AO_STREAM_DIRECT_DNS"], let gateway = env["MI_AO_STREAM_DIRECT_GATEWAY"] {
                process.arguments! += ["--direct-dns", dns, "--direct-gateway", gateway]
            }
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw BridgeError.transcription("无法保护流式音频管道")
            }
            try process.run()
            try input.fileHandleForReading.close()
            // A bounded watchdog also interrupts a blocked pipe writer.
            DispatchQueue.global().asyncAfter(deadline: .now() + 85) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let complete = self.result != nil || self.failure != nil; self.lock.unlock()
                if !complete { self.cancel("腾讯流式会话超时") }
            }
        } catch { failure = "腾讯流式启动失败：\(error.localizedDescription)" }
    }

    func append(_ samples: [Int16], sampleRate: Int, gainDB: Double) {
        lock.lock()
        guard !finished, failure == nil else { lock.unlock(); return }
        count += samples.count
        let excessive = count > 960_000
        lock.unlock()
        guard sampleRate == 16_000, !excessive else { cancel("流式测试仅支持 16 kHz、最长 60 秒"); return }
        let prepared = AudioPipeline.prepareForWhisper(samples, sampleRate: sampleRate, gainDB: gainDB)
        let bytes = prepared.withUnsafeBytes { Data($0) }
        queue.async {
            self.lock.lock(); let failed = self.failure != nil; self.lock.unlock()
            guard !failed else { return }
            do { try self.input.fileHandleForWriting.write(contentsOf: bytes) }
            catch { self.cancel("腾讯流式音频传输失败；未重传或发送") }
        }
    }

    func finish() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        queue.async {
            defer { self.done.signal() }
            try? self.input.fileHandleForWriting.close()
            if self.process.isRunning { self.process.waitUntilExit() }
            try? self.output?.close()
            self.lock.lock(); defer { self.lock.unlock() }
            guard self.failure == nil, let dir = self.directory else { return }
            do {
                guard self.process.terminationStatus == 0 else { throw BridgeError.transcription("腾讯流式识别失败；未回退重传") }
                let data = try Data(contentsOf: dir.appendingPathComponent("result.json"))
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = json["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw BridgeError.transcription("腾讯流式最终转写为空")
                }
                self.result = text
            } catch { self.failure = error.localizedDescription }
        }
    }

    func finalText() throws -> String {
        guard done.wait(timeout: .now() + 20) == .success else {
            cancel("松手后等待腾讯最终结果超时")
            throw BridgeError.transcription("腾讯流式最终结果超时；未发送")
        }
        lock.lock(); defer { lock.unlock() }
        if let failure { throw BridgeError.transcription(failure) }
        guard let result else { throw BridgeError.transcription("腾讯流式没有最终结果") }
        return result
    }

    func cancel(_ reason: String = "流式录音已取消") {
        lock.lock(); failure = reason; lock.unlock()
        if process.isRunning { process.terminate() }
    }

    deinit {
        if process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
        try? output?.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}
