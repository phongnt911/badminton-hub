import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import uuid
from pathlib import Path

DB_CONTAINER = 'bh07-android-db'
DB_IMAGE = 'postgres:17'
DB_NETWORK = 'bh07-android-network'
SESSION_TITLE = 'BH07 Android V2 lifecycle'
LABEL_RE = re.compile(r'\Aandroid(-r[1-9])?\Z')
RUN_ID_RE = re.compile(r'\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,47}\Z')
SHA12_RE = re.compile(r'\A[0-9a-f]{12}\Z')
OP_NAME_RE = re.compile(r'\A[a-z][a-z0-9_]{0,63}\Z')
UUID_RE = re.compile(r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')


class CollectionError(RuntimeError):
    """Tooling, Docker, SQL transport, lock, or ownership preflight failure (exit 1)."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class OracleError(AssertionError):
    """DB gate count/state mismatch or cleanup verification mismatch (exit 2)."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def _ensure_safe_dir(path: Path) -> None:
    """Create directory safely while rejecting symlinks/reparse points."""
    if path.exists():
        if path.is_symlink() or not path.is_dir():
            raise CollectionError('UNSAFE_DIR_PATH', f'Unsafe output path (not a real directory): {path.name}')
        return
    path.mkdir(parents=True, exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise CollectionError('UNSAFE_DIR_PATH', f'Created unsafe output path: {path.name}')


def _check_safe_leaf(path: Path) -> None:
    if path.exists() and (path.is_symlink() or path.is_dir()):
        raise CollectionError('UNSAFE_LEAF_PATH', f'Unsafe fixture leaf path: {path.name}')


def _set_private_mode(path: Path) -> None:
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def _write_json_atomic(path: Path, value: dict, *, exclusive: bool = False, private: bool = False) -> None:
    _check_safe_leaf(path)
    payload = (json.dumps(value, indent=2) + '\n').encode('utf-8')
    flags = os.O_WRONLY | (os.O_CREAT | os.O_EXCL if exclusive else os.O_CREAT | os.O_TRUNC)
    mode = 0o600 if private else 0o644
    try:
        fd = os.open(str(path), flags, mode)
    except FileExistsError as exc:
        raise CollectionError('OWNERSHIP_FILE_EXISTS', f'Ownership file already exists atomically: {path.name}') from exc
    try:
        with os.fdopen(fd, 'wb') as fh:
            fh.write(payload)
            fh.flush()
            try:
                os.fsync(fh.fileno())
            except OSError:
                pass
    finally:
        if private:
            _set_private_mode(path)


class _LabelFileLock:
    """Exclusive file lock per fixture label so concurrent runs never race on preflight or cleanup."""

    def __init__(self, out_dir: Path, label: str):
        self.lock_path = out_dir / f'{label}.op.lock'
        self.acquired = False

    def __enter__(self):
        _check_safe_leaf(self.lock_path)
        try:
            fd = os.open(str(self.lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError as exc:
            raise CollectionError('FIXTURE_CONCURRENT_LOCK', f'Label lock already held: {self.lock_path.name}') from exc
        with os.fdopen(fd, 'w', encoding='utf-8') as fh:
            fh.write(f'pid={os.getpid()}\n')
            fh.flush()
        self.acquired = True
        return self

    def __exit__(self, exc_type, exc, tb):
        if self.acquired:
            try:
                self.lock_path.unlink(missing_ok=True)
            except OSError:
                pass


def _resolve_docker() -> str:
    docker_exe = shutil.which('docker')
    if not docker_exe:
        raise CollectionError('DOCKER_NOT_FOUND', 'docker executable not found in PATH')
    return docker_exe


def _run_docker_cmd(docker_exe: str, args: list[str], *, fail_code: str, fail_msg: str) -> str:
    try:
        proc = subprocess.run(
            [docker_exe, *args],
            text=True,
            capture_output=True,
            encoding='utf-8',
            timeout=20,
        )
    except subprocess.TimeoutExpired as exc:
        raise CollectionError(fail_code, f'{fail_msg} (timed out)') from exc
    if proc.returncode != 0:
        raise CollectionError(fail_code, fail_msg)
    return proc.stdout.strip()


def _verify_docker_target(docker_exe: str) -> None:
    """Ensure Docker CLI points to local daemon default context and expected local Postgres container."""
    ctx_name = _run_docker_cmd(
        docker_exe, ['context', 'show'], fail_code='DOCKER_CONTEXT_FAILED', fail_msg='Failed to query docker context'
    )
    if ctx_name != 'default':
        raise CollectionError('DOCKER_CONTEXT_NOT_LOCAL', f'Refuse non-default docker context: {ctx_name}')

    ctx_raw = _run_docker_cmd(
        docker_exe,
        ['context', 'inspect', ctx_name],
        fail_code='DOCKER_CONTEXT_FAILED',
        fail_msg='Failed to inspect docker context endpoint',
    )
    try:
        ctx_list = json.loads(ctx_raw)
        host = ctx_list[0]['Endpoints']['docker']['Host']
    except (ValueError, KeyError, IndexError, TypeError) as exc:
        raise CollectionError('DOCKER_CONTEXT_INVALID', 'Invalid docker context inspect payload') from exc
    if not isinstance(host, str) or not (host.startswith('npipe://') or host.startswith('unix://')):
        raise CollectionError('DOCKER_ENDPOINT_NOT_LOCAL', f'Refuse non-local docker host endpoint: {host}')

    insp_raw = _run_docker_cmd(
        docker_exe,
        ['inspect', DB_CONTAINER],
        fail_code='DOCKER_CONTAINER_MISSING',
        fail_msg=f'Required container {DB_CONTAINER} is unavailable',
    )
    try:
        insp_list = json.loads(insp_raw)
        info = insp_list[0]
        running = info['State']['Running'] is True
        image = info['Config']['Image']
        env_list = info['Config'].get('Env') or []
        nets = (info.get('NetworkSettings') or {}).get('Networks') or {}
    except (ValueError, KeyError, IndexError, TypeError) as exc:
        raise CollectionError('DOCKER_CONTAINER_INVALID', 'Invalid docker inspect payload') from exc

    has_pw = any(isinstance(item, str) and item.startswith('POSTGRES_PASSWORD=') for item in env_list)
    if not running or image != DB_IMAGE or DB_NETWORK not in nets or not has_pw:
        raise CollectionError('DOCKER_CONTAINER_MISMATCH', 'Target DB container does not match bh07-android local stack')


def _sql(docker_exe: str, source: str) -> str:
    try:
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
            timeout=30,
        )
    except subprocess.TimeoutExpired as exc:
        raise CollectionError('SQL_TIMEOUT', 'Local fixture SQL timed out') from exc
    if proc.returncode != 0:
        raise CollectionError('SQL_EXEC_FAILED', 'Local fixture SQL failed; inspect bounded diagnostic locally')
    return proc.stdout.strip()


def _sql_json(docker_exe: str, source: str) -> dict:
    raw = _sql(docker_exe, source)
    if not raw:
        raise CollectionError('SQL_EMPTY_JSON', 'Local fixture SQL returned empty JSON')
    try:
        parsed = json.loads(raw)
    except ValueError as exc:
        raise CollectionError('SQL_INVALID_JSON', 'Local fixture SQL returned malformed JSON') from exc
    if not isinstance(parsed, dict):
        raise CollectionError('SQL_NOT_JSON_OBJECT', 'Local fixture SQL did not return a JSON object')
    return parsed


def _is_real_int(val: object) -> bool:
    return isinstance(val, int) and not isinstance(val, bool)


def _sha12(value: str) -> str:
    return hashlib.sha256(value.encode('utf-8')).hexdigest()[:12]


def _oracle_assert(cond: bool, code: str, message: str) -> None:
    if not cond:
        raise OracleError(code, message)


def _session_audit_and_ops_ctes(sid: str) -> str:
    """Composite PK CTE mapping fixture session audits -> operation_requests without bare request_id filters."""
    return f"""WITH session_mapped_audits AS (
  SELECT a.actor_user_id,
         CASE a.action
           WHEN 'START_SESSION' THEN 'start_session'
           WHEN 'ADD_SESSION_PLAYER' THEN 'add_session_player'
           WHEN 'DECIDE_REGISTRATION' THEN 'decide_registration'
           WHEN 'RECORD_ATTENDANCE' THEN 'record_attendance'
           WHEN 'BILLING_FINALIZED' THEN 'finalize_session_charges'
           WHEN 'SESSION_COMPLETED' THEN 'complete_session'
           ELSE NULL
         END AS expected_op,
         a.request_id,
         a.action
  FROM audit_events a
  WHERE a.session_id = '{sid}'
),
session_related_ops AS (
  SELECT o.actor_user_id, o.operation, o.request_id
  FROM operation_requests o
  WHERE EXISTS (
    SELECT 1 FROM session_mapped_audits sma
    WHERE sma.expected_op IS NOT NULL
      AND o.actor_user_id = sma.actor_user_id
      AND o.operation = sma.expected_op
      AND o.request_id = sma.request_id
  )
  OR o.result->>'id' = '{sid}'
  OR o.result->>'session_id' = '{sid}'
  OR o.result->'session'->>'id' = '{sid}'
  OR (
    o.operation = 'complete_session'
    AND o.actor_user_id = (SELECT id FROM auth.users WHERE email='ownera@example.test')
    AND o.payload_hash = md5(jsonb_build_array('{sid}'::uuid, 2::bigint)::text)
  )
)"""


def validate_gate(result: dict, action: str) -> None:
    if action not in ('offline', 'completed'):
        raise CollectionError('INVALID_GATE_ACTION', f'Invalid gate action: {action}')
    _oracle_assert(
        _is_real_int(result.get('players_present')) and result['players_present'] == 2,
        'ORACLE_PLAYERS_PRESENT',
        'players_present must equal 2',
    )
    _oracle_assert(
        _is_real_int(result.get('revision_count')) and result['revision_count'] == 1,
        'ORACLE_REVISION_COUNT',
        'revision_count must equal 1',
    )
    _oracle_assert(
        _is_real_int(result.get('charge_count')) and result['charge_count'] == 2,
        'ORACLE_CHARGE_COUNT',
        'charge_count must equal 2',
    )
    _oracle_assert(
        _is_real_int(result.get('charge_total')) and result['charge_total'] == 200000,
        'ORACLE_CHARGE_TOTAL',
        'charge_total must equal 200000',
    )
    _oracle_assert(
        _is_real_int(result.get('billing_input_version')) and result['billing_input_version'] >= 1,
        'ORACLE_BILLING_INPUT_VERSION',
        'billing_input_version must be >= 1',
    )

    expected_lifecycle = 'in_progress' if action == 'offline' else 'completed'
    expected_version = 2 if action == 'offline' else 3
    expected_done = 0 if action == 'offline' else 1

    _oracle_assert(result.get('lifecycle') == expected_lifecycle, 'ORACLE_LIFECYCLE', 'Unexpected session lifecycle')
    _oracle_assert(_is_real_int(result.get('version')) and result['version'] == expected_version, 'ORACLE_VERSION', 'Unexpected session version')
    _oracle_assert(
        _is_real_int(result.get('completed_audits')) and result['completed_audits'] == expected_done,
        'ORACLE_COMPLETED_AUDITS',
        'completed_audits mismatch',
    )
    _oracle_assert(
        _is_real_int(result.get('complete_operations')) and result['complete_operations'] == expected_done,
        'ORACLE_COMPLETE_OPERATIONS',
        'complete_operations mismatch',
    )
    _oracle_assert(
        _is_real_int(result.get('owner_request_matched_pairs')) and result['owner_request_matched_pairs'] == expected_done,
        'ORACLE_MATCHED_PAIRS',
        'owner_request_matched_pairs mismatch',
    )
    _oracle_assert(
        _is_real_int(result.get('unmapped_session_audits')) and result['unmapped_session_audits'] == 0,
        'ORACLE_UNMAPPED_AUDITS',
        'Unexpected unmapped audit event found for session',
    )
    _oracle_assert(
        _is_real_int(result.get('total_session_audits'))
        and _is_real_int(result.get('total_session_operations'))
        and _is_real_int(result.get('matched_session_op_audit_pairs'))
        and result['total_session_audits'] == result['total_session_operations']
        and result['total_session_audits'] == result['matched_session_op_audit_pairs'],
        'ORACLE_SESSION_OP_AUDIT_INTEGRITY',
        'Total session audits and composite operation pairs must match 1-to-1 with no extra operations',
    )
    _oracle_assert(result.get('charges') == [100000, 100000], 'ORACLE_CHARGES', 'Unexpected charge split')
    _oracle_assert(_is_real_int(result.get('payments')) and result['payments'] == 0, 'ORACLE_PAYMENTS', 'payments must be 0')
    _oracle_assert(result.get('billing_current') is True, 'ORACLE_BILLING_CURRENT', 'billing_current must be true')


def _parse_args(argv: list[str]) -> tuple[str, str, str | None, str | None]:
    if len(argv) < 3:
        raise CollectionError('INVALID_ARGS', 'Usage: android_lifecycle_fixture.py <seed|offline|completed|cleanup> <label> [--run-id ID] [--expected-session-sha12 SHA12]')
    action, label = argv[1], argv[2]
    if action not in ('seed', 'offline', 'completed', 'cleanup'):
        raise CollectionError('INVALID_ACTION', 'Invalid action')
    if not LABEL_RE.fullmatch(label):
        raise CollectionError('INVALID_LABEL', 'Invalid owned label')

    run_id = None
    expected_sha12 = None
    idx = 3
    while idx < len(argv):
        flag = argv[idx]
        if flag == '--run-id' and idx + 1 < len(argv):
            run_id = argv[idx + 1]
            if not RUN_ID_RE.fullmatch(run_id) or UUID_RE.search(run_id):
                raise CollectionError('INVALID_RUN_ID', 'Invalid run_id format')
            idx += 2
        elif flag == '--expected-session-sha12' and idx + 1 < len(argv):
            expected_sha12 = argv[idx + 1]
            if not SHA12_RE.fullmatch(expected_sha12):
                raise CollectionError('INVALID_SESSION_SHA12', 'Invalid expected_session_sha12 format')
            idx += 2
        else:
            raise CollectionError('INVALID_ARGS', f'Unexpected argument: {flag}')
    return action, label, run_id, expected_sha12


def _run_fixture(argv: list[str]) -> int:
    action, label, req_run_id, expected_sha12 = _parse_args(argv)

    root = Path.cwd()
    build_dir = root / '.build'
    _ensure_safe_dir(build_dir)
    out_dir = build_dir / 'bh07-android-lifecycle'
    _ensure_safe_dir(out_dir)

    docker_exe = _resolve_docker()
    _verify_docker_target(docker_exe)
    meta_path = out_dir / f'{label}-ownership.json'

    with _LabelFileLock(out_dir, label):
        if action == 'seed':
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
                    raise CollectionError('PREFLIGHT_STALE_OUTPUT', f'Refuse label reuse with pre-existing output: {candidate.name}')

            run_id = req_run_id or f'fx-{secrets.token_hex(6)}'
            ids = {k: str(uuid.uuid4()) for k in ['session', 'member', 'guest', 'expense', 'marker']}
            sid = ids['session']
            mid = ids['member']
            gid = ids['guest']
            eid = ids['expense']
            marker = ids['marker']
            sid_sha12 = _sha12(sid)

            if sid in SESSION_TITLE or marker in SESSION_TITLE:
                raise CollectionError('TITLE_LEAK', 'Session title must never contain fixture UUID')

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
            if collision.get('count') != 0 or collision.get('title_count') != 0:
                raise CollectionError('PREFLIGHT_DB_COLLISION', 'Collision; no writes and no cleanup authorized')

            meta_record = {
                **ids,
                'run_id': run_id,
                'session_sha12': sid_sha12,
                'preflight_collision_count': 0,
                'title_collision_count': 0,
                'sql_attempted': True,
                'created': False,
                'read_back_ok': False,
                'cleaned_up': False,
                'scrubbed_after_cleanup': False,
            }
            _write_json_atomic(meta_path, meta_record, exclusive=True, private=True)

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
            _oracle_assert(
                read_back
                == {
                    'owned': True,
                    'lifecycle': 'published',
                    'version': 1,
                    'players': 2,
                    'expense': 200000,
                },
                'ORACLE_SEED_READBACK',
                'Seed read-back state mismatch',
            )

            meta_record['created'] = True
            meta_record['read_back_ok'] = True
            _write_json_atomic(meta_path, meta_record, exclusive=False, private=True)

            redacted_seed = {
                **read_back,
                'run_id': run_id,
                'title': SESSION_TITLE,
                'session_sha12': sid_sha12,
                'ownership_pre_journaled': True,
            }
            _write_json_atomic(out_dir / f'{label}-seed.json', redacted_seed)
            print(
                json.dumps(
                    {
                        'status': 'PASS',
                        'label': label,
                        'seed': 'PASS',
                        'run_id': run_id,
                        'title': SESSION_TITLE,
                        'session_sha12': sid_sha12,
                        'ownership_pre_journaled': True,
                    }
                )
            )
            return 0

        _check_safe_leaf(meta_path)
        if not meta_path.exists():
            raise CollectionError('MISSING_OWNERSHIP_RECEIPT', 'Missing ownership receipt')
        try:
            ids = json.loads(meta_path.read_text(encoding='utf-8'))
        except ValueError as exc:
            raise CollectionError('CORRUPT_OWNERSHIP_RECEIPT', 'Malformed ownership JSON') from exc

        if ids.get('cleaned_up') is True or ids.get('scrubbed_after_cleanup') is True:
            raise CollectionError('OWNERSHIP_ALREADY_CLEANED', 'Ownership receipt has already been cleaned and scrubbed')

        try:
            sid = str(uuid.UUID(ids['session']))
            marker = str(uuid.UUID(ids['marker']))
        except (KeyError, ValueError, TypeError) as exc:
            raise CollectionError('CORRUPT_OWNERSHIP_UUIDS', 'Invalid UUID fields in ownership receipt') from exc

        sid_sha12 = _sha12(sid)
        stored_run_id = ids.get('run_id')
        if ids.get('session_sha12') != sid_sha12:
            raise CollectionError('OWNERSHIP_SHA12_MISMATCH', 'Ownership receipt session_sha12 mismatch')
        if expected_sha12 is not None and sid_sha12 != expected_sha12:
            raise CollectionError('EXPECTED_SHA12_MISMATCH', 'Caller expected_session_sha12 does not match ownership receipt')
        if req_run_id is not None and stored_run_id != req_run_id:
            raise CollectionError('RUN_ID_MISMATCH', 'Caller run_id does not match ownership receipt')

        if action in ('offline', 'completed'):
            if ids.get('created') is not True or ids.get('read_back_ok') is not True or ids.get('preflight_collision_count') != 0:
                raise CollectionError('OWNERSHIP_NOT_CREATED', 'Ownership receipt is not in created/verified state')

            owned = _sql_json(
                docker_exe,
                (
                    "SELECT json_build_object('count',count(*),"
                    f"'owned',coalesce(bool_and(description='{marker}'),false)) "
                    f"FROM sessions WHERE id='{sid}';"
                ),
            )
            _oracle_assert(owned == {'count': 1, 'owned': True}, 'ORACLE_OWNERSHIP', 'Refuse gate without exact owned fixture row')

            gate = _sql_json(
                docker_exe,
                f"""{_session_audit_and_ops_ctes(sid)}
SELECT json_build_object(
'lifecycle', lifecycle,
'version', version,
'billing_input_version', billing_input_version,
'players_present', (SELECT count(*) FROM session_players WHERE session_id='{sid}' AND attendance_status='present'),
'revision_count', (SELECT count(*) FROM charge_revisions WHERE session_id='{sid}' AND status='active'),
'charge_count', (SELECT count(*) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'charge_total', (SELECT coalesce(sum(amount_due_vnd),0) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}')),
'completed_audits', (SELECT count(*) FROM session_mapped_audits WHERE action='SESSION_COMPLETED'),
'complete_operations', (SELECT count(*) FROM session_related_ops WHERE operation='complete_session'),
'owner_request_matched_pairs', (
  SELECT count(*) FROM operation_requests o
  JOIN audit_events a
    ON a.actor_user_id = o.actor_user_id
   AND a.request_id = o.request_id
   AND a.session_id = '{sid}'
   AND a.action = 'SESSION_COMPLETED'
  WHERE o.operation = 'complete_session'
    AND o.actor_user_id = (SELECT id FROM auth.users WHERE email='ownera@example.test')
    AND o.payload_hash = md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text)
),
'total_session_audits', (SELECT count(*) FROM session_mapped_audits),
'matched_session_op_audit_pairs', (
  SELECT count(*) FROM session_mapped_audits sma
  JOIN operation_requests o
    ON o.actor_user_id = sma.actor_user_id
   AND o.operation = sma.expected_op
   AND o.request_id = sma.request_id
  WHERE sma.expected_op IS NOT NULL
),
'total_session_operations', (SELECT count(*) FROM session_related_ops),
'unmapped_session_audits', (SELECT count(*) FROM session_mapped_audits WHERE expected_op IS NULL),
'charges', (SELECT coalesce(json_agg(amount_due_vnd ORDER BY amount_due_vnd), '[]'::json) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}' AND status='active')),
'payments', (SELECT count(*) FROM payments WHERE session_player_id IN (SELECT id FROM session_players WHERE session_id='{sid}')),
'billing_current', EXISTS(SELECT 1 FROM charge_revisions WHERE session_id='{sid}' AND status='active' AND source_version=sessions.billing_input_version)
) FROM sessions WHERE id='{sid}' AND description='{marker}';""",
            )
            _write_json_atomic(out_dir / f'{label}-{action}-db.json', gate)
            validate_gate(gate, action)
            out_payload = {
                'status': 'PASS',
                'label': label,
                'stage': action,
                'db_gate': 'PASS',
                'run_id': stored_run_id,
                'session_sha12': sid_sha12,
                **gate,
            }
            if action == 'completed':
                out_payload['request_id_continuity'] = 'not_observed_ui_only'
                out_payload['payload_continuity'] = 'not_observed_ui_only'
            print(json.dumps(out_payload))
            return 0

        # action == 'cleanup'
        if ids.get('preflight_collision_count') != 0:
            raise CollectionError('PREFLIGHT_COLLISION_NOT_ZERO', 'Collision preflight was not zero')
        if ids.get('created') is not True and ids.get('sql_attempted') is not True:
            raise CollectionError('CLEANUP_NOT_AUTHORIZED', 'Ownership receipt has neither created nor sql_attempted marker')

        owned = _sql_json(
            docker_exe,
            (
                "SELECT json_build_object('count',count(*),"
                f"'owned',coalesce(bool_and(description='{marker}'),false)) "
                f"FROM sessions WHERE id='{sid}';"
            ),
        )
        owned_count = owned.get('count')
        if not _is_real_int(owned_count):
            raise CollectionError('SQL_INVALID_OWNED_COUNT', 'Invalid owned count returned')
        if owned_count > 0:
            _oracle_assert(owned == {'count': 1, 'owned': True}, 'ORACLE_UNOWNED_ROW', 'Refuse cleanup without exact owned fixture row')

        captured = _sql_json(
            docker_exe,
            f"""{_session_audit_and_ops_ctes(sid)}
SELECT json_build_object(
  'targets',
  coalesce((SELECT json_agg(json_build_object('actor_user_id', actor_user_id::text, 'operation', operation, 'request_id', request_id::text)) FROM session_related_ops), '[]'::json)
);
""",
        )
        raw_targets = captured.get('targets') if isinstance(captured.get('targets'), list) else []
        target_tuples: list[tuple[str, str, str]] = []
        for item in raw_targets:
            if not isinstance(item, dict):
                continue
            act = str(uuid.UUID(item['actor_user_id']))
            op = str(item['operation'])
            req = str(uuid.UUID(item['request_id']))
            if not OP_NAME_RE.fullmatch(op):
                raise CollectionError('INVALID_CAPTURED_OP', 'Invalid captured operation name')
            target_tuples.append((act, op, req))

        if owned_count == 1 or len(target_tuples) > 0:
            _sql(
                docker_exe,
                f"""BEGIN;
DO $$
BEGIN
  IF EXISTS(SELECT 1 FROM sessions WHERE id='{sid}' AND coalesce(description,'') <> '{marker}') THEN
    RAISE EXCEPTION 'ownership mismatch';
  END IF;
  PERFORM id FROM sessions WHERE id='{sid}' AND description='{marker}' FOR UPDATE;
END $$;
{_session_audit_and_ops_ctes(sid)}
DELETE FROM operation_requests o
USING session_related_ops s
WHERE o.actor_user_id = s.actor_user_id
  AND o.operation = s.operation
  AND o.request_id = s.request_id;
DELETE FROM audit_events WHERE session_id='{sid}';
DELETE FROM sessions WHERE id='{sid}' AND description='{marker}';
COMMIT;""",
            )

        if target_tuples:
            values_sql = ', '.join(f"('{a}'::uuid, '{o}', '{r}'::uuid)" for a, o, r in target_tuples)
            captured_ops_clause = f" OR (actor_user_id, operation, request_id) IN ({values_sql})"
        else:
            captured_ops_clause = ''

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
     OR result->>'session_id'='{sid}'
     OR result->'session'->>'id'='{sid}'
     OR (actor_user_id=(SELECT id FROM auth.users WHERE email='ownera@example.test') AND operation='complete_session' AND payload_hash=md5(jsonb_build_array('{sid}'::uuid,2::bigint)::text)){captured_ops_clause}
)
);""",
        )
        _oracle_assert(
            all(_is_real_int(v) and v == 0 for v in remaining.values()),
            'ORACLE_CLEANUP_LEFTOVER',
            'Cleanup verification found remaining fixture rows',
        )

        # AN9: Scrub raw UUIDs and marker from ownership receipt once DB absence is verified.
        scrubbed_meta = {
            'run_id': stored_run_id,
            'session_sha12': sid_sha12,
            'session': None,
            'member': None,
            'guest': None,
            'expense': None,
            'marker': None,
            'created': bool(ids.get('created')),
            'sql_attempted': bool(ids.get('sql_attempted')),
            'cleaned_up': True,
            'verified_absent': True,
            'scrubbed_after_cleanup': True,
        }
        _write_json_atomic(meta_path, scrubbed_meta, exclusive=False, private=True)

        cleanup_receipt = {
            'run_id': stored_run_id,
            'created': bool(ids.get('created')),
            'removed': bool(owned_count == 1),
            'verified_absent': True,
            'scrubbed_ownership': True,
            'session_sha12': sid_sha12,
            'remaining': remaining,
        }
        _write_json_atomic(out_dir / f'{label}-cleanup.json', cleanup_receipt)
        print(
            json.dumps(
                {
                    'status': 'PASS',
                    'label': label,
                    'cleanup': 'PASS',
                    'run_id': stored_run_id,
                    'verified_absent': True,
                    'scrubbed_ownership': True,
                    'session_sha12': sid_sha12,
                }
            )
        )
        return 0


def main(argv: list[str]) -> int:
    try:
        return _run_fixture(argv)
    except OracleError as exc:
        print(json.dumps({'status': 'ERROR', 'error_kind': 'oracle', 'code': exc.code, 'message': str(exc)}))
        return 2
    except CollectionError as exc:
        print(json.dumps({'status': 'ERROR', 'error_kind': 'collection', 'code': exc.code, 'message': str(exc)}))
        return 1
    except Exception:
        print(json.dumps({'status': 'ERROR', 'error_kind': 'collection', 'code': 'UNEXPECTED_FIXTURE_ERROR', 'message': 'Unexpected fixture failure'}))
        return 1


if __name__ == '__main__':
    raise SystemExit(main(sys.argv))
