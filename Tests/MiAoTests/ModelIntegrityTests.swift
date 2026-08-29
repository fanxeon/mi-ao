// Copyright (c) 2026 FanXeon@Poemcoder with Codex
import CryptoKit
import Foundation
import Testing

@testable import MiAo

private func modelHash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@Test func modelIntegrityAcceptsOnlyThePinnedBytes() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-model-integrity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let modelURL = root.appendingPathComponent("model.bin")
    let original = Data("known model bytes".utf8)
    try original.write(to: modelURL)
    let verifier = ModelIntegrityVerifier(
        expectedSHA256: modelHash(original),
        minimumByteCount: 0
    )

    #expect(
        verifier.verify(modelPath: modelURL.path)
            == .valid(byteCount: Int64(original.count))
    )

    let tampered = Data("known model byteZ".utf8)
    #expect(tampered.count == original.count)
    try tampered.write(to: modelURL)
    guard case .hashMismatch = verifier.verify(modelPath: modelURL.path) else {
        Issue.record("同尺寸篡改的模型必须被拒绝")
        return
    }
}

@Test func modelIntegrityReportsMissingSmallAndMissingContract() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-model-states-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let modelURL = root.appendingPathComponent("model.bin")
    let verifier = ModelIntegrityVerifier(
        expectedSHA256: String(repeating: "0", count: 64),
        minimumByteCount: 10
    )

    #expect(verifier.verify(modelPath: modelURL.path) == .missing)
    try Data([0, 1, 2]).write(to: modelURL)
    #expect(verifier.verify(modelPath: modelURL.path) == .tooSmall(byteCount: 3))
    #expect(
        ModelIntegrityVerifier(expectedSHA256: nil, minimumByteCount: 0)
            .verify(modelPath: modelURL.path) == .contractMissing
    )
}

@Test func transcriberRejectsTamperedModelBeforeLaunchingWhisper() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-model-runtime-gate-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("fake-whisper")
    let marker = root.appendingPathComponent("launched")
    let modelURL = root.appendingPathComponent("model.bin")
    try "#!/bin/zsh\ntouch \"(marker.path)\"\n".write(
        to: executable,
        atomically: true,
        encoding: .utf8
    )
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755],
        ofItemAtPath: executable.path
    )
    try Data("tampered".utf8).write(to: modelURL)

    var configuration = Configuration()
    configuration.whisperPath = executable.path
    configuration.modelPath = modelURL.path
    do {
        _ = try WhisperTranscriber(
            configuration: configuration,
            modelVerifier: ModelIntegrityVerifier(
                expectedSHA256: modelHash(Data("expected".utf8)),
                minimumByteCount: 0
            )
        )
        Issue.record("篡改模型不应创建转写器")
    } catch let error as BridgeError {
        #expect(error.localizedDescription.contains("完整性校验失败"))
    }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func contractTableParsesLegacyBareHashAndNamedEntries() {
    let legacy = ModelIntegrityVerifier.parseContractTable(
        "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe\n"
    )
    #expect(
        legacy == [
            "ggml-base.bin": "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
        ])

    let multi = ModelIntegrityVerifier.parseContractTable(
        """
        # comment line
        60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe  ggml-base.bin
        394221709CD5AD1F40C46E6031CA61BCE88931E6E088C188294C6D5A55FFA7E2 *ggml-large-v3-turbo-q5_0.bin
        """)
    #expect(multi.count == 2)
    #expect(
        multi["ggml-large-v3-turbo-q5_0.bin"]
            == "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")

    #expect(ModelIntegrityVerifier.parseContractTable("not-a-hash\n").isEmpty)
}

@Test func contractTableVerifierMatchesByFileName() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mi-ao-contract-table-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let baseBytes = Data("base model".utf8)
    let turboBytes = Data("turbo model".utf8)
    let table = [
        "ggml-base.bin": modelHash(baseBytes),
        "ggml-large-v3-turbo-q5_0.bin": modelHash(turboBytes),
    ]
    let verifier = ModelIntegrityVerifier(contractTable: table, minimumByteCount: 0)

    let baseURL = root.appendingPathComponent("ggml-base.bin")
    try baseBytes.write(to: baseURL)
    #expect(
        verifier.verify(modelPath: baseURL.path) == .valid(byteCount: Int64(baseBytes.count)))

    let turboURL = root.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin")
    try turboBytes.write(to: turboURL)
    #expect(
        verifier.verify(modelPath: turboURL.path) == .valid(byteCount: Int64(turboBytes.count)))

    // 契约内名字 + 错误内容 → hashMismatch
    try Data("tampered".utf8).write(to: turboURL)
    guard case .hashMismatch = verifier.verify(modelPath: turboURL.path) else {
        Issue.record("契约内模型的篡改必须报 hashMismatch")
        return
    }

    // 契约外文件名 → unknownModel（即使内容碰巧等于某个已知哈希）
    let rogueURL = root.appendingPathComponent("random-model.bin")
    try baseBytes.write(to: rogueURL)
    #expect(
        verifier.verify(modelPath: rogueURL.path)
            == .unknownModel(fileName: "random-model.bin"))
}
