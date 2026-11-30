# Firefox headed input — controlled occlusion experiment — 30/11/2026

**REPRODUCED under induced occlusion; mechanism supported by pref contrast. Not app/product acceptance; V2 remains open.** Orchestrator (Claude Code) ran all browser work on owner request after the [unoccluded repro](firefox_native_repro_runtime_20261130.md) found 10/10 PASS. Tooling source `32de639` unchanged (Codex [R4](firefox_native_repro_review_r4_20261130.md) Đạt offline). This is not independent browser QA.

## Setup

Same 39 profile artifacts bound to `7614c6a`, verified per artifact on disk and over loopback HTTP before the run ([served-build-hashes](firefox_occlusion_20261130_evidence/served-build-hashes.json), 39/39). Four local containers started from exited. The occluder was a separate disposable borderless TopMost gray WinForms window covering the primary screen. Its WinForms timer closes the window after at most 900 s while the UI loop is responsive. Sub-run A's occluder was stopped by its launch PID before B. See [occluder.ps1](firefox_occlusion_20261130_evidence/occluder.ps1). No change to the probe, runner, observer, app or backend.

## Results

| Sub-run | Occluder | Firefox config | Result |
|---|---|---|---|
| A. runner `-Repeat 3 -Interleaved` (inv `9385d2d1`) | on | default / software baseline ×3 each | **6/6 FAIL** at `account_tab_click` |
| B. runner `-Repeat 1 -Interleaved` (inv `c15fd978`), after occluder stopped | off | default / software baseline ×1 each | **2/2 PASS** |
| C. [pref_experiment.ps1](firefox_occlusion_20261130_evidence/pref_experiment.ps1), fixed order off/on/off/on. Both branches use the same 17/11 source driver `driver-occlusion-off-final.js` (SHA-256 `a1e0bf44…9c28`), copied with only the screenshot prefix renamed (executed-driver hashes in [pref-invocations](firefox_occlusion_20261130_evidence/pref-invocations.json)); config hashes match 17/11 `occlusion-repeats.json` (off `61fc4305…acd2`, on `177d173b…0c50`) | alive before `open` | `window_occlusion_tracking.enabled=false` ×2 | **2/2 PASS** |
| C (same, interleaved) | alive before `open` | `window_occlusion_tracking.enabled=true` ×2 | **2/2 FAIL** at `account_tab_click` |

The six A failures and the two C-on failures share the main fields of the 17/11 stall signature. Each had `ACCOUNT_TAB_CLICK_TIMEOUT` after ~15 s, page `visible` with focus, an enabled in-viewport target with exact `elementFromPoint` hit, RAF `timed_out` after ~5 s, zero trusted pointerup/mouseup/click, and white 6104-byte home/failure screenshots (same size as the 17/11 failures). Two event variants occurred, as on 17/11. Five FAILs had zero trusted pointerdown/mousedown (like 17/11 default/baseline), while A `run-03`, `run-05` and `run-06` recorded one trusted pointerdown and mousedown without up/click (like 17/11 software/bringToFront).

In A, every sample taken during a probe showed Firefox in the foreground and occluded by a higher z-order window. In each C case, a single `after_open` sample before the probe showed Firefox in the foreground with full geometric coverage (window-rect intersection). The C snapshots do not identify the covering window, and coverage during the C probes remains unknown. DOM visibility and foreground status did not reveal the stall. Native occlusion co-occurred with it in A.

The C receipt records `occluder_alive=true` only before each `open`. The script checks the process again in cleanup after the loop and calls `Stop-Process` if it is still alive. The receipt contains no outcome for that branch, so process liveness during the probes or through the end of C is unconfirmed. [Script C](firefox_occlusion_20261130_evidence/pref_experiment.ps1), [receipt C](firefox_occlusion_20261130_evidence/pref-invocations.json)

C-results are classified from the final probe JSON after `### Result` (`ok`, `status`, all step statuses, safety checks); screenshots and hashes are corroboration only ([occl30-*-result.json](firefox_occlusion_20261130_evidence/occl30-prefon-1-result.json)). All cases: zero auth/mutation requests and zero auth storage keys. Order was fixed: A, then B (after the occluder stopped), then C.

## Interpretation

On this machine, A reproduced the 17/11 stall in 6/6 cases with browser-default tracking and occlusion sampled during each probe. B returned 2/2 PASS after the occluder was removed. Across the cases where tracking was not disabled, 8/8 failed, including the two C-on cases whose coverage was sampled only after open. C-off returned 2/2 PASS, and C-on returned 2/2 FAIL. The preference contrast supports Firefox's Windows occlusion tracking as a contributing mechanism in this setup. Rendering/RAF throttling for a covered window is consistent with the observations and with the Mozilla reports cited on 17/11. The probe measures RAF timeouts and leaves Firefox's internal throttling decision unobserved.

**Experiment-script limits:** `pref_experiment.ps1` runs open/observe/probe/close synchronously without per-command deadlines, uses fixed session names, calls `close` even if `open` failed, and ignores the `WaitForExit` result; the pre-check only confirmed no ms-playwright Firefox was running. Post-run state below shows nothing was left behind, but the script is a one-off diagnostic, not reviewed tooling. It is consistent with, but does not prove, that the 17/11 failures were caused by an unobserved covering window at that time; the 17/11 desktop state was not recorded. Small sample sizes (6, 2, 2, 2); single machine/monitor.

**Implication for tooling (proposal, not applied):** headed Firefox lifecycle runs on Windows should either guarantee an unoccluded window (and record native occlusion with the observer as a precondition) or launch with `widget.windows.window_occlusion_tracking.enabled=false` and declare that deviation. Either is a test-harness change, not an app fix; it requires an owner-approved implementation/review round. No lifecycle/offline/retry scenario was rerun.

## Safety and cleanup

Root DB fingerprint before/after identical across all three sub-runs: 21 public tables/94 rows, schema/roles/sequences unchanged, Auth 98→98 ([db-receipt](firefox_occlusion_20261130_evidence/db-receipt.json)). Orchestrator-observed post-run state at 2026-11-30T16:08:28Z ([cleanup](firefox_occlusion_20261130_evidence/cleanup.json)): containers exited as initially, no loopback server, port 8088 free, `playwright-cli list` no browsers, 0 ms-playwright Firefox processes, 0 occluder processes. Raw logs/screenshots retained in ignored `.build/firefox-native-root-20261130/occlusion/`, `.build/bh07-firefox-native-repro/inv-9385d2d1/`, `inv-c15fd978/`, `.build/bh07-firefox-headed-input/occl30-*`.

## Limits

Expired local anon key unchanged ⇒ no-submit UI only; no Guest authorization or lifecycle/offline/retry acceptance. Historical 13/11 and 17/11 FAIL/UNKNOWN records unchanged. Full V2/V2b/BH-07/V8 remains unaccepted; no main merge/deploy/pilot/BH-08, no owner risk acceptance.
