# Firefox headed lifecycle two-phase run under occlusion guard — 01/12/2026

**PASS for one full `prepare_offline` → offline DB gate → `retry_online` → completed DB gate run in default headed Firefox, same session, under the native unoccluded/foreground precondition. Not independent browser QA; not full V2 acceptance.** Orchestrator Claude Code ran it. Harness source `2266d52` (AGY two rounds under the new cap, Codex xhigh reviews [R1](firefox_headed_twophase_review_r1_20261201.md)–[R3](firefox_headed_twophase_review_r3_20261201.md), Codex direct fix of TP1/TP2/TP8/TP10, owner chose fix-then-run). Lifecycle driver `scripts/bh07_browser/web_lifecycle_scenario.js` and gate script `web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py` unchanged since 13/11.

## Setup

Same profile build as [phase 1](firefox_lifecycle_p1_runtime_20261201.md) (commit `3cf37d0`, app unchanged vs `7614c6a`, renewed local anon key sha12 `931cd763ebd3`). Served bytes 39/39 per artifact ([served-http-hashes](firefox_lifecycle_2p_20261201_evidence/served-http-hashes.json), `served_mismatch=0` in [run-stdout](firefox_lifecycle_2p_20261201_evidence/run-stdout.txt)). Fresh owned fixture `firefox-r3` seeded by the 13/11 fixture script. Whole sequence in one script, [run_2p_r3.ps1](firefox_lifecycle_2p_20261201_evidence/run_2p_r3.ps1), with fixture cleanup and stack stop in `finally`. The owner left the Windows desktop idle during the run.

## Result

[twophase-receipt](firefox_lifecycle_2p_20261201_evidence/twophase-receipt.json): verdict PASS, exit 0, both phases attempted in the same Playwright session (`same_session_for_phases: true`), not occlusion-invalidated, close exit 0.

| Step | Result |
|---|---|
| Precondition after open | foreground, unoccluded |
| Phase 1 `prepare_offline` | driver PASS; 20 during-run samples, none occluded or non-foreground |
| Offline gate (13/11 `lifecycle_fixture.py offline`) | exit 0; [DB](firefox_lifecycle_2p_20261201_evidence/fixture-offline-db.json): `in_progress`, version 2, 2 present, charges 100 000 + 100 000, billing current, 0 payments, 0 completed audits, 0 audit-reachable complete operations, 0 exact-request operations (request id + Owner actor) and 0 exact-request audits (session + request id + action `SESSION_COMPLETED`) |
| Phase 2 `retry_online` (document-continuity-checked composite of the gate-generated retry driver) | driver PASS; 4 during-run samples, none occluded or non-foreground |
| Completed gate (13/11 `lifecycle_fixture.py completed`) | exit 0; [DB](firefox_lifecycle_2p_20261201_evidence/fixture-completed-db.json): `completed`, version 3, exactly 1 `SESSION_COMPLETED` audit for the session and exact phase-1 request id, and exactly 1 `complete_session` operation for that request id and Owner actor (`complete_operations` counts only request ids reachable through the session's audits; the audit actor was not checked directly — NOT RUN); the script also asserts same `document_time_origin` across phases, identical retry payload and request id, RPC status 200 |

Unlike phase 1 on its own, the full 13/11 gate contract ran, including the exact-request checks. The 13/11 report had Firefox headed lifecycle FAIL at the Account-tab click; this run covers default headed Firefox only, with an unoccluded window.

## Safety and cleanup

Fixture removed and verified absent ([fixture-cleanup](firefox_lifecycle_2p_20261201_evidence/fixture-cleanup.json)). DB fingerprint before/after (sections: public row hashes for 21 tables/94 rows, schema-only dump hash, a fixed set of role attributes, and `public`/`auth` sequences, of which only `auth.refresh_tokens_id_seq` exists): all equal except `auth.refresh_tokens_id_seq` 99→100, consistent with the single Owner login in the driver; Auth rows were not hashed and the delta was not tied to a separate Auth event ([db-receipt](firefox_lifecycle_2p_20261201_evidence/db-receipt.json)). Orchestrator-observed after the script: containers exited, port 8088 free, no Playwright sessions, 0 ms-playwright Firefox ([cleanup](firefox_lifecycle_2p_20261201_evidence/cleanup.json)). Receipt, gate logs and published stdout were scanned for request id, session id, any UUID, test e-mail and password: none present (the fixture UUID in the script stdout was redacted after review L21; the phase-1 stdout received the same redaction). Gate logs are published as `.txt` because `*.log` is git-ignored. The phase-2 composite driver (it embeds repo test credentials and fixture ids) stays in ignored `.build` and is not published. Local script paths redacted.

## Corrections after review

[Independent review](firefox_lifecycle_2p_runtime_review_20261201.md) L21 (P1: fixture UUID in published stdout) and L22–L24 (P2: query scope, fingerprint scope, ignored gate logs) addressed in evidence and wording above. The phase-1 stdout was already pushed with its (deleted, local) fixture UUID; the file is now redacted but the earlier version remains in git history. Results unchanged.

## Limits

One run, one machine/monitor, owner-idle desktop; precondition mode only (pref_off not run). Harness residual TP1 is a documented limit: if the document changed during the confirm click, a POST could reach the owned fixture before the end-of-driver oracle reports FAIL; the verdict cannot be PASS in that case. Clipboard, Safari/native, mobile, staging/production unchanged NOT RUN. Historical 13/11 and 17/11 results unchanged. Full V2/V2b/BH-07/V8 remains unaccepted; no main merge/deploy/pilot/BH-08, no owner risk acceptance.
