// Copyright (c) 2026 FanXeon@Poemcoder with Codex
import Foundation
import Testing

@testable import MiAo

@Test func residentWhisperDefaultsToEnabled() throws {
    let config = try Configuration.parse(["mi-ao", "run"])
    #expect(config.residentWhisper)
}

@Test func noResidentWhisperFlagDisablesResidentServer() throws {
    let config = try Configuration.parse(["mi-ao", "run", "--no-resident-whisper"])
    #expect(!config.residentWhisper)
}

@Test func residentWhisperFlagReenablesResidentServer() throws {
    let config = try Configuration.parse(["mi-ao", "run", "--no-resident-whisper", "--resident-whisper"])
    #expect(config.residentWhisper)
}

@Test func residentWhisperPreferenceRoundTrips() throws {
    var preferences = AppPreferences()
    #expect(preferences.residentWhisperEnabled)
    #expect(!preferences.runtimeArguments.contains("--no-resident-whisper"))

    preferences.residentWhisperEnabled = false
    #expect(preferences.runtimeArguments.contains("--no-resident-whisper"))

    let encoded = try JSONEncoder().encode(preferences)
    let decoded = try JSONDecoder().decode(AppPreferences.self, from: encoded)
    #expect(!decoded.residentWhisperEnabled)

    // 旧版本偏好文件没有该字段，解码后必须保持默认开启
    let legacy = Data("{\"hasCompletedSetup\":true}".utf8)
    let migrated = try JSONDecoder().decode(AppPreferences.self, from: legacy)
    #expect(migrated.residentWhisperEnabled)
}
