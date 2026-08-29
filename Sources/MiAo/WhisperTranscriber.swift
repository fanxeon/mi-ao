// Copyright (c) 2026 FanXeon@Poemcoder with Codex
import Foundation

struct WhisperTranscriber {
    static let defaultChinesePrompt = "米遥。Codex。项目。代码。测试。发送。"

    let executableURL: URL
    let modelURL: URL
    let language: String
    let prompt: String?
    let threads = max(1, min(8, ProcessInfo.processInfo.processorCount))
    /// Resident whisper-server; when set and reachable, transcription goes
    /// over HTTP and skips the per-utterance model load. Falls back to the
    /// whisper-cli subprocess path automatically.
    var server: WhisperServerController?
    /// Called when the server path fails and transcription falls back to CLI,
    /// so the degradation is visible in the runtime log instead of silent.
    var onServerFallback: (@Sendable (String) -> Void)?

    init(
        configuration: Configuration,
        modelVerifier: ModelIntegrityVerifier = .production()
    ) throws {
        switch modelVerifier.verify(modelPath: configuration.modelPath) {
        case .valid:
            break
        case .missing:
            throw BridgeError.transcription(
                "Whisper 模型不存在：\(configuration.modelPath)\n请在米遥设置中执行“修复安装”"
            )
        case .tooSmall:
            throw BridgeError.transcription(
                "Whisper 模型不完整：\(configuration.modelPath)\n请在米遥设置中执行“修复安装”"
            )
        case .hashMismatch:
            throw BridgeError.transcription(
                "Whisper 模型完整性校验失败：\(configuration.modelPath)\n已拒绝启动，请执行“修复安装”"
            )
        case .contractMissing:
            throw BridgeError.transcription(
                "当前米遥安装缺少语音模型校验契约，已拒绝启动；请重新安装米遥"
            )
        case .unreadable:
            throw BridgeError.transcription(
                "Whisper 模型无法读取：\(configuration.modelPath)\n请检查权限或执行“修复安装”"
            )
        }
        modelURL = URL(fileURLWithPath: configuration.modelPath)
        language = configuration.language
        prompt =
            configuration.whisperPrompt
            ?? (configuration.language.lowercased().hasPrefix("zh") ? Self.defaultChinesePrompt : nil)

        if let explicit = configuration.whisperPath {
            guard FileManager.default.isExecutableFile(atPath: explicit) else {
                throw BridgeError.transcription("whisper-cli 不可执行：\(explicit)")
            }
            executableURL = URL(fileURLWithPath: explicit)
            return
        }

        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
        ]
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw BridgeError.transcription("找不到 whisper-cli，请先运行 scripts/setup.sh")
        }
        executableURL = URL(fileURLWithPath: path)
    }

    func transcribe(wavURL: URL) throws -> String {
        let outputBase = wavURL.deletingPathExtension().appendingPathExtension("whisper")
        let outputTextURL = URL(fileURLWithPath: outputBase.path + ".txt")
        try? FileManager.default.removeItem(at: outputTextURL)

        if let server {
            do {
                if server.waitUntilReady(timeout: 20) {
                    return try server.transcribe(wavURL: wavURL, language: language, prompt: prompt)
                }
                onServerFallback?("常驻转写服务未就绪（模型仍在加载或已熔断），本次改用 whisper-cli")
            } catch {
                onServerFallback?("常驻转写服务失败：\(error.localizedDescription)；本次改用 whisper-cli")
            }
        }

        let process = Process()
        process.executableURL = executableURL
        var arguments = [
            "-m", modelURL.path,
            "-f", wavURL.path,
            "-l", language,
            "-t", "\(threads)",
            "-otxt",
            "-of", outputBase.path,
            "-np",
        ]
        if let prompt, !prompt.isEmpty {
            arguments.append(contentsOf: ["--prompt", prompt])
        }
        process.arguments = arguments
        let errorPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        if FileManager.default.fileExists(atPath: outputTextURL.path) {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: outputTextURL.path
            )
        }
        guard process.terminationStatus == 0 else {
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let error = String(data: errorData, encoding: .utf8) ?? "unknown whisper error"
            throw BridgeError.transcription("Whisper 转写失败：\(error.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        guard let transcript = try? String(contentsOf: outputTextURL, encoding: .utf8) else {
            throw BridgeError.transcription("Whisper 没有生成 transcript：\(outputTextURL.path)")
        }
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
