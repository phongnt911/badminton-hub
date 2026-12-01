import hashlib
import json
import re
import shutil
import subprocess
import sys
import uuid
from pathlib import Path

DB_CONTAINER = 'bh07-android-db'
SESSION_TITLE = 'BH07 Android V2 lifecycle'
LABEL_RE = re.compile(r'\Aandroid(-r[1-9])?\Z')


def _ensure_safe_dir(path: Path) -> None:
    """Create directory safely while rejecting symlinks/reparse points."""
    if path.exists():
        if path.is_symlink() or not path.is_dir():
            raise RuntimeError(f'Unsafe output path (not a real directory): {path.name}')
        return
    path.mkdir(parents=True, exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise RuntimeError(f'Created unsafe output path: {path.name}')


def _check_safe_leaf(path: Path) -> None:
    if path.exists() and (path.is_symlink() or path.is_dir()):
        raise RuntimeError(f'Unsafe fixture leaf path: {path.name}')


def _resolve_docker() -> str:
    docker_exe = shutil.which('docker')
    if not docker_exe:
        raise RuntimeError('docker executable not found in PATH')
    return docker_exe


def _sql(docker_exe: str, source: str) -> str:
    proc = subprocess.run(
        [
            docker_exe,
            'exec',
            '-i',
            DB_CONTAINER,
            'psql',
            '-X',
            '-U',
            'postgres',
            '-d',
            'postgres',
            '-v',
            'ON_ERROR_STOP=1',
            '-t',
            '-A',
        ],
        input=source,
        text=True,
        capture_output=True,
        encoding='utf-8',
    )
    if proc.returncode != 0:
        raise RuntimeError('Local fixture SQL failed; inspect bounded diagnostic locally')
    return proc.stdout.strip()


def _sql_json(docker_exe: str, source: str) -> dict:
    raw = _sql(docker_exe, source)
    if not raw:
        raise RuntimeError('Local fixture SQL returned empty JSON')
    parsed = json.loads(raw)
    if not isinstance(parsed, dict):
        raise RuntimeError('Local fixture SQL did not return a JSON object')
    return parsed


def _write_json(path: Path, value: dict) -> None:
    _check_safe_leaf(path)
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8')


def _is_real_int(val: object) -> bool:
    return isinstance(val, int) and not isinstance(val, bool)


def validate_gate(result: dict, action: str) -> None:
    assert action in ('offline', 'completed'), f'Invalid gate action: {action}'
    assert _is_real_int(result.get('players_present')) and result['players_present'] == 2, result
    assert _is_real_int(result.get('revision_count')) and result['revision_count'] == 1, result
    assert _is_real_int(result.get('charge_count')) and result['charge_count'] == 2, result
    assert _is_real_int(result.get('charge_total')) and result['charge_total'] == 200000, result
    assert _is_real_int(result.get('billing_input_version')) and result['billing_input_version'] >= 1, result

    expected_lifecycle = 'in_progress' if action == 'offline' else 'completed'
    expected_version = 2 if action == 'offline' else 3
    expected_done = 0 if action == 'offline' else 1

    assert result.get('lifecycle') == expected_lifecycle, result
    assert _is_real_int(result.get('version')) and result['version'] == expected_version, result
    assert _is_real_int(result.get('completed_audits')) and result['completed_audits'] == expected_done, result
    assert _is_real_int(result.get('complete_operations')) and result['complete_operations'] == expected_done, result
    assert (
        _is_real_int(result.get('owner_request_matched_pairs'))
        and result['owner_request_matched_pairs'] == expected_done
    ), result
    assert result.get('charges') == [100000, 100000], result
    assert _is_real_int(result.get('payments')) and result['payments'] == 0, result
    assert result.get('billing_current') is True, result


def _sha12(value: str) -> str:
    return hashlib.sha256(value.encode('utf-8')).hexdigest()[:12]


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        raise SystemExit('Usage: android_lifecycle_fixture.py <seed|offline|completed|cleanup> <label>')

    action, label = argv[1], argv[2]
    if action not in ('seed', 'offline', 'completed', 'cleanup'):
        raise SystemExit('Invalid action')
    if not LABEL_RE.fullmatch(label):
        raise AssertionError('Invalid owned label')

    root = Path.cwd()
    build_dir = root / '.build'
    _ensure_safe_dir(build_dir)
    out_dir = build_dir / 'bh07-android-lifecycle'
    _ensure_safe_dir(out_dir)

    docker_exe = _resolve_docker()
    meta_path = out_dir / f'{label}-ownership.json'

    if action == 'seed':
        # Preflight: reject any existing ownership receipt or stale outputs for this label.
        stale_candidates = [
            meta_path,
            out_dir / f'{label}-seed.json',
            out_dir / f'{label}-offline-db.json',
            out_dir / f'{label}-completed-db.json',
            out_dir / f'{label}-cleanup.json',
        ]
        for candidate in stale_candidates:
            _check_safe_leaf(candidate)
            if candidate.exists():
                raise AssertionError(f'Refuse label reuse with pre-existing output: {candidate.name}')

        ids = {k: str(uuid.uuid4()) for k in ['session', 'member', 'guest', 'expense', 'marker']}
        sid = ids['session']
        mid = ids['member']
        gid = ids['guest']
        eid = ids['expense']
        marker = ids['marker']

        # Title is intentionally independent and must never contain any fixture UUID/ID.
        assert sid not in SESSION_TITLE and marker not in SESSION_TITLE

        collision = _sql_json(
            docker_exe,
            (
                "SELECT json_build_object("
                f"'count', (SELECT count(*) FROM sessions WHERE id='{sid}')+"
                f"(SELECT count(*) FROM session_players WHERE id IN ('{mid}','{gid}'))+"
                f"(SELECT count(*) FROM session_expenses WHERE id='{eid}'),"
                f"'title_count', (SELECT count(*) FROM sessions WHERE title='{SESSION_TITLE}')"
                ");"
            ),
        )
        assert collision.get('count') == 0 and collision.get('title_count') == 0, (
            'Collision; no writes and no cleanup authorized'
        )

        ids.update({'preflight_collision_count': 0, 'title_collision_count': 0, 'created': False})
        _write_json(meta_path, ids)

        _sql(
            docker_exe,
            f"""BEGIN;
INSERT INTO sessions(id,club_id,host_user_id,venue_id,title,description,starts_at,ends_at,capacity,court_count,visibility,lifecycle,approval_mode,fee_mode,version,billing_input_version)
SELECT '{sid}','aaaaaaaa-1111-4111-8111-111111111111',id,'cccccccc-3333-4333-8333-333333333333','{SESSION_TITLE}','{marker}','2026-10-01 10:00:00+00','2026-10-01 12:00:00+00',8,2,'public','published','auto_confirm','split_actual',1,1 FROM auth.users WHERE email='ownera@example.test';
INSERT INTO session_staff(session_id,user_id,role,status) SELECT '{sid}',id,'cohost','active' FROM auth.users WHERE email='cohosta@example.test';
INSERT INTO session_players(id,session_id,user_id,club_member_id,display_name,registration_status,attendance_status,source,participant_type,fee_exempt,requested_at,confirmed_at,created_by)
SELECT '{mid}','{sid}',id,'a0000004-0000-4000-8000-000000000004','Member A','confirmed','not_checked_in','self','member',false,now(),now(),id FROM auth.users WHERE email='membera@example.test';
INSERT INTO session_players(id,session_id,user_id,display_name,registration_status,attendance_status,source,participant_type,fee_exempt,requested_at,confirmed_at,created_by)
SELECT '{gid}','{sid}',id,'Guest A','confirmed','not_checked_in','self','guest',false,now(),now(),id FROM auth.users WHERE email='guesta@example.test';
INSERT INTO session_expenses(id,session_id,category,title,amount_vnd,status,created_by)
SELECT '{eid}','{sid}','court','V2 Android local court fixture',200000,'posted',id FROM auth.users WHERE email='ownera@example.test';
COMMIT;""",
        )

        read_back = _sql_json(
            docker_exe,
            (
                "SELECT json_build_object("
                f"'owned', description='{marker}',"
                "'lifecycle', lifecycle,"
                "'version', version,"
                f"'players', (SELECT count(*) FROM session_players WHERE session_id='{sid}'),"
                f"'expense', (SELECT sum(amount_vnd) FROM session_expenses WHERE session_id='{sid}')"
                f") FROM sessions WHERE id='{sid}';"
            ),
        )
        assert read_back == {
            'owned': True,
            'lifecycle': 'published',
            'version': 1,
            'players': 2,
            'expense': 200000,
        }, read_back

        ids['created'] = True
        _write_json(meta_path, ids)

        redacted_seed = {
            **read_back,
            'title': SESSION_TITLE,
            'session_sha12': _sha12(sid),
        }
        _write_json(out_dir / f'{label}-seed.json', redacted_seed)
        print(
            json.dumps(
                {
                    'label': label,
                    'seed': 'PASS',
                    'title': SESSION_TITLE,
                    'session_sha12': _sha12(sid),
                }
            )
        )
        return 0

    _check_safe_leaf(meta_path)
    assert meta_path.exists(), 'Missing ownership receipt'
    ids = json.loads(meta_path.read_text(encoding='utf-8'))
    sid = str(uuid.UUID(ids['session']))
    marker = str(uuid.UUID(ids['marker']))

    if action in ('offline', 'completed'):
        assert ids.get('created') is True and ids.get('preflight_collision_count') == 0, (
            'Ownership receipt is not in created state'
        )
        owned = _sql_json(
            docker_exe,
            (
                "SELECT json_build_object('count',count(*),"
                f"'owned',coalesce(bool_and(description='{marker}'),false)) "
                f"FROM sessions WHERE id='{sid}';"
            ),
        )
        assert owned == {'count': 1, 'owned': True}, 'Refuse operations without exact owned fixture row'

        gate = _sql_json(
            docker_exe,
            f"""SELECT json_build_object(
'lifecycle', lifecycle,
'version', version,
'billing_input_version', billing_input_version,
'players_present', (SELECT count(*) FROM session_players WHERE session_id='{sid}' AND attendance_status='present'),
'revision_count', (SELECT count(*) FROM charge_revisions WHERE session_id='{sid}' AND status='active'),
'charge_count', (SELECT count(*) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'charge_total', (SELECT coalesce(sum(amount_due_vnd),0) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'completed_audits', (SELECT count(*) FROM audit_events WHERE session_id='{sid}' AND action='SESSION_COMPLETED'),
'complete_operations', (
  SELECT count(*) FROM operation_requests
  WHERE operation='complete_session'
    AND (
      request_id IN (SELECT request_id FROM audit_events WHERE session_id='{sid}')
      OR result->>'id'='{sid}'
      OR result->'session'->>'id'='{sid}'
      OR payload_hash=md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text)
    )
),
'owner_request_matched_pairs', (
  SELECT count(*) FROM operation_requests o
  JOIN audit_events a
    ON a.request_id = o.request_id
   AND a.session_id = '{sid}'
   AND a.action = 'SESSION_COMPLETED'
   AND a.actor_user_id = o.actor_user_id
  WHERE o.operation = 'complete_session'
    AND o.actor_user_id = (SELECT id FROM auth.users WHERE email='ownera@example.test')
    AND o.payload_hash = md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text)
),
'charges', (SELECT coalesce(json_agg(amount_due_vnd ORDER BY amount_due_vnd), '[]'::json) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}' AND status='active')),
'payments', (SELECT count(*) FROM payments WHERE session_player_id IN (SELECT id FROM session_players WHERE session_id='{sid}')),
'billing_current', EXISTS(SELECT 1 FROM charge_revisions WHERE session_id='{sid}' AND status='active' AND source_version=sessions.billing_input_version)
) FROM sessions WHERE id='{sid}';""",
        )
        _write_json(out_dir / f'{label}-{action}-db.json', gate)
        validate_gate(gate, action)
        print(
            json.dumps(
                {
                    'label': label,
                    'stage': action,
                    'db_gate': 'PASS',
                    'session_sha12': _sha12(sid),
                    **gate,
                }
            )
        )
        return 0

    # action == 'cleanup'
    assert ids.get('preflight_collision_count') == 0, 'Collision preflight was not zero'
    owned = _sql_json(
        docker_exe,
        (
            "SELECT json_build_object('count',count(*),"
            f"'owned',coalesce(bool_and(description='{marker}'),false)) "
            f"FROM sessions WHERE id='{sid}';"
        ),
    )
    if ids.get('created') is True:
        assert owned == {'count': 1, 'owned': True}, 'Refuse cleanup without exact owned fixture row'
        _sql(
            docker_exe,
            f"""BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM sessions WHERE id='{sid}' AND description='{marker}') THEN RAISE EXCEPTION 'ownership mismatch'; END IF; END $$;
DELETE FROM operation_requests
WHERE request_id IN (SELECT request_id FROM audit_events WHERE session_id='{sid}')
   OR result->>'id'='{sid}'
   OR result->'session'->>'id'='{sid}'
   OR (operation='complete_session' AND actor_user_id=(SELECT id FROM auth.users WHERE email='ownera@example.test') AND payload_hash=md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text));
DELETE FROM audit_events WHERE session_id='{sid}';
DELETE FROM sessions WHERE id='{sid}' AND description='{marker}';
COMMIT;""",
        )
    else:
        assert owned['count'] == 0, 'Uncreated ownership receipt must not collide with existing session'

    remaining = _sql_json(
        docker_exe,
        f"""SELECT json_build_object(
'sessions', (SELECT count(*) FROM sessions WHERE id='{sid}'),
'players', (SELECT count(*) FROM session_players WHERE session_id='{sid}'),
'expenses', (SELECT count(*) FROM session_expenses WHERE session_id='{sid}'),
'revisions', (SELECT count(*) FROM charge_revisions WHERE session_id='{sid}'),
'charges', (SELECT count(*) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'audits', (SELECT count(*) FROM audit_events WHERE session_id='{sid}'),
'operations', (
  SELECT count(*) FROM operation_requests
  WHERE result->>'id'='{sid}'
     OR result->'session'->>'id'='{sid}'
     OR (operation='complete_session' AND payload_hash=md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text))
)
);""",
    )
    assert all(v == 0 for v in remaining.values()), remaining

    cleanup_receipt = {
        'created': bool(ids.get('created')),
        'removed': bool(ids.get('created')),
        'verified_absent': True,
        'session_sha12': _sha12(sid),
        'remaining': remaining,
    }
    _write_json(out_dir / f'{label}-cleanup.json', cleanup_receipt)
    print(
        json.dumps(
            {
                'label': label,
                'cleanup': 'PASS',
                'verified_absent': True,
                'session_sha12': _sha12(sid),
            }
        )
    )
    return 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv))
