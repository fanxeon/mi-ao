# Experimental Tencent streaming ASR (draft)

**跨任务聚焦问题尚未解决。This is not a release-ready change.**

This draft shares an opt-in Tencent realtime transcription experiment while retaining
MiAo's native HID controls, recording queue and final Codex submission guard.
Audio is uploaded while speaking; only a final, nonempty transcript can enter the
existing submission queue after release. No partial transcript is submitted and
failed recordings are not automatically re-uploaded through a fallback engine.

## Current evidence and blocker

On one Apple Silicon Mac with a Xiaomi Remote 2 Pro, Chinese transcription was
confirmed by the tester. Sample release-to-final-local-save latency was ~0.13 s;
successful release-to-Codex-submission samples were ~1.18–1.30 s. These are samples,
not a latency guarantee. Subsequent tests exposed a reproducible blocker:

1. Transcription and submission work in one Codex task.
2. Use the remote to switch to another task, speak and release.
3. Audio and the final transcript are produced, but submission is rejected because
   multiple text-input candidates remain. No text is pasted into the composer.
4. Switching back to the initial task allows submission again.

Manually focusing the failing composer did not resolve this. Bounded pre-paste
focus retries, exact composer-placeholder preference, element deduplication and
hidden/zero-size/out-of-window filtering have **not fixed** the repro. Those are
investigative changes, not a claim of a correct editor-selection algorithm. Error
categories now distinguish ambiguous candidates from focus-setting/verification
failure without dumping window text or accessibility trees. The unique-target
guard remains enabled; do not work around the blocker with `--force-submit`.

Help requested: identify a stable, current-task-specific composer signal across
Codex task switches, and test it against hidden/mounted editors, native text fields,
multiple windows and embedded panels. Avoid heuristics that can paste or submit
into an unrelated field. A robust focus solution and regressions are merge blockers.

## Integration and privacy

- `TencentStreamSession` feeds bounded PCM to a Python helper off the BLE thread.
- `SpeechJobQueue` still saves audio/text, validates whole-recording clipping and
  owns final submission. Whole-recording clipping rejection cannot undo audio
  already uploaded during streaming.
- Current streaming format is 16 kHz mono PCM16, max 60 seconds. Short/cancelled
  recordings, disconnects and non-release shutdown do not submit final text.
- Experimental codec continuity reset, clipping guards, Chinese task-menu aliases
  and broader GATT initialization are included from the tested local baseline.
  The stream reset overlaps existing upstream work and should be reconciled, not
  treated as a new independent fix. Native run-with-mapping.sh is unchanged.
- Default transcription remains unchanged unless explicitly enabled. No setup UI
  or stable installer for this experiment is claimed by this PR.
- Credentials, account IDs, remote UUIDs, personal paths, audio, logs, models and
  compiled applications are deliberately excluded.

## Developer setup (not an end-user installer)

Use Python 3.9+ with `websocket-client==1.8.0` in a fresh venv. Keep the existing
MiAo model/whisper startup prerequisites and native runtime wrapper. Provide local
files owned by the current user with mode 0600:

- `~/.config/mi-ao/tencent.credentials.json`: `secret_id`, `secret_key`.
- A separate account file containing `app_id`.

Use a restricted Tencent subaccount with `asr:RealtimeRecognition` permission.
Temporary-token streaming authentication is not implemented. Do not embed keys
in source, URLs printed to logs, shell history or a pull request. Cloud service
authorization and billing must be arranged independently by the account owner.

Set these environment variables before invoking the **native** runtime wrapper:

- `MI_AO_TENCENT_STREAM_ENABLED=1`
- `MI_AO_STREAM_PYTHON`: absolute path to the venv Python
- `MI_AO_STREAM_SCRIPT`: absolute path to `stream_client.py` in this directory
- `MI_AO_STREAM_ACCOUNT`: absolute path to the private account JSON

For a deliberately configured domestic direct route, optionally set both
`MI_AO_STREAM_DIRECT_DNS` and `MI_AO_STREAM_DIRECT_GATEWAY`. These must be verified
for the target network, never copied from someone else's LAN. The helper resolves
only the Tencent ASR domain, verifies the target uses the specified physical
gateway, and preserves domain-based TLS/SNI/Host/signature checks. It does not
change global DNS, VPN, hosts or router settings; failure does not fall back to a
VPN route. The service's permitted geographic endpoint must be respected.

The helper shares the local per-day 1000-attempt ledger used by the local Tencent
adapter, including failed attempts. This is **not** a free allowance or billing cap.
The optional `--probe` still consumes one local attempt but uploads no audio.

## Validation

```
python -m unittest discover -s experiments/tencent-streaming -v
swift build -c release
```

14 Python protocol/transport/route tests passed with synthetic data and fake cloud
responses. Release build passed locally. A standalone Swift candidate-policy smoke
test covers empty/unique/ambiguous/exact-placeholder cases. The complete Swift
Testing suite was unavailable with the local toolchain; this is not a full-suite
pass. Cross-task submission remains failing; fresh-machine, normal LaunchServices,
reboot, long-session and network-interruption behavior remain unverified.

Protocol reference: https://cloud.tencent.com/document/api/1093/48982
