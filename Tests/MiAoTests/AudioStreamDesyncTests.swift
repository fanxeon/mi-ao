// Copyright (c) 2026 FanXeon@Poemcoder with Codex
import Foundation
import Testing

@testable import MiAo

@Test func beginAudioStreamResetsSaturatedDecoder() throws {
    let handler = ATVVProtocol()
    try handler.acceptCapabilities(
        ATVVCapabilities(version: .v10, codecs: 0x02, interactionModel: 0, frameSize: 128)
    )

    // Simulate the end of a previous session: the decoder is left in a
    // saturated state (max predictor, max step index).
    handler.applyAudioSync(codec: .adpcm16k, sequence: 41, predictor: 32_767, stepIndex: 88)
    let frame = Data(repeating: 0x00, count: 100)

    // Without a stream-start reset, the stale saturated state turns a silent
    // frame into pinned full-scale output — the garbage Whisper hallucinates on.
    let stale = handler.decodeAudio(frame)
    #expect(stale != nil)
    let staleMax = stale?.samples.map { abs(Int($0)) }.max() ?? 0
    #expect(staleMax > 30_000)

    // After beginAudioStream the same frame decodes back to silence.
    handler.beginAudioStream()
    let fresh = handler.decodeAudio(frame)
    #expect(fresh != nil)
    let freshMax = fresh?.samples.map { abs(Int($0)) }.max() ?? .max
    #expect(freshMax < 500)
    #expect(fresh?.sequence == 0)
}

@Test func clippedSampleFractionDistinguishesGarbageFromSpeech() {
    let garbage = [Int16](repeating: Int16.max, count: 8_000)
    #expect(AudioPipeline.clippedSampleFraction(garbage) == 1.0)

    let silence = [Int16](repeating: 0, count: 8_000)
    #expect(AudioPipeline.clippedSampleFraction(silence) == 0)

    // Speech-like signal: loud but only occasionally near full scale.
    var speech = [Int16]()
    for index in 0..<8_000 {
        speech.append(Int16(truncatingIfNeeded: index % 4_000))
    }
    #expect(AudioPipeline.clippedSampleFraction(speech) < 0.05)

    #expect(AudioPipeline.clippedSampleFraction([]) == 0)
}

@Test func speechJobQueueRejectsClippedRecordingBeforeTranscribing() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-clip-guard-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let transcribeCalled = LockFlag()
    let queue = SpeechJobQueue(
        transcribe: { _ in
            transcribeCalled.set()
            return "不应该走到这里"
        },
        submit: { _, _, completion in completion(.success(())) }
    )

    let request = SpeechJobRequest(
        samples: [Int16](repeating: Int16.max, count: 8_000),
        sampleRate: 16_000,
        gainDB: 20,
        outputDirectory: root.path,
        reason: "test",
        submitToCodex: false,
        forceSubmit: false
    )

    let result = await withCheckedContinuation { continuation in
        queue.enqueue(request) { result in continuation.resume(returning: result) }
    }

    guard case .failure(let error) = result else {
        Issue.record("满幅削波的录音必须在转写前被拒绝")
        return
    }
    #expect(error.localizedDescription.contains("削波"))
    #expect(!transcribeCalled.get())
    let wavs = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(wavs.isEmpty)
}

@Test func speechJobQueueAcceptsNormalRecording() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-clip-guard-ok-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let queue = SpeechJobQueue(
        transcribe: { _ in "正常转写" },
        submit: { _, _, completion in completion(.success(())) }
    )
    var speech = [Int16]()
    for index in 0..<8_000 {
        speech.append(Int16(truncatingIfNeeded: index % 4_000))
    }
    let request = SpeechJobRequest(
        samples: speech,
        sampleRate: 16_000,
        gainDB: 20,
        outputDirectory: root.path,
        reason: "test",
        submitToCodex: false,
        forceSubmit: false
    )

    let result = await withCheckedContinuation { continuation in
        queue.enqueue(request) { result in continuation.resume(returning: result) }
    }
    guard case .success(let output) = result else {
        Issue.record("正常语音不应被削波护栏拦截")
        return
    }
    #expect(output.transcript == "正常转写")
}

/// Tiny lock-protected flag usable from @Sendable closures.
private final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
