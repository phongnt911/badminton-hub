# Firefox headed input — native window reproduction (phase 2)

Continuation of [17/11 plan](2026-11-17-bh07-firefox-headed-input.md) and [runtime report](../../reviews/bh07/firefox_headed_input_runtime_20261117.md). Base `a0c9333`. Orchestrator: Claude Code. Coder: AGY `gemini-4-hydrogen-xhigh`, `--print-timeout 0`. Reviewer: Codex CLI (`codex exec`). At most 3 correction rounds; residuals then reported to owner.

**Why:** 17/11 had 3 FAIL (default/baseline, default/bringToFront, software/bringToFront) then 5 PASS, including an occlusion-tracking-enabled control whose home screenshot was white yet later passed. DOM focus/hit tests were identical across PASS/FAIL. Missing evidence: OS-level window state (foreground, minimized, DWM cloaked, on-screen rect, other windows covering it, locked input desktop) at the moment of the Account click.

**Approach:** measure before fixing. Add a read-only native observer and a sequential repro runner that samples it around the existing unchanged probe. Repeat the exact original default/software baseline configs several times. Only if native state separates PASS from FAIL may a lifecycle-tooling correction be proposed.

## AGY phase 1 (tooling only, no browser run)

- `scripts/bh07_browser/firefox_native_window_observer.ps1`: read-only Win32 (user32/dwmapi via Add-Type) snapshot of top-level windows of a given Firefox process tree. Fields: stage enum, ISO time, hwnd count, per window visible/iconic/zoomed/DWM cloaked/rect/monitor intersection/is foreground, count and total intersecting area of visible non-cloaked top-level windows from other processes above it in z-order, input desktop accessible (lock detection), monitor count. **Never record window titles, other processes' names/paths/PIDs or screen pixels.** Single JSON line, bounded counts. Fail closed (`ok:false`, error enum) without throwing raw exceptions.
- `scripts/bh07_browser/firefox_native_repro.ps1`: sequential cases from a fixed allowlist (`default-baseline`, `software-baseline`) × repeat count (1–10). Per case: playwright-cli named session `open about:blank --browser=firefox --headed --config=<fixed config>`, identify the new Firefox PID tree (Playwright ms-playwright firefox executable, started after open), observer samples at `after_open`, then background sampling every 500 ms (hard cap) during `run-code` of the generated driver, `after_probe`, then `close` in `finally`. Writes per-case JSON to `.build/bh07-firefox-native-repro/`. Never kills processes it did not start; guard loopback `http://127.0.0.1:8088`; reuse existing probe unchanged (driver = probe copy with only RENDER_MODE/screenshot path substitutions).
- Offline controls (exact command, no browser): observer self-test mode with injected fake window data covering redaction (no titles), fail-closed, foreground/cloaked/iconic/occluder computation; runner guard rejection (unknown case, repeat bounds, non-loopback). Handoff `docs/reviews/bh07/firefox_native_repro_handoff_20261130.md`, status `Chờ review`, NOT RUN for browser.

## Orchestration

- [x] AGY delivers phase 1; Codex reviews delta (P0/P1/P2), max 3 rounds. R1–R3 Chưa đạt, R4 Đạt offline; NR16 P2 fixed directly by Codex. Source `32de639`, 16/16 controls PASS.
- [x] Orchestrator commits clean source, starts stopped local containers + loopback server for existing 39 profile artifacts (hash re-verified), root DB fingerprint before/after, runs repro (default-baseline ×5, software-baseline ×5 interleaved), restores containers stopped.
- [x] Publish dated evidence report; correlate native state to PASS/FAIL. 10/10 PASS, failure not reproduced, no FAIL to correlate; cause UNKNOWN. [Runtime](../../reviews/bh07/firefox_native_repro_runtime_20261130.md), [review](../../reviews/bh07/firefox_native_repro_runtime_review_20261130.md) Đạt after RR1–RR5 corrections.
- [x] Controlled occlusion experiment (owner approved 30/11): occluded 8/8 FAIL where tracking not disabled, unoccluded 2/2 PASS, occluded + tracking disabled 2/2 PASS. [Report](../../reviews/bh07/firefox_occlusion_runtime_20261130.md), [review](../../reviews/bh07/firefox_occlusion_runtime_review_20261130.md).
- [x] Harness correction (owner approved 30/11): guarded wrapper `56f7f8a`, precondition and pref_off modes; offline controls 23/23.
- [x] Lifecycle phase 1 `prepare_offline` in default headed Firefox under precondition: PASS, offline DB gate PASS ([runtime](../../reviews/bh07/firefox_lifecycle_p1_runtime_20261201.md)).
- [x] Two-phase same-session harness `2266d52` and one full lifecycle/offline/retry run in default headed Firefox: PASS ([runtime](../../reviews/bh07/firefox_lifecycle_2p_runtime_20261201.md)). Machine handoff: [machine_handoff_20261201](../../reviews/bh07/machine_handoff_20261201.md).
- [ ] Repeat on another machine / independent QA; Firefox clipboard; pref_off runtime.

Limits unchanged: expired local anon key (renewal policy-blocked) ⇒ no-submit UI only, no Guest authorization/lifecycle acceptance. No app/backend/schema change, no main merge/deploy/pilot/BH-08, no risk acceptance. Full V2/V2b/BH-07/V8 remains unaccepted.
