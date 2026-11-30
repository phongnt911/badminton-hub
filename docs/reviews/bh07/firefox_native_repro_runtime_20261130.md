# Firefox headed input — native window reproduction runtime — 30/11/2026

**NOT REPRODUCED / cause UNKNOWN; V2 remains open.** Tooling source `32de639` (AGY implementation, three correction rounds, Codex NR16 direct fix; [Phase 1 review R4](firefox_native_repro_review_r4_20261130.md) Đạt offline). Orchestrator (Claude Code) ran the browser experiment; this is not independent browser QA.

## Run

`pwsh -NoProfile -File scripts/bh07_browser/firefox_native_repro.ps1 -Cases default-baseline,software-baseline -Repeat 5 -Interleaved`, invocation `0724c02b`. Probe `firefox_headed_input_probe.js` content unchanged since 17/11 (same Git blob). Its SHA-256 is `fdb794af…64a8` for the CRLF working-tree bytes used here; the 17/11 provenance recorded `e1705bfb…ec36`, the LF Git-blob bytes of the same content. Same 39 profile artifacts bound to `7614c6a`, re-verified by the orchestrator before the run: 39/39 SHA-256 on disk and 39/39 SHA-256 of HTTP response bodies over loopback (aggregate result only; per-artifact HTTP hash table not retained, server log shows HTTP 200 for all 39 paths); no fresh build. Four local containers started from exited state, as on 17/11. Desktop left untouched during the run (owner asked not to place windows over Firefox).

| Case | Runs | Probe | Native state at open / during probe |
|---|---|---|---|
| default-baseline | 5 | 5 PASS | Firefox foreground, no occluding window, 1 shown HWND, input desktop accessible |
| software-baseline | 5 | 5 PASS | same |

Every run: open/run-code/close exit 0, cleanup ok, 3 during-probe samples, 0 incomplete samples, no foreground loss, occlusion, DWM cloak, minimise or zero-visible-HWND observed. Home screenshots rendered the Flutter UI in all ten runs (17/11 failures had white screenshots). Per-run hashes in [runs.json](firefox_native_repro_20261130_evidence/runs.json), summary in [repro-summary.json](firefox_native_repro_20261130_evidence/repro-summary.json).

## Interpretation

The 17/11 failure (default/baseline, default/bringToFront, software/bringToFront) did **not** recur in ten interleaved runs of the default/baseline (previously FAIL) and software/baseline (previously PASS) configurations. Native state is discrete samples, not continuous: one sample after open and three during each probe at the 500 ms interval; every sample showed Firefox foreground and unoccluded, but state between samples is unobserved. The two bringToFront cases that failed on 17/11 were outside this matrix. The result is consistent with the failure needing an environmental condition absent here (for example a covered or background window), but this run contains no failing case, so native state could not be correlated with FAIL. Occlusion is still a hypothesis, not an established cause. bringToFront cases were not repeated. No lifecycle-tooling or app fix is justified by this evidence.

Suggested next step (not run): a controlled negative experiment that deliberately places Firefox behind a disposable local window or in the background during the probe, observed by the same tooling, to test whether occlusion reproduces the stall.

## Safety and cleanup

Root DB fingerprint before/after identical: 21 public tables/94 rows, schema/roles/sequences unchanged, Auth refresh sequence 98→98 ([db-receipt](firefox_native_repro_20261130_evidence/db-receipt.json)). No credentials submitted, no business fixture. Orchestrator-observed post-run state (immediately after cleanup, and re-captured at 2026-11-30T15:54:40Z for the receipt; not independently verified by the reviewer): all sessions closed (`playwright-cli list`: no browsers, 0 ms-playwright Firefox processes), loopback server stopped, port 8088 free, four containers restored to exited ([cleanup](firefox_native_repro_20261130_evidence/cleanup.json), [served build](firefox_native_repro_20261130_evidence/served-build.json)). Raw per-run JSON, logs and screenshots retained in ignored `.build/bh07-firefox-native-repro/inv-0724c02b/`.

## Corrections after review

[Independent runtime review](firefox_native_repro_runtime_review_20261130.md) found RR1–RR5 (all P2, evidence/wording). Orchestrator corrections: RR1 `cleanup.json` now records captured post-run state (containers, server process, port, Playwright inventory, Firefox processes) with capture time; RR2 `served-build.json` states the HTTP check method and that per-artifact HTTP hashes were not retained; RR3 sampling wording and matrix scope above; RR4 probe hash line-ending note above (second correction: LF/CRLF attribution was initially swapped); RR5 `db-receipt.json` adds the fingerprint hash formula and raw-file hashes. Results unchanged.

## Limits

Expired local anon key unchanged (renewal policy-blocked) ⇒ no-submit UI only; no Guest authorization, lifecycle/offline/retry acceptance. Single machine, single monitor, one session. Occlusion geometry is window-rect bounding box. Historical 13/11 and 17/11 FAIL/UNKNOWN unchanged. Full V2/V2b/BH-07/V8 remains unaccepted; no main merge/deploy/pilot/BH-08, no owner risk acceptance.
