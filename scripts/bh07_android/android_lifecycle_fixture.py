import hashlib
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import uuid
from pathlib import Path

DB_CONTAINER = 'bh07-android-db'
REST_CONTAINER = 'bh07-android-rest'
AUTH_CONTAINER = 'bh07-android-auth'
KONG_CONTAINER = 'bh07-android-kong'
DB_IMAGE = 'postgres:17'
DB_NETWORK = 'bh07-android-network'
KONG_CONFIG = '/home/kong/kong.json'
LOCAL_DOCKER_HOST_RE = re.compile(r'(?:npipe:////\./pipe/[a-zA-Z0-9_.-]+|unix:///(?!/)[^\r\n]+)')
SESSION_TITLE = 'BH07 Android V2 lifecycle'
FIXTURE_SQL_LOCK = "PERFORM pg_advisory_xact_lock(hashtextextended('bh07-android-lifecycle-fixture', 0));"
LABEL_RE = re.compile(r'\Aandroid(-r[1-9][0-9]?)?\Z')
RUN_ID_RE = re.compile(r'\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,47}\Z')
SHA12_RE = re.compile(r'\A[0-9a-f]{12}\Z')
SHA256_RE = re.compile(r'\A[0-9a-f]{64}\Z')
OP_NAME_RE = re.compile(r'\A[a-z][a-z0-9_]{0,63}\Z')
UUID_RE = re.compile(r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
REQUIRED_CLEANUP_KEYS = ('sessions', 'players', 'expenses', 'revisions', 'charges', 'audits', 'operations')
REQUIRED_GATE_INT_KEYS = (
    'version', 'billing_input_version', 'players_present', 'revision_count',
    'charge_count', 'charge_total', 'completed_audits', 'complete_operations',
    'owner_request_matched_pairs', 'total_session_audits', 'matched_session_op_audit_pairs',
    'total_session_operations', 'distinct_mapped_audit_keys', 'orphan_session_operations',
    'unmapped_session_audits', 'payments',
)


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


def _win_current_user_sid() -> str:
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.WinDLL('advapi32', use_last_error=True)
    kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p
    advapi32.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    advapi32.OpenProcessToken.restype = wintypes.BOOL
    advapi32.GetTokenInformation.argtypes = [
        wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD),
    ]
    advapi32.GetTokenInformation.restype = wintypes.BOOL
    advapi32.ConvertSidToStringSidW.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    advapi32.ConvertSidToStringSidW.restype = wintypes.BOOL

    token = wintypes.HANDLE()
    if not advapi32.OpenProcessToken(kernel32.GetCurrentProcess(), 0x0008, ctypes.byref(token)):
        raise CollectionError('PRIVATE_ACL_FAILED', 'OpenProcessToken failed')
    try:
        needed = wintypes.DWORD(0)
        advapi32.GetTokenInformation(token, 1, None, 0, ctypes.byref(needed))
        if needed.value == 0:
            raise CollectionError('PRIVATE_ACL_FAILED', 'GetTokenInformation size query failed')
        buf = ctypes.create_string_buffer(needed.value)
        if not advapi32.GetTokenInformation(token, 1, buf, needed.value, ctypes.byref(needed)):
            raise CollectionError('PRIVATE_ACL_FAILED', 'GetTokenInformation failed')
        sid_ptr = ctypes.c_void_p.from_buffer_copy(buf.raw[:ctypes.sizeof(ctypes.c_void_p)])
        sid_str_ptr = ctypes.c_void_p()
        if not advapi32.ConvertSidToStringSidW(sid_ptr, ctypes.byref(sid_str_ptr)):
            raise CollectionError('PRIVATE_ACL_FAILED', 'ConvertSidToStringSidW failed')
        try:
            return ctypes.wstring_at(sid_str_ptr.value)
        finally:
            if sid_str_ptr.value:
                kernel32.LocalFree(sid_str_ptr)
    finally:
        kernel32.CloseHandle(token)


def _win_read_dacl_sddl(path: Path) -> str:
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.WinDLL('advapi32', use_last_error=True)
    kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p
    advapi32.GetNamedSecurityInfoW.argtypes = [
        wintypes.LPCWSTR, ctypes.c_int, wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p),
    ]
    advapi32.GetNamedSecurityInfoW.restype = wintypes.DWORD
    advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW.argtypes = [
        ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(wintypes.ULONG),
    ]
    advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW.restype = wintypes.BOOL

    p_sd = ctypes.c_void_p()
    err = advapi32.GetNamedSecurityInfoW(str(path), 1, 4, None, None, None, None, ctypes.byref(p_sd))
    if err != 0 or not p_sd.value:
        raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'GetNamedSecurityInfoW failed ({err})')
    try:
        p_sddl = ctypes.c_void_p()
        if not advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW(p_sd, 1, 4, ctypes.byref(p_sddl), None) or not p_sddl.value:
            raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', 'ConvertSecurityDescriptorToStringSecurityDescriptorW failed')
        try:
            return ctypes.wstring_at(p_sddl.value)
        finally:
            kernel32.LocalFree(p_sddl)
    finally:
        kernel32.LocalFree(p_sd)


def _ensure_private_acl(path: Path, *, is_dir: bool) -> None:
    """Enforce and verify owner-only permissions (protected NTFS DACL on Windows, 0700/0600 on POSIX)."""
    if os.name == 'nt':
        user_sid = _win_current_user_sid()
        grant_spec = f'*{user_sid}:(OI)(CI)F' if is_dir else f'*{user_sid}:F'
        icacls_exe = shutil.which('icacls') or 'icacls'
        try:
            proc = subprocess.run(
                [icacls_exe, str(path), '/inheritance:r', '/grant:r', grant_spec],
                capture_output=True,
                text=True,
                encoding='utf-8',
                errors='replace',
                timeout=15,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise CollectionError('PRIVATE_ACL_FAILED', f'Failed running icacls on {path.name}') from exc
        if proc.returncode != 0:
            raise CollectionError('PRIVATE_ACL_FAILED', f'icacls exited {proc.returncode} on {path.name}')
        sddl = _win_read_dacl_sddl(path)
        if not sddl.startswith('D:'):
            raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'Unexpected DACL SDDL header on {path.name}')
        hdr = sddl.split('(', 1)[0]
        if 'P' not in hdr[2:]:
            raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'DACL inheritance is not protected on {path.name}')
        aces = re.findall(r'\(([^()]+)\)', sddl)
        if not aces:
            raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'Empty DACL on {path.name}')
        for ace in aces:
            parts = ace.split(';')
            if len(parts) != 6 or parts[0] != 'A' or parts[5] != user_sid:
                raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'Unexpected ACE trustee on {path.name}')
        return

    mode = 0o700 if is_dir else 0o600
    try:
        os.chmod(path, mode)
        st = os.stat(path)
    except OSError as exc:
        raise CollectionError('PRIVATE_ACL_FAILED', f'Failed setting POSIX mode on {path.name}') from exc
    if stat.S_IMODE(st.st_mode) != mode or (hasattr(os, 'getuid') and st.st_uid != os.getuid()):
        raise CollectionError('PRIVATE_ACL_VERIFY_FAILED', f'POSIX permission verification failed on {path.name}')


def _write_json_atomic(path: Path, value: dict, *, exclusive: bool = False, private: bool = False) -> None:
    _check_safe_leaf(path)
    payload = (json.dumps(value, indent=2) + '\n').encode('utf-8')
    mode = 0o600 if private else 0o644
    if exclusive:
        try:
            fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
        except FileExistsError as exc:
            raise CollectionError('OWNERSHIP_FILE_EXISTS', f'Ownership file already exists atomically: {path.name}') from exc
        with os.fdopen(fd, 'wb') as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        if private:
            _ensure_private_acl(path, is_dir=False)
        return

    tmp_path = path.parent / f'.{path.name}.{secrets.token_hex(6)}.tmp'
    _check_safe_leaf(tmp_path)
    fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        with os.fdopen(fd, 'wb') as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        if private:
            _ensure_private_acl(tmp_path, is_dir=False)
        os.replace(str(tmp_path), str(path))
        if private:
            _ensure_private_acl(path, is_dir=False)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


class _LabelFileLock:
    """OS-backed non-blocking exclusive lock per fixture label that auto-releases if the process is killed."""

    def __init__(self, private_dir: Path, label: str):
        self.lock_path = private_dir / f'{label}.op.lock'
        self._fd: int | None = None

    def __enter__(self):
        _check_safe_leaf(self.lock_path)
        fd = os.open(str(self.lock_path), os.O_CREAT | os.O_RDWR, 0o600)
        try:
            if os.name == 'nt':
                import msvcrt
                os.lseek(fd, 0, os.SEEK_SET)
                if os.fstat(fd).st_size == 0:
                    os.write(fd, b'\x00')
                    os.lseek(fd, 0, os.SEEK_SET)
                msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            os.close(fd)
            raise CollectionError('FIXTURE_CONCURRENT_LOCK', f'Label lock already held: {self.lock_path.name}') from exc
        self._fd = fd
        return self

    def __exit__(self, exc_type, exc, tb):
        if self._fd is not None:
            fd = self._fd
            self._fd = None
            try:
                if os.name == 'nt':
                    import msvcrt
                    os.lseek(fd, 0, os.SEEK_SET)
                    msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
                else:
                    import fcntl
                    fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
            finally:
                try:
                    os.close(fd)
                except OSError:
                    pass


def _resolve_docker() -> str:
    env_ctx = os.environ.get('DOCKER_CONTEXT', '')
    if env_ctx and env_ctx != 'default':
        raise CollectionError('DOCKER_CONTEXT_NOT_LOCAL', f'Refuse non-default DOCKER_CONTEXT env: {env_ctx}')
    env_host = os.environ.get('DOCKER_HOST', '')
    if env_host and not LOCAL_DOCKER_HOST_RE.fullmatch(env_host):
        raise CollectionError('DOCKER_ENDPOINT_NOT_LOCAL', 'Refuse non-local DOCKER_HOST endpoint')
    docker_exe = shutil.which('docker')
    if not docker_exe:
        raise CollectionError('DOCKER_NOT_FOUND', 'docker executable not found in PATH')
    return docker_exe


def _run_docker_cmd(docker_exe: str, args: list[str], *, fail_code: str, fail_msg: str) -> str:
    try:
        proc = subprocess.run(
            [docker_exe, '--context', 'default', *args],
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


def _inspect_single_container(docker_exe: str, name: str) -> dict:
    raw = _run_docker_cmd(
        docker_exe,
        ['inspect', name],
        fail_code='DOCKER_CONTAINER_MISSING',
        fail_msg=f'Required container {name} is unavailable',
    )
    try:
        arr = json.loads(raw)
        if not isinstance(arr, list) or len(arr) != 1 or not isinstance(arr[0], dict):
            raise ValueError('unexpected inspect array')
        return arr[0]
    except (ValueError, TypeError) as exc:
        raise CollectionError('DOCKER_CONTAINER_INVALID', f'Invalid docker inspect payload for {name}') from exc


def _verify_docker_target(docker_exe: str) -> str:
    """Pin local Docker context/endpoint, verify full bh07-android stack + Kong wiring, and return DB container ID."""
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
    if not isinstance(host, str) or not LOCAL_DOCKER_HOST_RE.fullmatch(host):
        raise CollectionError('DOCKER_ENDPOINT_NOT_LOCAL', 'Refuse non-local Docker context endpoint')

    net_raw = _run_docker_cmd(
        docker_exe,
        ['network', 'inspect', DB_NETWORK],
        fail_code='DOCKER_NETWORK_MISSING',
        fail_msg=f'Required Docker network {DB_NETWORK} is unavailable',
    )
    try:
        net_info = json.loads(net_raw)[0]
        network_id = net_info['Id']
        net_containers = net_info.get('Containers') or {}
    except (ValueError, KeyError, IndexError, TypeError) as exc:
        raise CollectionError('DOCKER_NETWORK_INVALID', 'Invalid docker network inspect payload') from exc
    if not isinstance(network_id, str) or not network_id:
        raise CollectionError('DOCKER_NETWORK_INVALID', 'Missing Docker network ID')
    attached_names = {c.get('Name') for c in net_containers.values() if isinstance(c, dict)}
    for required_name in (DB_CONTAINER, REST_CONTAINER, AUTH_CONTAINER, KONG_CONTAINER):
        if required_name not in attached_names:
            raise CollectionError('DOCKER_STACK_MISMATCH', f'Container {required_name} is not attached to {DB_NETWORK}')

    db_info = _inspect_single_container(docker_exe, DB_CONTAINER)
    rest_info = _inspect_single_container(docker_exe, REST_CONTAINER)
    auth_info = _inspect_single_container(docker_exe, AUTH_CONTAINER)
    kong_info = _inspect_single_container(docker_exe, KONG_CONTAINER)

    try:
        db_cid = db_info['Id']
        db_running = db_info['State']['Running'] is True
        db_image = db_info['Config']['Image']
        db_env = db_info['Config'].get('Env') or []
        db_net = ((db_info.get('NetworkSettings') or {}).get('Networks') or {}).get(DB_NETWORK) or {}
    except (KeyError, TypeError) as exc:
        raise CollectionError('DOCKER_CONTAINER_INVALID', 'Invalid DB container inspect payload') from exc
    has_pw = any(isinstance(item, str) and item.startswith('POSTGRES_PASSWORD=') for item in db_env)
    if (not isinstance(db_cid, str) or not SHA256_RE.fullmatch(db_cid) or not db_running
            or db_image != DB_IMAGE or db_net.get('NetworkID') != network_id or not has_pw):
        raise CollectionError('DOCKER_CONTAINER_MISMATCH', 'Target DB container does not match bh07-android local stack')

    uri_pat = re.compile(rf'@{re.escape(DB_CONTAINER)}:5432/postgres(?:\?|$)')
    for svc_info, prefix, env_key in (
        (rest_info, 'ghcr.io/supabase/postgrest:', 'PGRST_DB_URI='),
        (auth_info, 'ghcr.io/supabase/gotrue:', 'GOTRUE_DB_DATABASE_URL='),
    ):
        try:
            svc_running = svc_info['State']['Running'] is True
            svc_img = svc_info['Config']['Image']
            svc_env = svc_info['Config'].get('Env') or []
            svc_net = ((svc_info.get('NetworkSettings') or {}).get('Networks') or {}).get(DB_NETWORK) or {}
        except (KeyError, TypeError) as exc:
            raise CollectionError('DOCKER_CONTAINER_INVALID', 'Invalid stack service inspect payload') from exc
        uri_matches = [e for e in svc_env if isinstance(e, str) and e.startswith(env_key) and uri_pat.search(e)]
        if not svc_running or not isinstance(svc_img, str) or not svc_img.startswith(prefix) or svc_net.get('NetworkID') != network_id or not uri_matches:
            raise CollectionError('DOCKER_STACK_MISMATCH', 'Auth/REST service does not match bh07-android DB stack')

    try:
        kong_id = kong_info['Id']
        kong_running = kong_info['State']['Running'] is True
        kong_img = kong_info['Config']['Image']
        kong_env = kong_info['Config'].get('Env') or []
        kong_net = ((kong_info.get('NetworkSettings') or {}).get('Networks') or {}).get(DB_NETWORK) or {}
        kong_ports = ((kong_info.get('NetworkSettings') or {}).get('Ports') or {}).get('8000/tcp') or []
    except (KeyError, TypeError) as exc:
        raise CollectionError('DOCKER_CONTAINER_INVALID', 'Invalid Kong container inspect payload') from exc
    has_54321 = any(
        isinstance(b, dict) and b.get('HostIp') == '127.0.0.1' and str(b.get('HostPort')) == '54321'
        for b in kong_ports
    )
    if (not kong_running or not isinstance(kong_img, str) or not kong_img.startswith('ghcr.io/supabase/kong:')
            or kong_net.get('NetworkID') != network_id or not has_54321
            or not isinstance(kong_id, str) or not SHA256_RE.fullmatch(kong_id)
            or 'KONG_DATABASE=off' not in kong_env or f'KONG_DECLARATIVE_CONFIG={KONG_CONFIG}' not in kong_env):
        raise CollectionError('DOCKER_KONG_MISMATCH', 'Kong gateway does not serve 127.0.0.1:54321 on bh07-android stack')

    raw_config = _run_docker_cmd(
        docker_exe, ['exec', kong_id, 'cat', KONG_CONFIG],
        fail_code='DOCKER_KONG_CONFIG_FAILED', fail_msg='Failed to read local Kong routing config',
    )
    try:
        services = json.loads(raw_config)['services']
        routes = [
            (svc['name'], svc['url'], route['paths'], route.get('strip_path') is True)
            for svc in services for route in svc['routes']
        ]
    except (ValueError, KeyError, TypeError, AttributeError) as exc:
        raise CollectionError('DOCKER_KONG_MISMATCH', 'Invalid local Kong routing config') from exc
    expected_routes = [
        ('auth', f'http://{AUTH_CONTAINER}:9999/', ['/auth/v1/'], True),
        ('rest', f'http://{REST_CONTAINER}:3000/', ['/rest/v1/'], True),
    ]
    if len(services) != 2 or len(routes) != 2 or any(route not in routes for route in expected_routes):
        raise CollectionError('DOCKER_KONG_MISMATCH', 'Kong auth/REST routes do not match the local stack')

    return db_cid


def _sql(docker_exe: str, db_container_id: str, source: str) -> str:
    bounded_sql = f"SET lock_timeout = '5s';\nSET statement_timeout = '20s';\n{source}"
    try:
        proc = subprocess.run(
            [
                docker_exe,
                '--context',
                'default',
                'exec',
                '-i',
                db_container_id,
                'psql',
                '-X',
                '-q',
                '-U',
                'postgres',
                '-d',
                'postgres',
                '-v',
                'ON_ERROR_STOP=1',
                '-t',
                '-A',
            ],
            input=bounded_sql,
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


def _sql_json(docker_exe: str, db_container_id: str, source: str) -> dict:
    raw = _sql(docker_exe, db_container_id, source)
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


def _cleanup_transaction_sql(sid: str, marker: str, expect_owned_flag: int, pending_seed_flag: int) -> str:
    # Capture one set of composite keys under the fixture-row lock and verify it before deleting the audit.
    return f"""BEGIN;
DO $$
DECLARE
  v_desc text;
BEGIN
  {FIXTURE_SQL_LOCK}
  SELECT description INTO v_desc FROM sessions WHERE id='{sid}' FOR UPDATE;
  IF FOUND THEN
    IF coalesce(v_desc, '') <> '{marker}' THEN
      RAISE EXCEPTION 'ownership mismatch';
    END IF;
  ELSIF {expect_owned_flag} = 1 THEN
    RAISE EXCEPTION 'owned session vanished before cleanup lock';
  ELSIF {pending_seed_flag} = 1 THEN
    RAISE EXCEPTION 'pending seed has no visible owned row';
  END IF;
END $$;
CREATE TEMP TABLE _bh07_op_targets ON COMMIT DROP AS
{_session_audit_and_ops_ctes(sid)}
SELECT DISTINCT actor_user_id, operation, request_id
FROM session_related_ops
WHERE EXISTS (SELECT 1 FROM sessions WHERE id='{sid}' AND description='{marker}');
DELETE FROM operation_requests o
USING _bh07_op_targets s
WHERE o.actor_user_id = s.actor_user_id
  AND o.operation = s.operation
  AND o.request_id = s.request_id;
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM operation_requests o
    JOIN _bh07_op_targets s USING (actor_user_id, operation, request_id)
  ) THEN
    RAISE EXCEPTION 'captured operations remain';
  END IF;
END $$;
DELETE FROM audit_events WHERE session_id='{sid}'
  AND EXISTS (SELECT 1 FROM sessions WHERE id='{sid}' AND description='{marker}');
DELETE FROM sessions WHERE id='{sid}' AND description='{marker}';
SELECT json_build_object(
  'targets',
  coalesce((SELECT json_agg(json_build_object('actor_user_id', actor_user_id::text, 'operation', operation, 'request_id', request_id::text)) FROM _bh07_op_targets), '[]'::json)
);
COMMIT;"""


def validate_gate(result: dict, action: str) -> None:
    if action not in ('offline', 'completed'):
        raise CollectionError('INVALID_GATE_ACTION', f'Invalid gate action: {action}')

    for key in REQUIRED_GATE_INT_KEYS:
        if key not in result or not _is_real_int(result[key]):
            raise CollectionError('SQL_INVALID_GATE_SCHEMA', f'Gate receipt missing/invalid integer field: {key}')
    if not isinstance(result.get('lifecycle'), str):
        raise CollectionError('SQL_INVALID_GATE_SCHEMA', 'Gate receipt missing/invalid lifecycle string')
    if not isinstance(result.get('billing_current'), bool):
        raise CollectionError('SQL_INVALID_GATE_SCHEMA', 'Gate receipt missing/invalid billing_current bool')
    charges = result.get('charges')
    if not isinstance(charges, list) or not all(_is_real_int(c) for c in charges):
        raise CollectionError('SQL_INVALID_GATE_SCHEMA', 'Gate receipt missing/invalid charges int list')

    _oracle_assert(result['players_present'] == 2, 'ORACLE_PLAYERS_PRESENT', 'players_present must equal 2')
    _oracle_assert(result['revision_count'] == 1, 'ORACLE_REVISION_COUNT', 'revision_count must equal 1')
    _oracle_assert(result['charge_count'] == 2, 'ORACLE_CHARGE_COUNT', 'charge_count must equal 2')
    _oracle_assert(result['charge_total'] == 200000, 'ORACLE_CHARGE_TOTAL', 'charge_total must equal 200000')
    _oracle_assert(result['billing_input_version'] >= 1, 'ORACLE_BILLING_INPUT_VERSION', 'billing_input_version must be >= 1')

    expected_lifecycle = 'in_progress' if action == 'offline' else 'completed'
    expected_version = 2 if action == 'offline' else 3
    expected_done = 0 if action == 'offline' else 1

    _oracle_assert(result['lifecycle'] == expected_lifecycle, 'ORACLE_LIFECYCLE', 'Unexpected session lifecycle')
    _oracle_assert(result['version'] == expected_version, 'ORACLE_VERSION', 'Unexpected session version')
    _oracle_assert(result['completed_audits'] == expected_done, 'ORACLE_COMPLETED_AUDITS', 'completed_audits mismatch')
    _oracle_assert(result['complete_operations'] == expected_done, 'ORACLE_COMPLETE_OPERATIONS', 'complete_operations mismatch')
    _oracle_assert(result['owner_request_matched_pairs'] == expected_done, 'ORACLE_MATCHED_PAIRS', 'owner_request_matched_pairs mismatch')
    _oracle_assert(result['unmapped_session_audits'] == 0, 'ORACLE_UNMAPPED_AUDITS', 'Unexpected unmapped audit event found for session')
    _oracle_assert(result['orphan_session_operations'] == 0, 'ORACLE_ORPHAN_OPERATIONS', 'Unexpected orphan operation_requests row found for session')
    _oracle_assert(
        result['total_session_audits'] == result['total_session_operations']
        and result['total_session_audits'] == result['matched_session_op_audit_pairs']
        and result['total_session_audits'] == result['distinct_mapped_audit_keys'],
        'ORACLE_SESSION_OP_AUDIT_INTEGRITY',
        'Total session audits and distinct composite operation pairs must form a strict 1-to-1 bijection',
    )
    _oracle_assert(charges == [100000, 100000], 'ORACLE_CHARGES', 'Unexpected charge split')
    _oracle_assert(result['payments'] == 0, 'ORACLE_PAYMENTS', 'payments must be 0')
    _oracle_assert(result['billing_current'] is True, 'ORACLE_BILLING_CURRENT', 'billing_current must be true')


def _parse_args(argv: list[str]) -> tuple[str, str, str | None, str | None]:
    if len(argv) < 3:
        raise CollectionError('INVALID_ARGS', 'Usage: android_lifecycle_fixture.py <preflight|seed|offline|completed|cleanup> <label> [--run-id ID] [--expected-session-sha12 SHA12]')
    action, label = argv[1], argv[2]
    if action not in ('preflight', 'seed', 'offline', 'completed', 'cleanup'):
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
    private_dir = out_dir / 'private'
    _ensure_safe_dir(private_dir)
    _ensure_private_acl(private_dir, is_dir=True)

    docker_exe = _resolve_docker()
    db_container_id = _verify_docker_target(docker_exe)

    if action == 'preflight':
        print(json.dumps({'status': 'PASS', 'action': 'preflight', 'label': label, 'stack_verified': True}))
        return 0

    meta_path = private_dir / f'{label}-ownership.json'

    with _LabelFileLock(private_dir, label):
        if action == 'seed':
            stale_candidates = [
                meta_path,
                out_dir / f'{label}-ownership.json',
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
                db_container_id,
                (
                    "SELECT json_build_object("
                    f"'count', (SELECT count(*) FROM sessions WHERE id='{sid}')+"
                    f"(SELECT count(*) FROM session_players WHERE id IN ('{mid}','{gid}'))+"
                    f"(SELECT count(*) FROM session_expenses WHERE id='{eid}'),"
                    f"'title_count', (SELECT count(*) FROM sessions WHERE title='{SESSION_TITLE}')"
                    ");"
                ),
            )
            if not _is_real_int(collision.get('count')) or not _is_real_int(collision.get('title_count')):
                raise CollectionError('SQL_INVALID_COLLISION_SCHEMA', 'Invalid collision preflight payload')
            if collision['count'] != 0 or collision['title_count'] != 0:
                raise CollectionError('PREFLIGHT_DB_COLLISION', 'Collision; no writes and no cleanup authorized')

            meta_record = {
                **ids,
                'run_id': run_id,
                'db_container_id': db_container_id,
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
                db_container_id,
                f"""BEGIN;
DO $$
BEGIN
  {FIXTURE_SQL_LOCK}
  IF EXISTS (SELECT 1 FROM sessions WHERE title='{SESSION_TITLE}') THEN
    RAISE EXCEPTION 'fixture title collision under seed lock';
  END IF;
END $$;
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
                db_container_id,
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
            if (not isinstance(read_back.get('owned'), bool)
                    or not isinstance(read_back.get('lifecycle'), str)
                    or not _is_real_int(read_back.get('version'))
                    or not _is_real_int(read_back.get('players'))
                    or not _is_real_int(read_back.get('expense'))):
                raise CollectionError('SQL_INVALID_READBACK_SCHEMA', 'Seed read-back payload missing required fields')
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
        if ids.get('db_container_id') != db_container_id:
            raise CollectionError('OWNERSHIP_DB_TARGET_MISMATCH', 'Ownership receipt does not belong to the verified DB container')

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
                db_container_id,
                (
                    "SELECT json_build_object('count',count(*),"
                    f"'owned',coalesce(bool_and(description='{marker}'),false)) "
                    f"FROM sessions WHERE id='{sid}';"
                ),
            )
            if not _is_real_int(owned.get('count')) or not isinstance(owned.get('owned'), bool):
                raise CollectionError('SQL_INVALID_OWNED_SCHEMA', 'Invalid owned payload returned')
            _oracle_assert(owned == {'count': 1, 'owned': True}, 'ORACLE_OWNERSHIP', 'Refuse gate without exact owned fixture row')

            gate = _sql_json(
                docker_exe,
                db_container_id,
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
'distinct_mapped_audit_keys', (
  SELECT count(*) FROM (
    SELECT DISTINCT actor_user_id, expected_op, request_id
    FROM session_mapped_audits
    WHERE expected_op IS NOT NULL
      AND actor_user_id IS NOT NULL
      AND request_id IS NOT NULL
  ) d
),
'total_session_operations', (SELECT count(*) FROM session_related_ops),
'orphan_session_operations', (
  SELECT count(*) FROM session_related_ops sro
  WHERE NOT EXISTS (
    SELECT 1 FROM session_mapped_audits sma
    WHERE sma.expected_op = sro.operation
      AND sma.actor_user_id = sro.actor_user_id
      AND sma.request_id = sro.request_id
  )
),
'unmapped_session_audits', (SELECT count(*) FROM session_mapped_audits WHERE expected_op IS NULL OR actor_user_id IS NULL OR request_id IS NULL),
'charges', (SELECT coalesce(json_agg(amount_due_vnd ORDER BY amount_due_vnd), '[]'::json) FROM session_charges WHERE revision_id IN (SELECT id FROM charge_revisions WHERE session_id='{sid}' AND status='active')),
'payments', (SELECT count(*) FROM payments WHERE session_player_id IN (SELECT id FROM session_players WHERE session_id='{sid}')),
'billing_current', EXISTS(SELECT 1 FROM charge_revisions WHERE session_id='{sid}' AND status='active' AND source_version=sessions.billing_input_version)
) FROM sessions WHERE id='{sid}' AND description='{marker}';""",
            )
            validate_gate(gate, action)
            _write_json_atomic(out_dir / f'{label}-{action}-db.json', gate)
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
            db_container_id,
            (
                "SELECT json_build_object('count',count(*),"
                f"'owned',coalesce(bool_and(description='{marker}'),false)) "
                f"FROM sessions WHERE id='{sid}';"
            ),
        )
        owned_count = owned.get('count')
        if not _is_real_int(owned_count) or not isinstance(owned.get('owned'), bool):
            raise CollectionError('SQL_INVALID_OWNED_COUNT', 'Invalid owned count payload returned')
        if owned_count > 0:
            _oracle_assert(owned == {'count': 1, 'owned': True}, 'ORACLE_UNOWNED_ROW', 'Refuse cleanup without exact owned fixture row')

        tx_out = _sql_json(
            docker_exe,
            db_container_id,
            _cleanup_transaction_sql(sid, marker, int(owned_count > 0), int(ids.get('created') is not True)),
        )
        if 'targets' not in tx_out or not isinstance(tx_out['targets'], list):
            raise CollectionError('SQL_INVALID_TARGETS_SCHEMA', 'Cleanup transaction missing valid targets list')
        target_tuples: list[tuple[str, str, str]] = []
        for item in tx_out['targets']:
            if not isinstance(item, dict) or not all(
                isinstance(item.get(key), str) for key in ('actor_user_id', 'operation', 'request_id')
            ):
                raise CollectionError('SQL_INVALID_TARGETS_SCHEMA', 'Cleanup target requires three string fields')
            try:
                act = str(uuid.UUID(item['actor_user_id']))
                op = item['operation']
                req = str(uuid.UUID(item['request_id']))
            except (KeyError, ValueError, TypeError) as exc:
                raise CollectionError('SQL_INVALID_TARGETS_SCHEMA', 'Cleanup target entry missing valid composite PK fields') from exc
            if not OP_NAME_RE.fullmatch(op):
                raise CollectionError('INVALID_CAPTURED_OP', 'Invalid captured operation name')
            target_tuples.append((act, op, req))

        if target_tuples:
            values_sql = ', '.join(f"('{a}'::uuid, '{o}', '{r}'::uuid)" for a, o, r in target_tuples)
            captured_ops_clause = f" OR (actor_user_id, operation, request_id) IN ({values_sql})"
        else:
            captured_ops_clause = ''

        remaining = _sql_json(
            docker_exe,
            db_container_id,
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
        if set(remaining.keys()) != set(REQUIRED_CLEANUP_KEYS) or not all(_is_real_int(remaining[k]) for k in REQUIRED_CLEANUP_KEYS):
            raise CollectionError('SQL_INVALID_CLEANUP_SCHEMA', 'Cleanup remaining payload missing required integer counters')
        _oracle_assert(
            all(remaining[k] == 0 for k in REQUIRED_CLEANUP_KEYS),
            'ORACLE_CLEANUP_LEFTOVER',
            'Cleanup verification found remaining fixture rows',
        )

        # AN9: Scrub raw UUIDs and marker from ownership receipt ONLY after verified absence.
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
