"""Offline DB gate for lifecycle phase 1 (mirrors lifecycle_fixture.py validate_gate('offline')
except exact_request_* checks, which need the phase-1 payload not retained by the guarded wrapper)."""
import json, subprocess, sys, uuid
from pathlib import Path
REPO = Path.cwd()  # run from repo root
meta = json.loads((REPO / ".build/web-lifecycle-20261113" / f"{sys.argv[1]}-ownership.json").read_text())
sid = str(uuid.UUID(meta["session"]))
q = f"""SELECT json_build_object(
'lifecycle',lifecycle,'version',version,
'players_present',(SELECT count(*) FROM session_players WHERE session_id='{sid}' AND attendance_status='present'),
'revision_count',(SELECT count(*) FROM charge_revisions WHERE session_id='{sid}' AND status='active'),
'charge_count',(SELECT count(*) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'charge_total',(SELECT coalesce(sum(amount_due_vnd),0) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'completed_audits',(SELECT count(*) FROM audit_events WHERE session_id='{sid}' AND action='SESSION_COMPLETED'),
'complete_operations',(SELECT count(*) FROM operation_requests WHERE operation='complete_session' AND request_id IN (SELECT request_id FROM audit_events WHERE session_id='{sid}')),
'charges',(SELECT json_agg(amount_due_vnd ORDER BY amount_due_vnd) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}' AND status='active')),
'payments',(SELECT count(*) FROM payments WHERE session_player_id IN (SELECT id FROM session_players WHERE session_id='{sid}')),
'billing_current',EXISTS(SELECT 1 FROM charge_revisions WHERE session_id='{sid}' AND status='active' AND source_version=sessions.billing_input_version)
) FROM sessions WHERE id='{sid}';"""
r = subprocess.run(["docker", "exec", "-i", "bh07-android-db", "psql", "-X", "-U", "postgres", "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-t", "-A"], input=q, capture_output=True, text=True, encoding="utf-8")
if r.returncode:
    sys.exit("gate query failed")
g = json.loads(r.stdout.strip())
expect = {"lifecycle": "in_progress", "version": 2, "players_present": 2, "revision_count": 1, "charge_count": 2,
          "charge_total": 200000, "completed_audits": 0, "complete_operations": 0, "charges": [100000, 100000],
          "payments": 0, "billing_current": True}
mism = {k: g.get(k) for k in expect if g.get(k) != expect[k]}
out = {"label": sys.argv[1], "gate": "PASS" if not mism else "FAIL", "observed": g, "mismatches": mism,
       "omitted": ["exact_request_operations", "exact_request_audits (payload not retained by guarded wrapper)"]}
Path(sys.argv[2]).write_text(json.dumps(out, indent=2), encoding="utf-8")
print(json.dumps(out))
