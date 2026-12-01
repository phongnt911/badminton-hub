$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$uiLibPath = Join-Path $PSScriptRoot 'android_ui.ps1'
$fixtureScriptPath = Join-Path $PSScriptRoot 'android_lifecycle_fixture.py'
$runScriptPath = Join-Path $PSScriptRoot 'android_lifecycle_run.ps1'

$runToken = [guid]::NewGuid().ToString('N').Substring(0, 12)
$scratchDir = Join-Path $repoRoot ".build\bh07-android-controls-$runToken"
New-Item -ItemType Directory -Force -Path $scratchDir | Out-Null

$script:TotalControls = 0
$script:FailedControls = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param(
        $Actual,
        $Expected,
        [string]$Message
    )
    if ($Actual -ne $Expected) {
        throw "Assertion failed ($Message): expected '$Expected', actual '$Actual'"
    }
}

function Get-FileSha256Lower {
    param([string]$FilePath)
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Invoke-Control {
    param(
        [string]$Name,
        [scriptblock]$Body
    )
    $script:TotalControls++
    try {
        & $Body
        Write-Output "$Name PASS"
    } catch {
        $script:FailedControls++
        Write-Output "$Name FAIL: $($_.Exception.Message)"
    }
}

function Invoke-ChildProcess {
    param(
        [string]$ExePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory = $repoRoot,
        [hashtable]$ExtraEnv = @{}
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $ExePath
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    foreach ($k in $ExtraEnv.Keys) {
        $psi.EnvironmentVariables[$k] = [string]$ExtraEnv[$k]
    }
    foreach ($arg in $Arguments) {
        $psi.ArgumentList.Add([string]$arg)
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(30000)) {
            try { $proc.Kill($true) } catch {}
            throw "Timed out running $ExePath"
        }
        [void]$outTask.Wait(2000)
        [void]$errTask.Wait(2000)
        return [pscustomobject]@{
            ExitCode = [int]$proc.ExitCode
            StdOut   = $outTask.Result.Trim()
            StdErr   = $errTask.Result.Trim()
        }
    } finally {
        $proc.Dispose()
    }
}

function Invoke-PwshScript {
    param(
        [string]$ScriptPath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = $repoRoot
    )
    $pwshExe = (Get-Process -Id $PID).Path
    $allArgs = @('-NoProfile', '-File', $ScriptPath) + $Arguments
    return (Invoke-ChildProcess -ExePath $pwshExe -Arguments $allArgs -WorkingDirectory $WorkingDirectory)
}

function Import-ScriptFunctionsFromAst {
    param(
        [string]$ScriptPath,
        [string[]]$FunctionNames
    )
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        throw "AST parse errors in $ScriptPath"
    }
    $defs = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and ($FunctionNames -contains $node.Name)
    }, $true)
    $found = @($defs | ForEach-Object { $_.Name })
    foreach ($fn in $FunctionNames) {
        if ($found -notcontains $fn) {
            throw "Missing function '$fn' in $ScriptPath"
        }
    }
    foreach ($def in $defs) {
        $fnText = $def.Extent.Text -replace '^\s*function\s+', 'function script:'
        . ([scriptblock]::Create($fnText))
    }
}

. $uiLibPath
Import-ScriptFunctionsFromAst -ScriptPath $runScriptPath -FunctionNames @(
    'Fail-RunnerGuard', 'Fail-LifecycleCheck', 'Get-RunnerExceptionInfo',
    'Test-AndroidFixtureLabel', 'Test-AndroidRunLabel', 'Get-StringSha256Hex12', 'Get-FileSha256HexLower',
    'Write-Utf8NoBomSafe', 'Resolve-SafeRepoFile', 'Resolve-SafeOutDir',
    'Test-AndroidExactInt', 'Parse-StrictSingleJsonObject', 'Invoke-AndroidFixtureCommand', 'Test-AndroidGateOutcome',
    'Get-AndroidReverse54321Snapshot', 'Test-AndroidReverse54321Active', 'Set-AndroidReverse54321', 'Remove-AndroidReverse54321',
    'Assert-TextRedacted', 'New-StepStatusRecord', 'Get-ScopedPlayerRowRegion', 'Complete-PlayerCheckIn',
    'Invoke-AndroidLifecycleRun'
)

function New-MockAndroidWorkspace {
    param(
        [string]$Name,
        [hashtable]$DbConfig = @{}
    )
    $wsRoot = Join-Path $scratchDir $Name
    $scriptsDir = Join-Path $wsRoot 'scripts\bh07_android'
    $binDir = Join-Path $wsRoot 'mock-bin'
    $apkDir = Join-Path $wsRoot 'build\app\outputs\flutter-apk'
    $runtimeDir = Join-Path $wsRoot '.build\android-local-runtime'
    New-Item -ItemType Directory -Force -Path $scriptsDir, $binDir, $apkDir, $runtimeDir | Out-Null

    Copy-Item -LiteralPath $uiLibPath -Destination (Join-Path $scriptsDir 'android_ui.ps1') -Force
    Copy-Item -LiteralPath $fixtureScriptPath -Destination (Join-Path $scriptsDir 'android_lifecycle_fixture.py') -Force
    Copy-Item -LiteralPath $runScriptPath -Destination (Join-Path $scriptsDir 'android_lifecycle_run.ps1') -Force

    $apkBytes = if ($DbConfig.ContainsKey('apk_bytes')) { [string]$DbConfig['apk_bytes'] } else { 'MOCK-BH07-ANDROID-DEBUG-APK-PAYLOAD' }
    $apkPath = Join-Path $apkDir 'app-debug.apk'
    [System.IO.File]::WriteAllText($apkPath, $apkBytes, [System.Text.UTF8Encoding]::new($false))
    $apkSha256 = Get-FileSha256Lower -FilePath $apkPath

    $skipRuntimeCfg = [bool]($DbConfig.ContainsKey('skip_runtime_config') -and $DbConfig['skip_runtime_config'])
    if (-not $skipRuntimeCfg) {
        $runtimeUrl = if ($DbConfig.ContainsKey('runtime_supabase_url')) { [string]$DbConfig['runtime_supabase_url'] } else { 'http://127.0.0.1:54321' }
        $runtimeEnv = if ($DbConfig.ContainsKey('runtime_app_env')) { [string]$DbConfig['runtime_app_env'] } else { 'test' }
        $runtimeObj = [ordered]@{
            APP_ENV           = $runtimeEnv
            SUPABASE_URL      = $runtimeUrl
            SUPABASE_ANON_KEY = 'mock-anon-local-jwt'
        }
        [System.IO.File]::WriteAllText((Join-Path $runtimeDir 'flutter-local.json'), ($runtimeObj | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
    }

    $statePath = Join-Path $wsRoot 'mock-docker-state.json'
    $stateObj = [ordered]@{
        collision_count              = if ($DbConfig.ContainsKey('collision_count')) { [int]$DbConfig['collision_count'] } else { 0 }
        title_collision_count        = if ($DbConfig.ContainsKey('title_collision_count')) { [int]$DbConfig['title_collision_count'] } else { 0 }
        force_unowned                = if ($DbConfig.ContainsKey('force_unowned')) { [bool]$DbConfig['force_unowned'] } else { $false }
        offline_complete_operations  = if ($DbConfig.ContainsKey('offline_complete_operations')) { [int]$DbConfig['offline_complete_operations'] } else { 0 }
        offline_completed_audits     = if ($DbConfig.ContainsKey('offline_completed_audits')) { [int]$DbConfig['offline_completed_audits'] } else { 0 }
        offline_matched_pairs        = if ($DbConfig.ContainsKey('offline_matched_pairs')) { [int]$DbConfig['offline_matched_pairs'] } else { 0 }
        completed_operations_count   = if ($DbConfig.ContainsKey('completed_operations_count')) { [int]$DbConfig['completed_operations_count'] } else { 1 }
        completed_audits_count       = if ($DbConfig.ContainsKey('completed_audits_count')) { [int]$DbConfig['completed_audits_count'] } else { 1 }
        completed_matched_pairs      = if ($DbConfig.ContainsKey('completed_matched_pairs')) { [int]$DbConfig['completed_matched_pairs'] } else { 1 }
        cleanup_fail_sql             = if ($DbConfig.ContainsKey('cleanup_fail_sql')) { [bool]$DbConfig['cleanup_fail_sql'] } else { $false }
        cleanup_leftover_sessions    = if ($DbConfig.ContainsKey('cleanup_leftover_sessions')) { [int]$DbConfig['cleanup_leftover_sessions'] } else { 0 }
        fail_after_insert_seed_sql   = if ($DbConfig.ContainsKey('fail_after_insert_seed_sql')) { [bool]$DbConfig['fail_after_insert_seed_sql'] } else { $false }
        fail_sql_once_at_offline     = if ($DbConfig.ContainsKey('fail_sql_once_at_offline')) { [bool]$DbConfig['fail_sql_once_at_offline'] } else { $false }
        sibling_collision            = if ($DbConfig.ContainsKey('sibling_collision')) { [bool]$DbConfig['sibling_collision'] } else { $false }
        skip_delete_attendance_op    = if ($DbConfig.ContainsKey('skip_delete_attendance_op')) { [bool]$DbConfig['skip_delete_attendance_op'] } else { $false }
        extra_unmatched_audit        = if ($DbConfig.ContainsKey('extra_unmatched_audit')) { [bool]$DbConfig['extra_unmatched_audit'] } else { $false }
        extra_complete_operation     = if ($DbConfig.ContainsKey('extra_complete_operation')) { [bool]$DbConfig['extra_complete_operation'] } else { $false }
        docker_context_name          = if ($DbConfig.ContainsKey('docker_context_name')) { [string]$DbConfig['docker_context_name'] } else { 'default' }
        docker_context_host          = if ($DbConfig.ContainsKey('docker_context_host')) { [string]$DbConfig['docker_context_host'] } else { 'npipe:////./pipe/docker_engine' }
        docker_container_running     = if ($DbConfig.ContainsKey('docker_container_running')) { [bool]$DbConfig['docker_container_running'] } else { $true }
        docker_container_image       = if ($DbConfig.ContainsKey('docker_container_image')) { [string]$DbConfig['docker_container_image'] } else { 'postgres:17' }
        docker_container_network     = if ($DbConfig.ContainsKey('docker_container_network')) { [string]$DbConfig['docker_container_network'] } else { 'bh07-android-network' }
        docker_has_postgres_password = if ($DbConfig.ContainsKey('docker_has_postgres_password')) { [bool]$DbConfig['docker_has_postgres_password'] } else { $true }
        seeded                       = $false
        deleted                      = $false
        session_id                   = $null
        marker                       = $null
        title                        = $null
        lifecycle                    = 'published'
        version                      = 1
        sql_calls                    = @()
        docker_commands              = @()
        tables_initialized           = $false
        audit_events                 = @()
        operation_requests           = @()
    }
    [System.IO.File]::WriteAllText($statePath, ($stateObj | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))

    $mockDockerPy = @'
import hashlib
import json
import os
import re
import sys
from pathlib import Path

OWNER_A_ID = '11111111-1111-4111-8111-111111111111'
OTHER_ACTOR_ID = '22222222-2222-4222-8222-222222222222'
SHARED_REQ_ID = '99999999-9999-4999-8999-999999999991'
FIN_REQ_ID = '99999999-9999-4999-8999-999999999992'
COMP_REQ_ID = '99999999-9999-4999-8999-999999999993'

ACTION_TO_OP = {
    'START_SESSION': 'start_session',
    'ADD_SESSION_PLAYER': 'add_session_player',
    'DECIDE_REGISTRATION': 'decide_registration',
    'RECORD_ATTENDANCE': 'record_attendance',
    'BILLING_FINALIZED': 'finalize_session_charges',
    'SESSION_COMPLETED': 'complete_session',
}

state_path = Path(os.environ['BH07_MOCK_DOCKER_STATE'])
state = json.loads(state_path.read_text(encoding='utf-8'))
args = sys.argv[1:]
state['docker_commands'].append(' '.join(args[:4]))

def save():
    state_path.write_text(json.dumps(state, indent=2), encoding='utf-8')

if len(args) >= 2 and args[0] == 'context' and args[1] == 'show':
    save()
    print(state['docker_context_name'])
    sys.exit(0)

if len(args) >= 2 and args[0] == 'context' and args[1] == 'inspect':
    save()
    print(json.dumps([{'Name': args[2] if len(args) > 2 else 'default', 'Endpoints': {'docker': {'Host': state['docker_context_host']}}}]))
    sys.exit(0)

if len(args) >= 2 and args[0] == 'inspect':
    target = args[-1]
    save()
    if target != 'bh07-android-db':
        sys.exit(1)
    envs = ['POSTGRES_PASSWORD=mock-local-pass'] if state['docker_has_postgres_password'] else []
    nets = {state['docker_container_network']: {}} if state['docker_container_network'] else {}
    print(json.dumps([{
        'Name': '/' + target,
        'State': {'Running': state['docker_container_running']},
        'Config': {'Image': state['docker_container_image'], 'Env': envs},
        'NetworkSettings': {'Networks': nets},
    }]))
    sys.exit(0)

sql = sys.stdin.read()
state['sql_calls'].append(sql[:100].replace('\n', ' '))

def expected_complete_hash(sid: str, ver: int = 2) -> str:
    return hashlib.md5(json.dumps([sid, ver], separators=(', ', ': ')).encode('utf-8')).hexdigest()

def ensure_stage_tables(sid: str, stage: str):
    if state.get('tables_initialized'):
        # Reconcile stage transition if switching offline -> completed
        if stage == 'completed' and state.get('last_stage') != 'completed':
            pass
        else:
            return
    ops = list(state.get('operation_requests', []))
    auds = list(state.get('audit_events', []))
    if not state.get('tables_initialized') and state.get('sibling_collision'):
        ops.extend([
            {'actor_user_id': OTHER_ACTOR_ID, 'operation': 'record_attendance', 'request_id': SHARED_REQ_ID, 'payload_hash': 'sib-1', 'result': {}},
            {'actor_user_id': OWNER_A_ID, 'operation': 'create_club', 'request_id': SHARED_REQ_ID, 'payload_hash': 'sib-2', 'result': {}},
            {'actor_user_id': OTHER_ACTOR_ID, 'operation': 'complete_session', 'request_id': SHARED_REQ_ID, 'payload_hash': 'sib-3', 'result': {}},
        ])
    if not any(a['session_id'] == sid and a['request_id'] == SHARED_REQ_ID for a in auds):
        auds.extend([
            {'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'RECORD_ATTENDANCE', 'request_id': SHARED_REQ_ID},
            {'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'BILLING_FINALIZED', 'request_id': FIN_REQ_ID},
        ])
        ops.extend([
            {'actor_user_id': OWNER_A_ID, 'operation': 'record_attendance', 'request_id': SHARED_REQ_ID, 'payload_hash': 'att-1', 'result': {'session_id': sid}},
            {'actor_user_id': OWNER_A_ID, 'operation': 'finalize_session_charges', 'request_id': FIN_REQ_ID, 'payload_hash': 'fin-1', 'result': {'session_id': sid}},
        ])
    if stage == 'completed':
        aud_count = state['completed_audits_count']
        op_count = state['completed_operations_count']
        pair_count = state['completed_matched_pairs']
        for i in range(max(aud_count, op_count, pair_count)):
            req = COMP_REQ_ID if i == 0 else f'99999999-9999-4999-8999-9999999999{80+i:02d}'
            if i < aud_count and not any(a['session_id'] == sid and a['action'] == 'SESSION_COMPLETED' and a['request_id'] == req for a in auds):
                auds.append({'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'SESSION_COMPLETED', 'request_id': req})
            if i < op_count and not any(o['operation'] == 'complete_session' and o['request_id'] == req for o in ops):
                ops.append({'actor_user_id': OWNER_A_ID, 'operation': 'complete_session', 'request_id': req, 'payload_hash': expected_complete_hash(sid, 2), 'result': {'session': {'id': sid}}})
        if state.get('extra_complete_operation'):
            ops.append({'actor_user_id': OWNER_A_ID, 'operation': 'complete_session', 'request_id': '99999999-9999-4999-8999-999999999999', 'payload_hash': 'extra-h', 'result': {'id': sid}})
        if state.get('extra_unmatched_audit'):
            auds.append({'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'UNEXPECTED_AUDIT', 'request_id': '99999999-9999-4999-8999-999999999998'})
    else:
        for i in range(state['offline_complete_operations']):
            ops.append({'actor_user_id': OWNER_A_ID, 'operation': 'complete_session', 'request_id': f'88888888-8888-4888-8888-8888888888{i:02d}', 'payload_hash': expected_complete_hash(sid, 2), 'result': {'id': sid}})
        for i in range(state['offline_completed_audits']):
            auds.append({'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'SESSION_COMPLETED', 'request_id': f'88888888-8888-4888-8888-8888888888{i:02d}'})
    state['audit_events'] = auds
    state['operation_requests'] = ops
    state['tables_initialized'] = True
    state['last_stage'] = stage

def row_matches_fixture_composite(o: dict, sid: str, auds: list) -> bool:
    for a in auds:
        if a['session_id'] != sid:
            continue
        mapped = ACTION_TO_OP.get(a['action'])
        if mapped and o['actor_user_id'] == a['actor_user_id'] and o['operation'] == mapped and o['request_id'] == a['request_id']:
            return True
    res = o.get('result') or {}
    if res.get('id') == sid or res.get('session_id') == sid or (isinstance(res.get('session'), dict) and res['session'].get('id') == sid):
        return True
    if o['actor_user_id'] == OWNER_A_ID and o['operation'] == 'complete_session' and o.get('payload_hash') == expected_complete_hash(sid, 2):
        return True
    return False

def uses_bare_request_id_filter(text: str) -> bool:
    if re.search(r'\brequest_id\s+IN\s*\(\s*SELECT\s+request_id\s+FROM\s+audit_events', text, re.I):
        return True
    if 'session_mapped_audits' in text:
        return ('o.actor_user_id = sma.actor_user_id' not in text) or ('o.operation = sma.expected_op' not in text)
    return False

if 'title_count' in sql:
    save()
    print(json.dumps({'count': state['collision_count'], 'title_count': state['title_collision_count']}))
elif 'INSERT INTO sessions' in sql:
    m = re.search(r"SELECT '([0-9a-f-]+)','[^']+?',id,'[^']+?','([^']+?)','([0-9a-f-]+)'", sql)
    if m:
        state['session_id'] = m.group(1)
        state['title'] = m.group(2)
        state['marker'] = m.group(3)
    state['seeded'] = True
    state['deleted'] = False
    state['lifecycle'] = 'published'
    state['version'] = 1
    ensure_stage_tables(state['session_id'] or '', 'offline')
    save()
elif "'owned', description=" in sql:
    if state.get('fail_after_insert_seed_sql'):
        save()
        sys.exit(1)
    save()
    owned = (not state['force_unowned']) and bool(state['seeded']) and (not state['deleted'])
    print(json.dumps({'owned': owned, 'lifecycle': 'published', 'version': 1, 'players': 2, 'expense': 200000}))
elif "coalesce(bool_and(description=" in sql:
    save()
    if state['force_unowned']:
        print(json.dumps({'count': 1, 'owned': False}))
    elif state['seeded'] and not state['deleted']:
        print(json.dumps({'count': 1, 'owned': True}))
    else:
        print(json.dumps({'count': 0, 'owned': False}))
elif "'players_present'" in sql:
    stage = os.environ.get('BH07_MOCK_DB_STAGE', 'offline')
    if stage == 'offline' and state.get('fail_sql_once_at_offline'):
        state['fail_sql_once_at_offline'] = False
        save()
        sys.exit(1)
    sid = state.get('session_id') or ''
    ensure_stage_tables(sid, stage)
    auds = state['audit_events']
    ops = state['operation_requests']
    bare_mode = uses_bare_request_id_filter(sql)
    sid_aud_reqs = {a['request_id'] for a in auds if a['session_id'] == sid}
    if bare_mode:
        complete_ops_cnt = sum(
            1 for o in ops
            if o['operation'] == 'complete_session' and (
                o['request_id'] in sid_aud_reqs
                or (o.get('result') or {}).get('id') == sid
                or ((o.get('result') or {}).get('session') or {}).get('id') == sid
                or o.get('payload_hash') == expected_complete_hash(sid, 2)
            )
        )
    else:
        complete_ops_cnt = sum(
            1 for o in ops
            if o['operation'] == 'complete_session' and row_matches_fixture_composite(o, sid, auds)
        )
    # Apply explicit count overrides only when non-default negative tests set them directly beyond composite rows
    completed_audits = sum(1 for a in auds if a['session_id'] == sid and a['action'] == 'SESSION_COMPLETED')
    if stage == 'offline':
        lc, ver = 'in_progress', 2
        pairs = state['offline_matched_pairs'] if (state['offline_matched_pairs'] != 0) else sum(
            1 for o in ops for a in auds
            if o['operation'] == 'complete_session' and o['request_id'] == a['request_id']
            and a['session_id'] == sid and a['action'] == 'SESSION_COMPLETED' and a['actor_user_id'] == o['actor_user_id']
        )
    else:
        lc, ver = 'completed', 3
        pairs = sum(
            1 for o in ops for a in auds
            if o['operation'] == 'complete_session' and o['request_id'] == a['request_id']
            and a['session_id'] == sid and a['action'] == 'SESSION_COMPLETED' and a['actor_user_id'] == o['actor_user_id']
        )
    total_session_auds = sum(1 for a in auds if a['session_id'] == sid)
    matched_session_pairs = sum(
        1 for a in auds if a['session_id'] == sid
        and any(ACTION_TO_OP.get(a['action']) == o['operation'] and o['actor_user_id'] == a['actor_user_id'] and o['request_id'] == a['request_id'] for o in ops)
    )
    total_session_ops = sum(1 for o in ops if row_matches_fixture_composite(o, sid, auds))
    save()
    print(json.dumps({
        'lifecycle': lc,
        'version': ver,
        'billing_input_version': 3,
        'players_present': 2,
        'revision_count': 1,
        'charge_count': 2,
        'charge_total': 200000,
        'completed_audits': completed_audits,
        'complete_operations': complete_ops_cnt,
        'owner_request_matched_pairs': pairs,
        'total_session_audits': total_session_auds,
        'matched_session_op_audit_pairs': matched_session_pairs,
        'total_session_operations': total_session_ops,
        'unmapped_session_audits': sum(1 for a in auds if a['session_id'] == sid and a['action'] not in ACTION_TO_OP),
        'charges': [100000, 100000],
        'payments': 0,
        'billing_current': True,
    }))
elif "json_agg(json_build_object('actor_user_id'" in sql:
    # Pre-cleanup composite target capture query
    sid = state.get('session_id') or ''
    ensure_stage_tables(sid, state.get('last_stage', 'offline'))
    auds = state['audit_events']
    ops = state['operation_requests']
    targets = [
        {'actor_user_id': o['actor_user_id'], 'operation': o['operation'], 'request_id': o['request_id']}
        for o in ops if row_matches_fixture_composite(o, sid, auds)
    ]
    save()
    print(json.dumps({'targets': targets}))
elif 'DELETE FROM operation_requests' in sql:
    if state['cleanup_fail_sql']:
        save()
        sys.exit(1)
    sid = state.get('session_id') or ''
    ensure_stage_tables(sid, state.get('last_stage', 'offline'))
    auds = state['audit_events']
    ops = state['operation_requests']
    bare_mode = uses_bare_request_id_filter(sql)
    sid_aud_reqs = {a['request_id'] for a in auds if a['session_id'] == sid}
    kept_ops = []
    for o in ops:
        if state.get('skip_delete_attendance_op') and o['operation'] == 'record_attendance' and o['actor_user_id'] == OWNER_A_ID:
            kept_ops.append(o)
            continue
        if bare_mode:
            should_del = (
                o['request_id'] in sid_aud_reqs
                or (o.get('result') or {}).get('id') == sid
                or ((o.get('result') or {}).get('session') or {}).get('id') == sid
                or (o['operation'] == 'complete_session' and o['actor_user_id'] == OWNER_A_ID and o.get('payload_hash') == expected_complete_hash(sid, 2))
            )
        else:
            should_del = row_matches_fixture_composite(o, sid, auds)
        if not should_del:
            kept_ops.append(o)
    state['operation_requests'] = kept_ops
    state['audit_events'] = [a for a in auds if a['session_id'] != sid]
    state['deleted'] = True
    save()
elif "'revisions'" in sql and "'operations'" in sql:
    sid = state.get('session_id') or ''
    ops = state['operation_requests']
    auds = state['audit_events']
    # Extract explicit composite tuples if caller passed captured keys
    captured_tuples = set(re.findall(r"\('([0-9a-f-]+)'::uuid,\s*'([^']+)',\s*'([0-9a-f-]+)'::uuid\)", sql))
    rem_ops = 0
    for o in ops:
        res = o.get('result') or {}
        if res.get('id') == sid or ((res.get('session') or {}).get('id') == sid) or (o['operation'] == 'complete_session' and o.get('payload_hash') == expected_complete_hash(sid, 2)):
            rem_ops += 1
        elif (o['actor_user_id'], o['operation'], o['request_id']) in captured_tuples:
            rem_ops += 1
    rem_sess = state['cleanup_leftover_sessions'] if state['deleted'] else (1 if state['seeded'] else 0)
    save()
    print(json.dumps({
        'sessions': rem_sess,
        'players': 0,
        'expenses': 0,
        'revisions': 0,
        'charges': 0,
        'audits': sum(1 for a in auds if a['session_id'] == sid),
        'operations': rem_ops,
    }))
else:
    save()
    raise RuntimeError('Unexpected mock SQL query')
'@
    [System.IO.File]::WriteAllText((Join-Path $binDir 'mock_docker.py'), $mockDockerPy, [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText((Join-Path $binDir 'docker.cmd'), "@echo off`r`npython -I ""%~dp0mock_docker.py"" %*`r`n", [System.Text.UTF8Encoding]::new($false))

    return [pscustomobject]@{
        Root          = $wsRoot
        ScriptsDir    = $scriptsDir
        BinDir        = $binDir
        StatePath     = $statePath
        ApkSha256     = $apkSha256
        FixtureScript = (Join-Path $scriptsDir 'android_lifecycle_fixture.py')
        RunScript     = (Join-Path $scriptsDir 'android_lifecycle_run.ps1')
        UiLibScript   = (Join-Path $scriptsDir 'android_ui.ps1')
    }
}

function Invoke-FixtureWithMockDocker {
    param(
        $Workspace,
        [string]$Action,
        [string]$FixtureLabel,
        [string]$MockDbStage = 'offline',
        [string[]]$ExtraArgs = @()
    )
    $pyCmd = (Get-Command 'python').Source
    $envMap = @{
        PATH                   = "$($Workspace.BinDir);$($env:PATH)"
        BH07_MOCK_DOCKER_STATE = $Workspace.StatePath
        BH07_MOCK_DB_STAGE     = $MockDbStage
    }
    $cliArgs = @('-I', $Workspace.FixtureScript, $Action, $FixtureLabel) + $ExtraArgs
    return (Invoke-ChildProcess -ExePath $pyCmd -Arguments $cliArgs -WorkingDirectory $Workspace.Root -ExtraEnv $envMap)
}

function New-UiXml {
    param([string[]]$Nodes)
    $inner = $Nodes -join "`n"
    return "<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation=`"0`">`n$inner`n</hierarchy>"
}

function New-UiNodeXml {
    param(
        [string]$ContentDesc = '',
        [string]$Text = '',
        [string]$Hint = '',
        [string]$ClassName = 'android.view.View',
        [bool]$Clickable = $false,
        [bool]$Enabled = $true,
        [string]$Bounds = '[0,0][1080,2400]',
        [string]$Children = ''
    )
    $esc = {
        param([string]$s)
        if ($null -eq $s) { return '' }
        return $s.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("`n", '&#10;')
    }
    $cd = & $esc $ContentDesc
    $tx = & $esc $Text
    $hn = & $esc $Hint
    $cl = if ($Clickable) { 'true' } else { 'false' }
    $en = if ($Enabled) { 'true' } else { 'false' }
    if ([string]::IsNullOrEmpty($Children)) {
        return "<node index=`"0`" text=`"$tx`" resource-id=`"`" class=`"$ClassName`" package=`"com.badmintonhub.badminton_hub`" content-desc=`"$cd`" hint=`"$hn`" clickable=`"$cl`" enabled=`"$en`" focusable=`"true`" bounds=`"$Bounds`" />"
    }
    return "<node index=`"0`" text=`"$tx`" resource-id=`"`" class=`"$ClassName`" package=`"com.badmintonhub.badminton_hub`" content-desc=`"$cd`" hint=`"$hn`" clickable=`"$cl`" enabled=`"$en`" focusable=`"true`" bounds=`"$Bounds`">$Children</node>"
}

function New-MockAndroidAppHarness {
    param(
        $Workspace,
        [hashtable]$Behavior = @{}
    )
    $initRevActive = if ($Behavior.ContainsKey('InitialReverseActive')) { [bool]$Behavior['InitialReverseActive'] } else { $true }
    $customRevList = if ($Behavior.ContainsKey('CustomReverseList')) { [string]$Behavior['CustomReverseList'] } else { '' }
    $state = [ordered]@{
        Screen                       = 'guest_home'
        ReverseActive                = $initRevActive
        CustomReverseList            = $customRevList
        ReverseSetCalls              = 0
        ReverseRemoveCalls           = 0
        ClearCalls                   = 0
        ForceStopCalls               = 0
        LaunchCalls                  = 0
        DumpCount                    = 0
        LoggedIn                     = $false
        TypedInputs                  = [System.Collections.Generic.List[string]]::new()
        AdbActions                   = [System.Collections.Generic.List[string]]::new()
        MockDbStage                  = 'offline'
        MemberPresent                = $false
        GuestPresent                 = $false
        Finalized                    = $false
        Completed                    = $false
        Started                      = $false
        OfflineErrorVisible          = $false
        OfflineSubmitted             = $false
        OfflineErrorDumpsAfterSubmit = 0
        OmitStartButton              = [bool]($Behavior['OmitStartButton'])
        OfflineFakeSuccess           = [bool]($Behavior['OfflineFakeSuccess'])
        LateOfflineFakeSuccess       = [bool]($Behavior['LateOfflineFakeSuccess'])
        MergedSummaryHeading         = if ($Behavior.ContainsKey('MergedSummaryHeading')) { [bool]$Behavior['MergedSummaryHeading'] } else { $false }
        OfflineNoError               = [bool]($Behavior['OfflineNoError'])
        LoseAuthOnReopen             = [bool]($Behavior['LoseAuthOnReopen'])
        LeaveResidualAfterLogout     = [bool]($Behavior['LeaveResidualAfterLogout'])
        SwappedPlayerOrder           = [bool]($Behavior['SwappedPlayerOrder'])
        ClippedSecondRow             = [bool]($Behavior['ClippedSecondRow'])
        ScrolledRows                 = $false
        FailReverseRestoreCount      = if ($Behavior.ContainsKey('FailReverseRestoreAfter')) { [int]$Behavior['FailReverseRestoreAfter'] } else { 999 }
        FailFinallyReverse           = [bool]($Behavior['FailFinallyReverse'])
        ThrowAfterOfflineRemove      = [bool]($Behavior['ThrowAfterOfflineRemove'])
        FailDumpCleanup              = [bool]($Behavior['FailDumpCleanup'])
        LastDumpPath                 = ''
        DumpedPaths                  = [System.Collections.Generic.List[string]]::new()
        PrivateCanaryInXml           = if ($Behavior.ContainsKey('PrivateCanaryInXml')) { [string]$Behavior['PrivateCanaryInXml'] } else { '' }
        DeviceQemu                   = if ($Behavior.ContainsKey('DeviceQemu')) { [string]$Behavior['DeviceQemu'] } else { '1' }
        DeviceAvdName                = if ($Behavior.ContainsKey('DeviceAvdName')) { [string]$Behavior['DeviceAvdName'] } else { 'bh07_api36' }
        DeviceApkPath                = if ($Behavior.ContainsKey('DeviceApkPath')) { [string]$Behavior['DeviceApkPath'] } else { '/data/app/mock-bh07/base.apk' }
        DeviceApkSha256              = if ($Behavior.ContainsKey('DeviceApkSha256')) { [string]$Behavior['DeviceApkSha256'] } else { [string]$Workspace.ApkSha256 }
    }

    $renderScreenXml = {
        param($st)
        $nodes = [System.Collections.Generic.List[string]]::new()
        if (-not [string]::IsNullOrEmpty($st.PrivateCanaryInXml)) {
            [void]$nodes.Add((New-UiNodeXml -ContentDesc $st.PrivateCanaryInXml -Bounds '[10,10][200,50]'))
        }
        switch ($st.Screen) {
            'guest_home' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Buổi Chơi' -Bounds '[0,100][1080,200]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Khám phá buổi công khai' -Clickable $true -Bounds '[40,240][1040,380]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Bạn đang xem dưới dạng khách' -Bounds '[40,420][1040,500]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng nhập' -Clickable $true -Bounds '[80,540][420,640]'))
                if ($st.LeaveResidualAfterLogout) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Buổi tôi quản lý' -Bounds '[40,680][500,740]'))
                }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Buổi Chơi`nTab 1 of 5" -Clickable $true -Bounds '[0,2200][216,2380]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tài Khoản`nTab 5 of 5" -Clickable $true -Bounds '[864,2200][1080,2380]'))
            }
            'account_guest' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Tài Khoản Của Tôi' -Bounds '[0,100][1080,200]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Bạn đang xem dưới dạng khách' -Bounds '[40,400][1040,480]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng Nhập / Đăng Ký' -Clickable $true -Bounds '[60,600][1020,720]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Buổi Chơi`nTab 1 of 5" -Clickable $true -Bounds '[0,2200][216,2380]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tài Khoản`nTab 5 of 5" -Clickable $true -Bounds '[864,2200][1080,2380]'))
            }
            'auth_login' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Đăng Nhập`nTab 1 of 3" -Clickable $true -Bounds '[0,200][360,300]'))
                [void]$nodes.Add((New-UiNodeXml -Hint 'Email' -ClassName 'android.widget.EditText' -Clickable $true -Bounds '[60,500][1020,620]'))
                [void]$nodes.Add((New-UiNodeXml -Hint 'Mật khẩu' -ClassName 'android.widget.EditText' -Clickable $true -Bounds '[60,660][1020,780]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng Nhập' -Clickable $true -Bounds '[60,840][1020,960]'))
            }
            'account_authed' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Owner A' -Bounds '[200,300][880,360]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'ownera@example.test' -Bounds '[200,380][880,440]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã xác thực' -Bounds '[400,460][680,520]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng xuất' -Clickable $true -Bounds '[60,900][1020,1020]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Buổi Chơi`nTab 1 of 5" -Clickable $true -Bounds '[0,2200][216,2380]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tài Khoản`nTab 5 of 5" -Clickable $true -Bounds '[864,2200][1080,2380]'))
            }
            'logout_dialog' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Xác Nhận Đăng Xuất' -Bounds '[140,800][940,880]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Hủy' -Clickable $true -Bounds '[420,1100][600,1200]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng Xuất' -Clickable $true -Bounds '[640,1100][900,1200]'))
            }
            'owner_home' {
                $statusChip = if ($st.Completed) { 'Đã kết thúc' } else { 'Đã công bố' }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Buổi tôi quản lý' -Bounds '[40,420][600,500]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'BH07 Android V2 lifecycle' -Clickable $true -Bounds '[40,560][760,640]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc $statusChip -Bounds '[780,560][1020,640]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Buổi Chơi`nTab 1 of 5" -Clickable $true -Bounds '[0,2200][216,2380]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tài Khoản`nTab 5 of 5" -Clickable $true -Bounds '[864,2200][1080,2380]'))
            }
            'session_detail' {
                $lc = if ($st.Completed) { 'Đã kết thúc' } elseif ($st.MemberPresent -or $st.GuestPresent -or $st.Started) { 'Đang diễn ra' } else { 'Đã công bố' }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chi tiết buổi chơi' -Bounds '[120,100][800,180]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'BH07 Android V2 lifecycle' -Bounds '[40,220][760,300]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc $lc -Bounds '[780,220][1020,300]'))
                if ($lc -ceq 'Đã công bố' -and (-not $st.OmitStartButton)) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Bắt đầu buổi chơi' -Clickable $true -Bounds '[40,400][520,500]'))
                }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tài chính & thu tiền`nChốt phí, chi phí, thu tiền, xác nhận thanh toán" -Clickable $true -Bounds '[40,620][1040,760]'))
                if ($lc -ceq 'Đã kết thúc') {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Tổng kết buổi`nSố có mặt, vắng và tổng hợp tài chính theo quyền" -Clickable $true -Bounds '[40,780][1040,920]'))
                }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Danh sách đăng ký' -Bounds '[40,960][600,1020]'))
                if ($st.ClippedSecondRow -and (-not $st.ScrolledRows)) {
                    # Clipped scenario: Guest A is fully visible top, Member A is partially clipped at bottom without button until scrolled
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[80,1060][400,1120]'))
                    $gStatus = if ($st.GuestPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $gStatus -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]'))
                    }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,2130][400,2170]'))
                } elseif ($st.SwappedPlayerOrder -or ($st.ClippedSecondRow -and $st.ScrolledRows)) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[80,1060][400,1120]'))
                    $gStatus = if ($st.GuestPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $gStatus -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]'))
                    }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,1360][400,1420]'))
                    $mStatus = if ($st.MemberPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $mStatus -Bounds '[80,1430][680,1490]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.MemberPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1500][300,1580]'))
                    }
                } else {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,1060][400,1120]'))
                    $mStatus = if ($st.MemberPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $mStatus -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.MemberPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]'))
                    }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[80,1360][400,1420]'))
                    $gStatus = if ($st.GuestPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $gStatus -Bounds '[80,1430][680,1490]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1500][300,1580]'))
                    }
                }
            }
            'session_finance' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Tài chính buổi' -Bounds '[120,100][700,180]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Trạng thái phí' -Bounds '[40,220][400,280]'))
                if (-not $st.Finalized) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chưa chốt phí' -Bounds '[700,220][1020,280]'))
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chốt phí' -Clickable $true -Bounds '[540,560][1020,660]'))
                } else {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đang hiệu lực' -Bounds '[700,220][1020,280]'))
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chốt lại phí' -Clickable $true -Bounds '[540,560][1020,660]'))
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Kết thúc buổi chơi' -Clickable $true -Enabled $true -Bounds '[40,700][1040,800]'))
                }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chi phí (200,000 VNĐ)' -Bounds '[40,900][600,960]'))
                if ($st.OfflineErrorVisible) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã xảy ra lỗi. Vui lòng thử lại sau.' -Bounds '[40,2100][1040,2200]'))
                }
            }
            'finalize_dialog' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Chốt phí' -Bounds '[140,700][940,780]'))
                [void]$nodes.Add((New-UiNodeXml -Hint 'Lý do *' -ClassName 'android.widget.EditText' -Clickable $true -Bounds '[140,820][940,960]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Xác nhận' -Clickable $true -Bounds '[640,1040][920,1140]'))
            }
            'confirm_complete_dialog' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Kết thúc buổi chơi' -Bounds '[140,760][940,840]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Huỷ' -Clickable $true -Bounds '[420,1100][600,1200]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đồng ý' -Clickable $true -Bounds '[640,1100][900,1200]'))
            }
            'session_summary' {
                $sumHeading = if ($st.MergedSummaryHeading) { "Tổng kết buổi`nSố có mặt, vắng và tổng hợp tài chính theo quyền" } else { 'Tổng kết buổi' }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc $sumHeading -Bounds '[120,100][700,180]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'BH07 Android V2 lifecycle' -Bounds '[40,220][760,300]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã kết thúc' -Bounds '[780,220][1020,300]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Tài chính tổng hợp' -Bounds '[40,800][600,880]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc '200,000 VNĐ' -Bounds '[700,900][1020,960]'))
            }
        }
        return (New-UiXml -Nodes $nodes.ToArray())
    }

    $adbRunner = {
        param([string[]]$FullArgs, [int]$TimeoutMs, [string]$ActionTag)
        [void]$state.AdbActions.Add($ActionTag)
        $sub = $FullArgs[2]
        if ($sub -ceq 'get-state') {
            return [pscustomobject]@{ ExitCode = 0; StdOut = 'device'; StdErr = '' }
        }
        if ($sub -ceq 'emu') {
            return [pscustomobject]@{ ExitCode = 0; StdOut = "$($state.DeviceAvdName)`nOK"; StdErr = '' }
        }
        if ($sub -ceq 'reverse') {
            $op = $FullArgs[3]
            if ($state.FailFinallyReverse -and $state.Completed -and (-not $state.LoggedIn)) {
                return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated final reverse failure' }
            }
            if ($op -ceq '--list') {
                if (-not [string]::IsNullOrEmpty($state.CustomReverseList)) {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = $state.CustomReverseList; StdErr = '' }
                }
                $out = if ($state.ReverseActive) { "UsbFfs tcp:54321 tcp:54321`n" } else { '' }
                return [pscustomobject]@{ ExitCode = 0; StdOut = $out; StdErr = '' }
            }
            if ($op -ceq '--remove') {
                $state.ReverseRemoveCalls++
                $state.ReverseActive = $false
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            $state.ReverseSetCalls++
            if ($state.ReverseSetCalls -ge $state.FailReverseRestoreCount) {
                return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated reverse failure' }
            }
            $state.ReverseActive = $true
            return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
        }
        if ($sub -ceq 'exec-out') {
            if ($state.OfflineSubmitted -and $state.LateOfflineFakeSuccess) {
                $state.OfflineErrorDumpsAfterSubmit++
                if ($state.OfflineErrorDumpsAfterSubmit -ge 2) {
                    $state.Completed = $true
                    $state.OfflineErrorVisible = $false
                    $state.Screen = 'session_detail'
                }
            }
            return [pscustomobject]@{ ExitCode = 0; StdOut = (& $renderScreenXml $state); StdErr = '' }
        }
        if ($sub -ceq 'shell') {
            $shCmd = $FullArgs[3]
            if ($shCmd -ceq 'getprop') {
                $prop = $FullArgs[4]
                if ($prop -ceq 'ro.kernel.qemu') {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = $state.DeviceQemu; StdErr = '' }
                }
                if ($prop -ceq 'ro.boot.qemu.avd_name' -or $prop -ceq 'ro.kernel.qemu.avd_name') {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = $state.DeviceAvdName; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            if ($shCmd -ceq 'pm' -and $FullArgs[4] -ceq 'path') {
                if ([string]::IsNullOrEmpty($state.DeviceApkPath)) {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = "package:$($state.DeviceApkPath)"; StdErr = '' }
            }
            if ($shCmd -ceq 'sha256sum') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = "$($state.DeviceApkSha256)  $($state.DeviceApkPath)"; StdErr = '' }
            }
            if ($shCmd -ceq 'pm' -and $FullArgs[4] -ceq 'clear') {
                $state.ClearCalls++
                $state.LoggedIn = $false
                $state.Screen = 'guest_home'
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'Success'; StdErr = '' }
            }
            if ($shCmd -ceq 'monkey') {
                $state.LaunchCalls++
                $state.Screen = if ($state.LoggedIn -and (-not $state.LoseAuthOnReopen)) { 'owner_home' } else { 'guest_home' }
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'Events injected: 1'; StdErr = '' }
            }
            if ($shCmd -ceq 'am' -and $FullArgs[4] -ceq 'force-stop') {
                $state.ForceStopCalls++
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            if ($shCmd -ceq 'rm') {
                if ($state.FailDumpCleanup) {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'rm denied' }
                }
                $state.LastDumpPath = ''
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            if ($shCmd -ceq 'sh' -or $shCmd -ceq 'test' -or $shCmd -ceq 'ls') {
                if ($state.FailDumpCleanup -or (-not [string]::IsNullOrEmpty($state.LastDumpPath))) {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = 'PRESENT'; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'ABSENT'; StdErr = '' }
            }
            if ($shCmd -ceq 'uiautomator') {
                $state.DumpCount++
                if ($FullArgs.Count -ge 6) {
                    $state.LastDumpPath = [string]$FullArgs[5]
                    [void]$state.DumpedPaths.Add([string]$FullArgs[5])
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($state.LastDumpPath)"; StdErr = '' }
            }
            if ($shCmd -ceq 'input') {
                $inOp = $FullArgs[4]
                if ($inOp -ceq 'text') {
                    [void]$state.TypedInputs.Add($FullArgs[5])
                    return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                }
                if ($inOp -ceq 'swipe') {
                    if ($state.ClippedSecondRow) {
                        $state.ScrolledRows = $true
                    }
                    return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                }
                if ($inOp -ceq 'tap') {
                    $x = [int]$FullArgs[5]
                    $y = [int]$FullArgs[6]
                    switch ($state.Screen) {
                        'guest_home' {
                            if ($x -ge 864 -and $y -ge 2200) { $state.Screen = 'account_guest' }
                        }
                        'account_guest' {
                            if ($x -le 216 -and $y -ge 2200) { $state.Screen = 'guest_home' }
                            elseif ($y -ge 600 -and $y -le 720) { $state.Screen = 'auth_login' }
                        }
                        'auth_login' {
                            if ($y -ge 840 -and $y -le 960) {
                                $state.LoggedIn = $true
                                $state.Screen = 'account_authed'
                            }
                        }
                        'account_authed' {
                            if ($x -le 216 -and $y -ge 2200) { $state.Screen = 'owner_home' }
                            elseif ($y -ge 900 -and $y -le 1020) { $state.Screen = 'logout_dialog' }
                        }
                        'logout_dialog' {
                            if ($x -ge 640 -and $y -ge 1100) {
                                $state.LoggedIn = $false
                                $state.Screen = 'account_guest'
                            }
                        }
                        'owner_home' {
                            if ($x -ge 864 -and $y -ge 2200) { $state.Screen = 'account_authed' }
                            elseif ($y -ge 560 -and $y -le 640) { $state.Screen = 'session_detail' }
                        }
                        'session_detail' {
                            if ($y -ge 400 -and $y -le 500) { $state.Started = $true }
                            elseif ($state.ClippedSecondRow -and $state.ScrolledRows) {
                                if ($y -ge 1200 -and $y -le 1280) { $state.GuestPresent = $true }
                                elseif ($y -ge 1500 -and $y -le 1580) { $state.MemberPresent = $true }
                            } elseif ($state.ClippedSecondRow) {
                                if ($y -ge 1200 -and $y -le 1280) { $state.GuestPresent = $true }
                            } elseif ($state.SwappedPlayerOrder) {
                                if ($y -ge 1200 -and $y -le 1280) { $state.GuestPresent = $true }
                                elseif ($y -ge 1500 -and $y -le 1580) { $state.MemberPresent = $true }
                            } else {
                                if ($y -ge 1200 -and $y -le 1280) { $state.MemberPresent = $true }
                                elseif ($y -ge 1500 -and $y -le 1580) { $state.GuestPresent = $true }
                            }
                            if ($y -ge 620 -and $y -le 760) { $state.Screen = 'session_finance' }
                            elseif ($y -ge 780 -and $y -le 920) { $state.Screen = 'session_summary' }
                        }
                        'session_finance' {
                            if (-not $state.Finalized -and $y -ge 560 -and $y -le 660) {
                                $state.Screen = 'finalize_dialog'
                            } elseif ($state.Finalized -and $y -ge 700 -and $y -le 800) {
                                if ($state.ThrowAfterOfflineRemove -and (-not $state.ReverseActive)) {
                                    throw 'Simulated sudden crash right after offline remove'
                                }
                                $state.Screen = 'confirm_complete_dialog'
                            }
                        }
                        'finalize_dialog' {
                            if ($y -ge 1040 -and $y -le 1140) {
                                $state.Finalized = $true
                                $state.Screen = 'session_finance'
                            }
                        }
                        'confirm_complete_dialog' {
                            if ($y -ge 1100 -and $x -ge 640) {
                                if ($state.ReverseActive) {
                                    $state.Completed = $true
                                    $state.MockDbStage = 'completed'
                                    $state.Screen = 'session_detail'
                                } else {
                                    $state.OfflineSubmitted = $true
                                    $state.OfflineErrorDumpsAfterSubmit = 0
                                    if ($state.OfflineFakeSuccess) {
                                        $state.Completed = $true
                                        $state.Screen = 'session_detail'
                                    } elseif ($state.OfflineNoError) {
                                        $state.OfflineErrorVisible = $false
                                        $state.Screen = 'session_finance'
                                    } else {
                                        $state.OfflineErrorVisible = $true
                                        $state.Screen = 'session_finance'
                                    }
                                }
                            }
                        }
                    }
                    return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                }
            }
        }
        return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = "Unhandled mock adb command: $sub" }
    }.GetNewClosure()

    $fixtureRunner = {
        param([string]$Action, [string]$FixtureLabel, [string]$FixtureScript, [string]$WorkDir, [int]$TimeoutMs, [string[]]$ExtraArgs = @())
        $stage = if ($Action -ceq 'completed') { 'completed' } else { 'offline' }
        return (Invoke-FixtureWithMockDocker -Workspace $Workspace -Action $Action -FixtureLabel $FixtureLabel -MockDbStage $stage -ExtraArgs $ExtraArgs)
    }.GetNewClosure()

    return [pscustomobject]@{
        State         = $state
        AdbRunner     = $adbRunner
        FixtureRunner = $fixtureRunner
        SleepBlock    = { param([int]$ms) }
    }
}

try {
    Invoke-Control 'android_cli_params_dryrun_and_guards' {
        $dryRes = Invoke-PwshScript -ScriptPath $runScriptPath -Arguments @('-DryRun')
        Assert-Equal $dryRes.ExitCode 0 "DryRun exits 0 (stdout=$($dryRes.StdOut))"
        Assert-Equal $dryRes.StdErr '' "DryRun stderr empty"
        $plan = $dryRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $plan['ok'] $true "DryRun ok=true"
        Assert-Equal $plan['dry_run'] $true "DryRun dry_run=true"
        Assert-Equal $plan['fixture_label'] 'android' "DryRun default fixture_label"
        Assert-Equal $plan['planned_reverse_spec'] 'tcp:54321' "DryRun planned_reverse_spec"
        Assert-True (-not $dryRes.StdOut.Contains('bh07-http-pass-123456')) "DryRun never exposes password"
        Assert-True ($null -ne $plan['declared_limits']['offline_simulation']) "DryRun declares offline simulation limit"
        Assert-True ($null -ne $plan['declared_limits']['device_scope']) "DryRun declares emulator scope limit"

        $badCases = @(
            @{ Argv = @('-FixtureLabel', '', '-DryRun'); Expected = 'GUARD_MISSING_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'firefox-r1', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r0', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r10', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-Label', 'BAD_LABEL', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-OutDir', '.build/bh07-android-lifecycle', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-OutDir', 'scripts/outside', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-PackageName', 'com.other.app', '-DryRun'); Expected = 'GUARD_INVALID_PACKAGE' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-DryRun', '--bogus'); Expected = 'GUARD_UNEXPECTED_ARGS' }
        )
        foreach ($bc in $badCases) {
            $r = Invoke-PwshScript -ScriptPath $runScriptPath -Arguments $bc.Argv
            Assert-Equal $r.ExitCode 1 "Bad CLI args ($($bc.Expected)) exit 1"
            $errObj = $r.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $errObj['error'] $bc.Expected "Bad CLI error code"
        }
    }

    Invoke-Control 'android_ui_xml_parse_multiline_entities_and_bounds' {
        $xml = New-UiXml -Nodes @(
            (New-UiNodeXml -ContentDesc "Tài Khoản`nTab 5 of 5" -Clickable $true -Bounds '[864,2200][1080,2380]'),
            (New-UiNodeXml -ContentDesc "Tài chính & thu tiền`nChốt phí, <test> ""quoted"" 'single'" -Clickable $true -Bounds '[100,200][500,320]'),
            (New-UiNodeXml -ContentDesc 'Kết thúc buổi chơi' -Clickable $true -Enabled $false -Bounds '[40,700][1040,800]'),
            (New-UiNodeXml -ContentDesc 'ZeroArea' -Bounds '[100,200][100,300]')
        )
        $tree = Parse-AndroidUiXml -XmlText $xml
        Assert-Equal $tree.NodeCount 4 "Parsed 4 nodes"
        Assert-Equal $tree.Nodes[0].ContentDesc "Tài Khoản`nTab 5 of 5" "Decoded &#10; multiline content-desc"
        Assert-Equal $tree.Nodes[1].ContentDesc "Tài chính & thu tiền`nChốt phí, <test> ""quoted"" 'single'" "Decoded XML entities"
        Assert-Equal $tree.Nodes[1].Bounds.center_x 300 "CenterX"
        Assert-Equal $tree.Nodes[1].Bounds.center_y 260 "CenterY"
        Assert-Equal $tree.Nodes[2].Enabled $false "Disabled state preserved"
        Assert-Equal $tree.Nodes[3].Bounds.bounds_valid $false "Zero-area bounds invalid"

        foreach ($badXml in @('', '<notHierarchy/>', '<hierarchy><node', '<!DOCTYPE foo><hierarchy/>')) {
            $threw = $false
            try {
                $null = Parse-AndroidUiXml -XmlText $badXml
            } catch {
                $threw = $true
                Assert-Equal (Get-AndroidUiErrorCode -Exception $_.Exception) 'UI_XML_PARSE_FAILED' "Malformed/DTD XML fails with UI_XML_PARSE_FAILED"
            }
            Assert-True $threw "Expected Parse-AndroidUiXml to fail"
        }
    }

    Invoke-Control 'android_ui_node_lookup_exact_regex_missing_ambiguous_disabled' {
        $xml = New-UiXml -Nodes @(
            (New-UiNodeXml -ContentDesc "Đăng Nhập`nTab 1 of 3" -Clickable $true -Bounds '[0,200][360,300]'),
            (New-UiNodeXml -ContentDesc 'Đăng Nhập' -Clickable $true -Bounds '[60,840][1020,960]'),
            (New-UiNodeXml -ContentDesc 'Member A' -Bounds '[40,1000][400,1060]'),
            (New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[40,1100][260,1180]'),
            (New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[40,1300][400,1360]'),
            (New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[40,1400][260,1480]'),
            (New-UiNodeXml -ContentDesc 'Kết thúc buổi chơi' -Clickable $true -Enabled $false -Bounds '[40,1600][1040,1700]')
        )
        $tree = Parse-AndroidUiXml -XmlText $xml

        $exactBtn = Find-AndroidUiNode -UiTree $tree -ExactContentDesc 'Đăng Nhập' -TargetTag 'submit'
        Assert-Equal $exactBtn.Bounds.top 840 "Exact match ignores multiline tab node"

        $tabNode = Find-AndroidUiNode -UiTree $tree -RegexContentDesc '^Đăng Nhập(?:\r?\n|$)' -AllowMultiple -PickIndex 0
        Assert-Equal $tabNode.Bounds.top 200 "Regex match picks tab node"

        $guestCheckin = Find-AndroidUiNode -UiTree $tree -ExactContentDesc 'Có mặt' -MinTop 1300 -TargetTag 'guest_checkin'
        Assert-Equal $guestCheckin.Bounds.top 1400 "Y-scoped lookup picks Guest A button"

        # Missing node => UI_NODE_NOT_FOUND
        $missCode = ''
        try {
            $null = Find-AndroidUiNode -UiTree $tree -ExactContentDesc 'Khong ton tai' -TargetTag 'missing'
        } catch {
            $missCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $missCode 'UI_NODE_NOT_FOUND' "Missing node fixed error code"

        # Ambiguous node => UI_NODE_AMBIGUOUS
        $ambCode = ''
        try {
            $null = Find-AndroidUiNode -UiTree $tree -ExactContentDesc 'Có mặt' -TargetTag 'checkin'
        } catch {
            $ambCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $ambCode 'UI_NODE_AMBIGUOUS' "Ambiguous node fixed error code"

        # Disabled node => UI_NODE_DISABLED
        $disCode = ''
        try {
            $null = Find-AndroidUiNode -UiTree $tree -ExactContentDesc 'Kết thúc buổi chơi' -RequireEnabled -TargetTag 'complete'
        } catch {
            $disCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $disCode 'UI_NODE_DISABLED' "Disabled node fixed error code"
    }

    Invoke-Control 'android_ui_input_text_escaping_and_privacy' {
        Assert-Equal (Format-AndroidInputTextArg -Text 'ownera@example.test') "'ownera@example.test'" "Email escaping"
        Assert-Equal (Format-AndroidInputTextArg -Text 'BH07 V2 Android') "'BH07%sV2%sAndroid'" "Space -> %s"
        Assert-Equal (Format-AndroidInputTextArg -Text "a b'c&d`$e;f(g)`"h") "'a%sb'\''c&d`$e;f(g)`"h'" "POSIX single-quote + special chars"

        foreach ($badText in @('', "line1`nline2", "tab`tval", 'Tiếng Việt', '100%')) {
            $code = ''
            try {
                $null = Format-AndroidInputTextArg -Text $badText
            } catch {
                $code = Get-AndroidUiErrorCode -Exception $_.Exception
            }
            Assert-Equal $code 'UI_INVALID_INPUT_TEXT' "Invalid input rejected"
        }

        $canarySecret = 'CANARY_PRIVATE_PASS_7766'
        $errMsg = ''
        try {
            Send-AndroidText -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -Text $canarySecret -FieldTag 'password' -Sensitive -InjectedAdbRunner ({
                param($fa, $t, $tag)
                Assert-True (-not $tag.Contains($canarySecret)) "ActionTag redacts secret"
                return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated failure' }
            })
        } catch {
            $errMsg = $_.Exception.Message
        }
        Assert-True (-not $errMsg.Contains($canarySecret)) "Exception message never leaks secret"
        Assert-Equal (Get-AndroidUiErrorCode -Exception ([System.InvalidOperationException]::new($errMsg))) 'UI_ADB_COMMAND_FAILED' "Fixed adb failure code"
    }

    Invoke-Control 'android_ui_wait_deadline_and_forbidden_state' {
        $script:pollAttempts = 0
        $waitOk = Wait-AndroidUiCondition -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 2000 -PollIntervalMs 50 -WaitTag 'ready' -SleepBlock ({ param($m) }) -InjectedAdbRunner ({
            param($fa, $t, $tag)
            if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = 'ok'; StdErr = '' } }
            $script:pollAttempts++
            $label = if ($script:pollAttempts -ge 3) { 'READY_NOW' } else { 'LOADING' }
            return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc $label -Bounds '[0,0][100,100]'))); StdErr = '' }
        }) -Condition ({
            param($t)
            Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'READY_NOW'
        })
        Assert-Equal $script:pollAttempts 3 "Succeeded on 3rd poll"
        Assert-True $waitOk.Result "Condition returned true"

        $forbCode = ''
        try {
            $null = Wait-AndroidUiCondition -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 2000 -PollIntervalMs 50 -WaitTag 'offline' -ForbiddenTag 'fake_ok' -SleepBlock ({ param($m) }) -InjectedAdbRunner ({
                param($fa, $t, $tag)
                if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = 'ok'; StdErr = '' } }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'Đã kết thúc' -Bounds '[0,0][100,100]'))); StdErr = '' }
            }) -ForbiddenCondition ({
                param($t)
                Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã kết thúc'
            }) -Condition ({ param($t) $false })
        } catch {
            $forbCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $forbCode 'UI_FORBIDDEN_STATE' "Forbidden state triggers UI_FORBIDDEN_STATE"

        $toCode = ''
        try {
            $null = Wait-AndroidUiCondition -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 150 -PollIntervalMs 50 -WaitTag 'never' -InjectedAdbRunner ({
                param($fa, $t, $tag)
                if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = 'ok'; StdErr = '' } }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'STILL_WAITING' -Bounds '[0,0][100,100]'))); StdErr = '' }
            }) -Condition ({ param($t) $false })
        } catch {
            $toCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $toCode 'UI_WAIT_TIMEOUT' "Deadline triggers UI_WAIT_TIMEOUT"
    }

    Invoke-Control 'android_fixture_preflight_collision_and_gate_controls' {
        $ws = New-MockAndroidWorkspace -Name 'fx-gates'

        # Invalid label rejected
        $badLbl = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'seed' -FixtureLabel 'firefox-r1'
        Assert-True ($badLbl.ExitCode -ne 0) "Fixture rejects non-android label"

        # Clean seed succeeds without raw UUID on stdout
        $seedRes = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'seed' -FixtureLabel 'android-r1'
        Assert-Equal $seedRes.ExitCode 0 "Seed exits 0 ($($seedRes.StdErr))"
        Assert-True (-not ($seedRes.StdOut -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "Fixture seed stdout omits raw UUID"
        $seedJson = $seedRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $seedJson['seed'] 'PASS' "Seed PASS"
        Assert-Equal $seedJson['title'] 'BH07 Android V2 lifecycle' "Independent non-ID title"

        # Preflight refuses duplicate label reuse
        $dupSeed = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'seed' -FixtureLabel 'android-r1'
        Assert-True ($dupSeed.ExitCode -ne 0) "Preflight refuses duplicate label"

        # Offline gate PASS (0/0/0) and Completed gate PASS (1/1/1)
        $offPass = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'offline' -FixtureLabel 'android-r1' -MockDbStage 'offline'
        Assert-Equal $offPass.ExitCode 0 "Offline gate PASS"
        $compPass = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'completed' -FixtureLabel 'android-r1' -MockDbStage 'completed'
        Assert-Equal $compPass.ExitCode 0 "Completed gate PASS"

        # Cleanup PASS
        $clnPass = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $clnPass.ExitCode 0 "Cleanup PASS"
        $clnObj = $clnPass.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $clnObj['verified_absent'] $true "Cleanup verified_absent"

        # DB title collision preflight fails closed
        $wsCol = New-MockAndroidWorkspace -Name 'fx-col' -DbConfig @{ title_collision_count = 1 }
        $colRes = Invoke-FixtureWithMockDocker -Workspace $wsCol -Action 'seed' -FixtureLabel 'android-r2'
        Assert-True ($colRes.ExitCode -ne 0) "DB title collision refuses seed"

        # Offline gate with complete_operations=1 fails closed
        $wsBadOff = New-MockAndroidWorkspace -Name 'fx-badoff' -DbConfig @{ offline_complete_operations = 1 }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsBadOff -Action 'seed' -FixtureLabel 'android-r3').ExitCode 0 "Seed android-r3"
        $badOffRes = Invoke-FixtureWithMockDocker -Workspace $wsBadOff -Action 'offline' -FixtureLabel 'android-r3' -MockDbStage 'offline'
        Assert-True ($badOffRes.ExitCode -ne 0) "Offline gate fails when operation=1"

        # Completed gate with !=1 (0 and 2) fails closed
        $wsComp0 = New-MockAndroidWorkspace -Name 'fx-comp0' -DbConfig @{ completed_operations_count = 0; completed_audits_count = 0; completed_matched_pairs = 0 }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsComp0 -Action 'seed' -FixtureLabel 'android-r4').ExitCode 0 "Seed android-r4"
        Assert-True ((Invoke-FixtureWithMockDocker -Workspace $wsComp0 -Action 'completed' -FixtureLabel 'android-r4' -MockDbStage 'completed').ExitCode -ne 0) "Completed gate fails when 0"

        $wsComp2 = New-MockAndroidWorkspace -Name 'fx-comp2' -DbConfig @{ completed_operations_count = 2 }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsComp2 -Action 'seed' -FixtureLabel 'android-r5').ExitCode 0 "Seed android-r5"
        Assert-True ((Invoke-FixtureWithMockDocker -Workspace $wsComp2 -Action 'completed' -FixtureLabel 'android-r5' -MockDbStage 'completed').ExitCode -ne 0) "Completed gate fails when 2"

        # Cleanup refuses unowned row
        $wsUnowned = New-MockAndroidWorkspace -Name 'fx-unowned'
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsUnowned -Action 'seed' -FixtureLabel 'android-r6').ExitCode 0 "Seed android-r6"
        $stJson = [System.IO.File]::ReadAllText($wsUnowned.StatePath) | ConvertFrom-Json -AsHashtable
        $stJson['force_unowned'] = $true
        [System.IO.File]::WriteAllText($wsUnowned.StatePath, ($stJson | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Assert-True ((Invoke-FixtureWithMockDocker -Workspace $wsUnowned -Action 'cleanup' -FixtureLabel 'android-r6').ExitCode -ne 0) "Cleanup refuses unowned row"
    }

    Invoke-Control 'android_e2e_clean_pass_with_mock_adb_and_mock_docker' {
        $ws = New-MockAndroidWorkspace -Name 'e2e-pass'
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-pass' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 5000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock

        Assert-Equal $res.ExitCode 0 "Clean E2E exits 0 (case_error=$($res.Receipt['case_error']), cleanup=$($res.Receipt['cleanup'] | ConvertTo-Json -Compress))"
        Assert-Equal $res.Receipt['verdict'] 'PASS' "Verdict PASS"
        Assert-Equal $res.Receipt['steps']['step_a']['status'] 'PASS' "Step a PASS"
        Assert-Equal $res.Receipt['steps']['step_b']['status'] 'PASS' "Step b PASS"
        Assert-Equal $res.Receipt['steps']['step_c']['status'] 'PASS' "Step c PASS"
        Assert-Equal $res.Receipt['steps']['step_d']['status'] 'PASS' "Step d PASS"
        Assert-Equal $res.Receipt['steps']['step_e']['status'] 'PASS' "Step e PASS"
        Assert-Equal $res.Receipt['steps']['step_f']['status'] 'PASS' "Step f PASS"
        Assert-Equal $res.Receipt['gates']['offline']['counts']['complete_operations'] 0 "Offline ops=0"
        Assert-Equal $res.Receipt['gates']['completed']['counts']['complete_operations'] 1 "Completed ops=1"
        Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"
        Assert-Equal $res.Receipt['cleanup']['fixture_verified_absent'] $true "Fixture verified absent"
        Assert-True $mock.State.ReverseActive "adb reverse restored"
        Assert-Equal $mock.State.ReverseRemoveCalls 1 "adb reverse removed once"
        Assert-True ($mock.State.ForceStopCalls -ge 1) "force-stop ran"
    }

    Invoke-Control 'android_e2e_node_not_found_fails_with_fixed_code_and_runs_cleanup' {
        $ws = New-MockAndroidWorkspace -Name 'e2e-missing-node'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OmitStartButton = $true }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-miss' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 250 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock

        Assert-Equal $res.ExitCode 2 "Missing node exits 2 FAIL"
        Assert-Equal $res.Receipt['verdict'] 'FAIL' "Verdict FAIL"
        Assert-Equal $res.Receipt['case_error'] 'UI_WAIT_TIMEOUT' "Missing required node times out with fixed UI_WAIT_TIMEOUT"
        Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup still passes on FAIL"
        Assert-Equal $res.Receipt['cleanup']['fixture_verified_absent'] $true "Fixture cleaned up after FAIL"
        Assert-True $mock.State.ReverseActive "Reverse intact after FAIL"
    }

    Invoke-Control 'android_e2e_offline_fake_success_and_missing_error_fail_exit_2' {
        $ws1 = New-MockAndroidWorkspace -Name 'e2e-fake-ok'
        $mock1 = New-MockAndroidAppHarness -Workspace $ws1 -Behavior @{ OfflineFakeSuccess = $true }
        $res1 = Invoke-AndroidLifecycleRun -RepoRoot $ws1.Root -FixtureLabel 'android-r1' -Label 'ctrl-fake' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock1.AdbRunner -InjectedFixtureRunner $mock1.FixtureRunner -InjectedSleepBlock $mock1.SleepBlock
        Assert-Equal $res1.ExitCode 2 "Offline fake success exits 2"
        Assert-Equal $res1.Receipt['case_error'] 'OFFLINE_FAKE_SUCCESS' "Exact OFFLINE_FAKE_SUCCESS code"
        Assert-Equal $res1.Receipt['cleanup']['cleanup_ok'] $true "Cleanup restored reverse and deleted fixture"
        Assert-True $mock1.State.ReverseActive "Reverse restored in finally"

        $ws2 = New-MockAndroidWorkspace -Name 'e2e-no-err'
        $mock2 = New-MockAndroidAppHarness -Workspace $ws2 -Behavior @{ OfflineNoError = $true }
        $res2 = Invoke-AndroidLifecycleRun -RepoRoot $ws2.Root -FixtureLabel 'android-r1' -Label 'ctrl-noerr' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 250 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock2.AdbRunner -InjectedFixtureRunner $mock2.FixtureRunner -InjectedSleepBlock $mock2.SleepBlock
        Assert-Equal $res2.ExitCode 2 "Offline missing error exits 2"
        Assert-Equal $res2.Receipt['case_error'] 'OFFLINE_ERROR_MISSING' "Exact OFFLINE_ERROR_MISSING code"
        Assert-Equal $res2.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok after missing error"
    }

    Invoke-Control 'android_e2e_offline_gate_has_operation_fails_exit_2' {
        $ws = New-MockAndroidWorkspace -Name 'e2e-offgate-op1' -DbConfig @{ offline_complete_operations = 1 }
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-offop1' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
        Assert-Equal $res.ExitCode 2 "Offline gate operation=1 exits 2"
        Assert-Equal $res.Receipt['case_error'] 'GATE_NONZERO_EXIT' "Offline gate nonzero detected"
        Assert-Equal $res.Receipt['steps']['step_d']['attempted'] $false "Stopped before step d"
        Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup always ran"
        Assert-True $mock.State.ReverseActive "Reverse restored in finally"
    }

    Invoke-Control 'android_e2e_completed_gate_count_not_1_fails_exit_2' {
        foreach ($badCount in @(0, 2)) {
            $ws = New-MockAndroidWorkspace -Name "e2e-comp-$badCount" -DbConfig @{ completed_operations_count = $badCount }
            $mock = New-MockAndroidAppHarness -Workspace $ws
            $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label "ctrl-c$badCount" -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
            Assert-Equal $res.ExitCode 2 "Completed ops=$badCount exits 2"
            Assert-Equal $res.Receipt['case_error'] 'GATE_NONZERO_EXIT' "Completed gate nonzero detected for $badCount"
            Assert-Equal $res.Receipt['steps']['step_e']['attempted'] $false "Stopped before step e"
            Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok for completed=$badCount"
        }
    }

    Invoke-Control 'android_e2e_reopen_lost_session_and_logout_residual_fail_exit_2' {
        $ws1 = New-MockAndroidWorkspace -Name 'e2e-reopen-lost'
        $mock1 = New-MockAndroidAppHarness -Workspace $ws1 -Behavior @{ LoseAuthOnReopen = $true }
        $res1 = Invoke-AndroidLifecycleRun -RepoRoot $ws1.Root -FixtureLabel 'android-r1' -Label 'ctrl-reopen' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock1.AdbRunner -InjectedFixtureRunner $mock1.FixtureRunner -InjectedSleepBlock $mock1.SleepBlock
        Assert-Equal $res1.ExitCode 2 "Lost session on reopen exits 2"
        Assert-Equal $res1.Receipt['case_error'] 'REOPEN_NOT_LOGGED_IN' "Exact REOPEN_NOT_LOGGED_IN code"
        Assert-Equal $res1.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"

        $ws2 = New-MockAndroidWorkspace -Name 'e2e-logout-res'
        $mock2 = New-MockAndroidAppHarness -Workspace $ws2 -Behavior @{ LeaveResidualAfterLogout = $true }
        $res2 = Invoke-AndroidLifecycleRun -RepoRoot $ws2.Root -FixtureLabel 'android-r1' -Label 'ctrl-logout' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock2.AdbRunner -InjectedFixtureRunner $mock2.FixtureRunner -InjectedSleepBlock $mock2.SleepBlock
        Assert-Equal $res2.ExitCode 2 "Residual data after logout exits 2"
        Assert-Equal $res2.Receipt['case_error'] 'LOGOUT_RESIDUAL_DATA' "Exact LOGOUT_RESIDUAL_DATA code"
        Assert-Equal $res2.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"
    }

    Invoke-Control 'android_e2e_cleanup_always_restores_reverse_and_blocks_pass_on_cleanup_fail' {
        # Case A: crash immediately after removing adb reverse => finally restores reverse & cleans fixture
        $wsA = New-MockAndroidWorkspace -Name 'e2e-crash-offline'
        $mockA = New-MockAndroidAppHarness -Workspace $wsA -Behavior @{ ThrowAfterOfflineRemove = $true }
        $resA = Invoke-AndroidLifecycleRun -RepoRoot $wsA.Root -FixtureLabel 'android-r1' -Label 'ctrl-crash' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockA.AdbRunner -InjectedFixtureRunner $mockA.FixtureRunner -InjectedSleepBlock $mockA.SleepBlock
        Assert-Equal $resA.ExitCode 1 "Mid-offline crash exits 1 ERROR"
        Assert-True $mockA.State.ReverseActive "finally restored reverse after mid-offline crash"
        Assert-Equal $resA.Receipt['cleanup']['reverse_restored'] $true "reverse_restored=true"
        Assert-Equal $resA.Receipt['cleanup']['fixture_verified_absent'] $true "fixture cleaned after mid-offline crash"

        # Case B: all steps pass, but final reverse restore fails => verdict becomes ERROR exit 1 (never PASS)
        $wsB = New-MockAndroidWorkspace -Name 'e2e-rev-fail'
        $mockB = New-MockAndroidAppHarness -Workspace $wsB -Behavior @{ FailFinallyReverse = $true }
        $resB = Invoke-AndroidLifecycleRun -RepoRoot $wsB.Root -FixtureLabel 'android-r1' -Label 'ctrl-revfail' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockB.AdbRunner -InjectedFixtureRunner $mockB.FixtureRunner -InjectedSleepBlock $mockB.SleepBlock
        Assert-Equal $resB.ExitCode 1 "Failed final reverse restore blocks PASS and exits 1"
        Assert-Equal $resB.Receipt['verdict'] 'ERROR' "Verdict ERROR on reverse restore failure"
        Assert-Equal $resB.Receipt['cleanup']['cleanup_ok'] $false "cleanup_ok=false"

        # Case C: all steps pass, but fixture cleanup fails => verdict ERROR exit 1
        $wsC = New-MockAndroidWorkspace -Name 'e2e-cln-fail' -DbConfig @{ cleanup_fail_sql = $true }
        $mockC = New-MockAndroidAppHarness -Workspace $wsC
        $resC = Invoke-AndroidLifecycleRun -RepoRoot $wsC.Root -FixtureLabel 'android-r1' -Label 'ctrl-clnfail' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockC.AdbRunner -InjectedFixtureRunner $mockC.FixtureRunner -InjectedSleepBlock $mockC.SleepBlock
        Assert-Equal $resC.ExitCode 1 "Failed fixture cleanup blocks PASS and exits 1"
        Assert-Equal $resC.Receipt['verdict'] 'ERROR' "Verdict ERROR on cleanup failure"
        Assert-Equal $resC.Receipt['cleanup']['cleanup_ok'] $false "cleanup_ok=false"
    }

    Invoke-Control 'android_e2e_redaction_no_private_canaries_in_receipt_or_logs' {
        $canaryPass = 'CANARY_PASS_SECRET_9911'
        $canaryXml = 'CANARY_XML_NODE_VALUE_8822_aaaaaaaa-1111-4111-8111-111111111111'
        $ws = New-MockAndroidWorkspace -Name 'e2e-redact'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ PrivateCanaryInXml = $canaryXml }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-redact' -OutDir '.build/out-redact' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword $canaryPass -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock

        Assert-Equal $res.ExitCode 0 "Redaction control run exits 0"
        $receiptFile = Join-Path $ws.Root $res.Receipt['receipt_path']
        Assert-True (Test-Path -LiteralPath $receiptFile -PathType Leaf) "Receipt file written"
        $receiptRaw = [System.IO.File]::ReadAllText($receiptFile, [System.Text.UTF8Encoding]::new($false))
        Assert-True (-not $receiptRaw.Contains($canaryPass)) "Receipt does not contain password canary"
        Assert-True (-not $receiptRaw.Contains($canaryXml)) "Receipt does not contain XML canary"
        Assert-True (-not $receiptRaw.Contains('ownera@example.test')) "Receipt does not contain raw owner email"
        Assert-True (-not ($receiptRaw -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "Receipt contains zero raw UUIDs"

        # Check all non-ownership output artifacts under .build/bh07-android-lifecycle also lack raw UUIDs
        $lcFiles = @(Get-ChildItem -LiteralPath (Join-Path $ws.Root '.build\bh07-android-lifecycle') -File | Where-Object { $_.Name -notlike '*-ownership.json' })
        foreach ($lf in $lcFiles) {
            $txt = [System.IO.File]::ReadAllText($lf.FullName, [System.Text.UTF8Encoding]::new($false))
            Assert-True (-not ($txt -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "Redacted fixture file $($lf.Name) has zero raw UUIDs"
        }

        # Direct negative check on Assert-TextRedacted
        $caughtLeak = $false
        try {
            Assert-TextRedacted -Text '{"sid":"11111111-2222-4333-8444-555555555555"}' -Canaries @($canaryPass)
        } catch {
            $caughtLeak = $true
        }
        Assert-True $caughtLeak "Assert-TextRedacted catches raw UUID"
    }

    Invoke-Control 'android_isolated_single_line_mutants' {
        $tokens = $null; $errors = $null
        $runAst = [System.Management.Automation.Language.Parser]::ParseFile($runScriptPath, [ref]$tokens, [ref]$errors)
        $uiAst = [System.Management.Automation.Language.Parser]::ParseFile($uiLibPath, [ref]$tokens, [ref]$errors)

        $invokeRunAst = $runAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-AndroidLifecycleRun' }, $true)
        $findNodesAst = $uiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Find-AndroidUiNodes' }, $true)
        $getDumpAst = $uiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-AndroidUiDump' }, $true)

        # Mutant M1: Drop OFFLINE_FAKE_SUCCESS forbidden condition check in step (c) (including late fake success after error)
        $m1Pat = 'if\s*\(&\s*\$testOfflineForbidden\s+\$(?:lastSampleTree|preReconnectTree)\)\s*\{\s*Fail-LifecycleCheck\s*''OFFLINE_FAKE_SUCCESS''[^\}]+\}'
        Assert-Equal ([regex]::Matches($invokeRunAst.Extent.Text, $m1Pat)).Count 2 "Exact two OFFLINE_FAKE_SUCCESS checks in offline window and pre-reconnect"
        $m1Text = ($invokeRunAst.Extent.Text -replace 'function\s+Invoke-AndroidLifecycleRun', 'function Invoke-AndroidLifecycleRunMut1') -replace $m1Pat, 'if ($false) { }'
        . ([scriptblock]::Create($m1Text))
        $wsM1 = New-MockAndroidWorkspace -Name 'mut-m1'
        $mockM1 = New-MockAndroidAppHarness -Workspace $wsM1 -Behavior @{ LateOfflineFakeSuccess = $true; MergedSummaryHeading = $true }
        $resM1 = Invoke-AndroidLifecycleRunMut1 -RepoRoot $wsM1.Root -FixtureLabel 'android-r1' -Label 'mut1' -OutDir '.build/out-mut' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 1000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockM1.AdbRunner -InjectedFixtureRunner $mockM1.FixtureRunner -InjectedSleepBlock $mockM1.SleepBlock
        Assert-True ($resM1.Receipt['case_error'] -cne 'OFFLINE_FAKE_SUCCESS') "Mutant M1 lost OFFLINE_FAKE_SUCCESS classification"

        # Mutant M2: Relax label validation in Invoke-AndroidLifecycleRun to accept firefox-r1
        $m2Pat = 'if\s*\(-not\s*\(Test-AndroidFixtureLabel\s*-Value\s*\$FixtureLabel\)\)\s*\{'
        Assert-Equal ([regex]::Matches($invokeRunAst.Extent.Text, $m2Pat)).Count 1 "Exact single Test-AndroidFixtureLabel guard"
        $m2Text = ($invokeRunAst.Extent.Text -replace 'function\s+Invoke-AndroidLifecycleRun', 'function Invoke-AndroidLifecycleRunMut2') -replace $m2Pat, 'if ($false) {'
        . ([scriptblock]::Create($m2Text))
        $wsM2 = New-MockAndroidWorkspace -Name 'mut-m2'
        $resM2 = Invoke-AndroidLifecycleRunMut2 -RepoRoot $wsM2.Root -FixtureLabel 'firefox-r1' -Label 'mut2' -OutDir '.build/out-mut' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 5000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$true
        Assert-Equal $resM2.ExitCode 0 "Mutant M2 falsely accepted invalid label firefox-r1"

        # Mutant M3: Drop finally reverse restoration block => leaves reverse removed after offline crash
        $m3Pat = 'if\s*\(\$initialReverse54321Present\)\s*\{\s*Set-AndroidReverse54321[^\}]+\}\s*else\s*\{[\s\S]*?Remove-AndroidReverse54321[^\}]+\}\s*\}'
        Assert-Equal ([regex]::Matches($invokeRunAst.Extent.Text, $m3Pat)).Count 1 "Exact single finally reverse restore block"
        $m3Text = ($invokeRunAst.Extent.Text -replace 'function\s+Invoke-AndroidLifecycleRun', 'function Invoke-AndroidLifecycleRunMut3') -replace $m3Pat, ''
        . ([scriptblock]::Create($m3Text))
        $wsM3 = New-MockAndroidWorkspace -Name 'mut-m3'
        $mockM3 = New-MockAndroidAppHarness -Workspace $wsM3 -Behavior @{ ThrowAfterOfflineRemove = $true }
        $resM3 = Invoke-AndroidLifecycleRunMut3 -RepoRoot $wsM3.Root -FixtureLabel 'android-r1' -Label 'mut3' -OutDir '.build/out-mut' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 1000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockM3.AdbRunner -InjectedFixtureRunner $mockM3.FixtureRunner -InjectedSleepBlock $mockM3.SleepBlock
        Assert-Equal $resM3.ExitCode 1 "Mutant M3 crash exited 1"
        Assert-True (-not $mockM3.State.ReverseActive) "Mutant M3 left adb reverse removed after crash"

        # Mutant M4a & M4b: Relax offline expected_done=0 assertion AND strip SQL composite actor/op filter
        $fxSrc = [System.IO.File]::ReadAllText($fixtureScriptPath, [System.Text.UTF8Encoding]::new($false))
        $m4Line = "    expected_done = 0 if action == 'offline' else 1"
        Assert-True $fxSrc.Contains($m4Line) "Exact single expected_done threshold line in fixture"
        $wsM4a = New-MockAndroidWorkspace -Name 'mut-m4a' -DbConfig @{ offline_complete_operations = 1; offline_completed_audits = 1 }
        [System.IO.File]::WriteAllText((Join-Path $wsM4a.ScriptsDir 'android_lifecycle_fixture.py'), $fxSrc.Replace($m4Line, '    expected_done = 1'), [System.Text.UTF8Encoding]::new($false))
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsM4a -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed mut-m4a"
        $m4aOff = Invoke-FixtureWithMockDocker -Workspace $wsM4a -Action 'offline' -FixtureLabel 'android-r1' -MockDbStage 'offline'
        Assert-Equal $m4aOff.ExitCode 0 "Mutant M4a falsely passed offline gate when complete_operations=1 & completed_audits=1"

        $sqlFilterLine = 'AND o.actor_user_id = sma.actor_user_id'
        Assert-True $fxSrc.Contains($sqlFilterLine) "Composite actor filter present in fixture SQL"
        $wsM4b = New-MockAndroidWorkspace -Name 'mut-m4b' -DbConfig @{ sibling_collision = $true }
        [System.IO.File]::WriteAllText((Join-Path $wsM4b.ScriptsDir 'android_lifecycle_fixture.py'), $fxSrc.Replace($sqlFilterLine, ''), [System.Text.UTF8Encoding]::new($false))
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsM4b -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed mut-m4b"
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsM4b -Action 'cleanup' -FixtureLabel 'android-r1').ExitCode 0 "Run cleanup on mut-m4b"
        $stM4b = [System.IO.File]::ReadAllText($wsM4b.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-True ((@($stM4b['operation_requests'])).Count -lt 3) "Mutant M4b dropping composite actor_user_id SQL filter corrupted sibling rows"

        # Mutant M5: Replace exact match (-ceq) with substring match (.Contains) in Find-AndroidUiNodes
        $m5Pat = 'if\s*\(\$useExact\s*-and\s*\(\$val\s*-ceq\s*\$exactNorm\)\)'
        Assert-Equal ([regex]::Matches($findNodesAst.Extent.Text, $m5Pat)).Count 1 "Exact single exact match check"
        $m5Text = ($findNodesAst.Extent.Text -replace 'function\s+Find-AndroidUiNodes', 'function Find-AndroidUiNodesMut5') -replace $m5Pat, 'if ($useExact -and ($val.Contains($exactNorm)))'
        . ([scriptblock]::Create($m5Text))
        $xmlM5 = Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @(
            (New-UiNodeXml -ContentDesc "Đăng Nhập`nTab 1 of 3" -Clickable $true -Bounds '[0,200][360,300]')
        ))
        $m5Hit = @(Find-AndroidUiNodesMut5 -UiTree $xmlM5 -ExactContentDesc 'Đăng Nhập')
        Assert-Equal $m5Hit.Count 1 "Mutant M5 falsely matched multiline tab node with exact search"

        # Mutant M6: Drop post-dump shared deadline check in Get-AndroidUiDump => overtime dump falsely succeeds
        $m6Pat = 'if\s*\(\$null\s*-ne\s*\$DeadlineUtc\s*-and\s*\(\[datetime\]::UtcNow\s*-gt\s*\[datetime\]\$DeadlineUtc\)\)\s*\{\s*Fail-AndroidUi\s*''UI_WAIT_TIMEOUT''[^\}]+\}'
        Assert-Equal ([regex]::Matches($getDumpAst.Extent.Text, $m6Pat)).Count 1 "Exact single post-dump deadline check"
        $m6Text = ($getDumpAst.Extent.Text -replace 'function\s+Get-AndroidUiDump', 'function Get-AndroidUiDumpMut6') -replace $m6Pat, ''
        . ([scriptblock]::Create($m6Text))
        $m6Late = Get-AndroidUiDumpMut6 -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 100 -DeadlineUtc ([datetime]::UtcNow.AddMilliseconds(80)) -InjectedAdbRunner ({
            param($fa, $t, $tag)
            if ($fa[2] -ceq 'shell') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'ok'; StdErr = '' }
            }
            Start-Sleep -Milliseconds 130
            return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'LATE_NODE' -Bounds '[0,0][100,100]'))); StdErr = '' }
        })
        Assert-Equal $m6Late.NodeCount 1 "Mutant M6 falsely accepted UI dump arriving past deadline"
    }

    Invoke-Control 'android_an1_scope_and_completed_extra_operation_check' {
        $wsExtra = New-MockAndroidWorkspace -Name 'an1-extra' -DbConfig @{ extra_complete_operation = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsExtra -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed an1-extra"
        $compExtra = Invoke-FixtureWithMockDocker -Workspace $wsExtra -Action 'completed' -FixtureLabel 'android-r1' -MockDbStage 'completed'
        Assert-True ($compExtra.ExitCode -ne 0) "Completed gate rejects extra complete_session operation (total != 1)"

        $wsAud = New-MockAndroidWorkspace -Name 'an1-aud' -DbConfig @{ extra_unmatched_audit = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsAud -Action 'seed' -FixtureLabel 'android-r2').ExitCode 0 "Seed an1-aud"
        $compAud = Invoke-FixtureWithMockDocker -Workspace $wsAud -Action 'completed' -FixtureLabel 'android-r2' -MockDbStage 'completed'
        Assert-True ($compAud.ExitCode -ne 0) "Completed gate rejects unexpected/unmatched session audit"

        $wsPass = New-MockAndroidWorkspace -Name 'an1-receipt'
        $mockPass = New-MockAndroidAppHarness -Workspace $wsPass
        $resPass = Invoke-AndroidLifecycleRun -RepoRoot $wsPass.Root -FixtureLabel 'android-r3' -Label 'an1-scope' -OutDir '.build/out-an1' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockPass.AdbRunner -InjectedFixtureRunner $mockPass.FixtureRunner -InjectedSleepBlock $mockPass.SleepBlock
        Assert-Equal $resPass.ExitCode 0 "Clean AN1 run exits 0"
        Assert-Equal $resPass.Receipt['request_id_continuity'] 'not_observed_ui_only' "Receipt declares request_id continuity not observed in UI-only mode"
        Assert-Equal $resPass.Receipt['payload_continuity'] 'not_observed_ui_only' "Receipt declares payload continuity not observed in UI-only mode"
        Assert-True ($null -ne $resPass.Receipt['declared_limits']['request_id_and_payload_continuity']) "Declared limits includes request_id/payload limit"
    }

    Invoke-Control 'android_an2_partial_seed_crash_recovery_and_hash_parity' {
        $ws = New-MockAndroidWorkspace -Name 'an2-crash' -DbConfig @{ fail_after_insert_seed_sql = $true }
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an2-crash' -OutDir '.build/out-an2' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
        Assert-Equal $res.ExitCode 1 "Partial seed read-back failure exits 1 ERROR"
        Assert-Equal $res.Receipt['cleanup']['fixture_cleanup_attempted'] $true "finally still attempted cleanup after failed seed read-back"
        Assert-Equal $res.Receipt['cleanup']['fixture_verified_absent'] $true "Partial seed row removed and verified absent in DB"
        $dbStateAfter = [System.IO.File]::ReadAllText($ws.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal $dbStateAfter['deleted'] $true "Mock DB session deleted after post-INSERT seed crash"

        # Hash mismatch in gate output must fail closed
        $wsHash = New-MockAndroidWorkspace -Name 'an2-hash'
        $mockHash = New-MockAndroidAppHarness -Workspace $wsHash
        $fakeBadGateClosure = {
            param([string]$Action, [string]$FixtureLabel, [string]$FixtureScript, [string]$WorkDir, [int]$TimeoutMs, [string[]]$ExtraArgs = @())
            $stage = if ($Action -ceq 'completed') { 'completed' } else { 'offline' }
            $r = Invoke-FixtureWithMockDocker -Workspace $wsHash -Action $Action -FixtureLabel $FixtureLabel -MockDbStage $stage -ExtraArgs $ExtraArgs
            if ($Action -ceq 'offline' -and $r.ExitCode -eq 0) {
                $obj = $r.StdOut | ConvertFrom-Json -AsHashtable
                $obj['session_sha12'] = 'deadbeef0000'
                return [pscustomobject]@{ ExitCode = 0; StdOut = ($obj | ConvertTo-Json -Compress); StdErr = '' }
            }
            return $r
        }.GetNewClosure()
        $resHash = Invoke-AndroidLifecycleRun -RepoRoot $wsHash.Root -FixtureLabel 'android-r1' -Label 'an2-hash' -OutDir '.build/out-an2h' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockHash.AdbRunner -InjectedFixtureRunner $fakeBadGateClosure -InjectedSleepBlock $mockHash.SleepBlock
        Assert-True ($resHash.ExitCode -ne 0) "Mismatched session_sha12 across seed and offline gate must fail closed"
    }

    Invoke-Control 'android_an3_duplicate_request_id_composite_pk_isolation' {
        $ws = New-MockAndroidWorkspace -Name 'an3-pk' -DbConfig @{ sibling_collision = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $ws -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed an3-pk"
        $off = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'offline' -FixtureLabel 'android-r1' -MockDbStage 'offline'
        Assert-Equal $off.ExitCode 0 "Offline gate ignores other-actor complete_session sharing request_id ($($off.StdErr))"
        $cln = Invoke-FixtureWithMockDocker -Workspace $ws -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $cln.ExitCode 0 "Cleanup succeeds with sibling request_id rows ($($cln.StdErr))"
        $stAfter = [System.IO.File]::ReadAllText($ws.StatePath) | ConvertFrom-Json -AsHashtable
        $remainingOps = @($stAfter['operation_requests'])
        Assert-Equal $remainingOps.Count 3 "All 3 unrelated sibling rows sharing request_id survived cleanup intact"

        # Leftover fixture attendance row after audit deletion must still be caught by remaining check
        $wsLeak = New-MockAndroidWorkspace -Name 'an3-leak' -DbConfig @{ sibling_collision = $true; skip_delete_attendance_op = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsLeak -Action 'seed' -FixtureLabel 'android-r2').ExitCode 0 "Seed an3-leak"
        $clnLeak = Invoke-FixtureWithMockDocker -Workspace $wsLeak -Action 'cleanup' -FixtureLabel 'android-r2'
        Assert-True ($clnLeak.ExitCode -ne 0) "Post-audit remaining check catches leftover record_attendance composite PK row"
    }

    Invoke-Control 'android_an4_target_guards_block_unintended_targets_before_state_changes' {
        # Case 1: Physical device (ro.kernel.qemu = 0)
        $wsPhys = New-MockAndroidWorkspace -Name 'an4-phys'
        $mockPhys = New-MockAndroidAppHarness -Workspace $wsPhys -Behavior @{ DeviceQemu = '0' }
        $resPhys = Invoke-AndroidLifecycleRun -RepoRoot $wsPhys.Root -FixtureLabel 'android-r1' -Label 'an4-phys' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockPhys.AdbRunner -InjectedFixtureRunner $mockPhys.FixtureRunner -InjectedSleepBlock $mockPhys.SleepBlock
        Assert-Equal $resPhys.ExitCode 1 "Non-emulator ro.kernel.qemu=0 exits 1"
        Assert-Equal $mockPhys.State.ReverseSetCalls 0 "Blocked before reverse changes"
        Assert-Equal $mockPhys.State.ClearCalls 0 "Blocked before pm clear"

        # Case 2: Wrong AVD
        $wsAvd = New-MockAndroidWorkspace -Name 'an4-avd'
        $mockAvd = New-MockAndroidAppHarness -Workspace $wsAvd -Behavior @{ DeviceAvdName = 'other_avd_99' }
        $resAvd = Invoke-AndroidLifecycleRun -RepoRoot $wsAvd.Root -FixtureLabel 'android-r1' -Label 'an4-avd' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockAvd.AdbRunner -InjectedFixtureRunner $mockAvd.FixtureRunner -InjectedSleepBlock $mockAvd.SleepBlock
        Assert-Equal $resAvd.ExitCode 1 "Wrong AVD exits 1 before reverse/pm clear"
        Assert-Equal $mockAvd.State.ReverseSetCalls 0 "Wrong AVD blocked before reverse"
        Assert-Equal $mockAvd.State.ClearCalls 0 "Wrong AVD blocked before pm clear"

        # Case 3: Wrong APK SHA-256
        $wsApk = New-MockAndroidWorkspace -Name 'an4-apk'
        $mockApk = New-MockAndroidAppHarness -Workspace $wsApk -Behavior @{ DeviceApkSha256 = ('f' * 64) }
        $resApk = Invoke-AndroidLifecycleRun -RepoRoot $wsApk.Root -FixtureLabel 'android-r1' -Label 'an4-apk' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockApk.AdbRunner -InjectedFixtureRunner $mockApk.FixtureRunner -InjectedSleepBlock $mockApk.SleepBlock
        Assert-Equal $resApk.ExitCode 1 "Wrong APK SHA-256 exits 1 before reverse/pm clear"
        Assert-Equal $mockApk.State.ReverseSetCalls 0 "Wrong APK blocked before reverse"
        Assert-Equal $mockApk.State.ClearCalls 0 "Wrong APK blocked before pm clear"

        # Case 4: Non-local Docker context / wrong container image blocked before SQL
        $wsDck = New-MockAndroidWorkspace -Name 'an4-docker' -DbConfig @{ docker_context_host = 'tcp://192.168.1.99:2376' }
        $dckRes = Invoke-FixtureWithMockDocker -Workspace $wsDck -Action 'seed' -FixtureLabel 'android-r1'
        Assert-Equal $dckRes.ExitCode 1 "Non-local Docker context rejected with exit 1"
        $dckState = [System.IO.File]::ReadAllText($wsDck.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal (@($dckState['sql_calls']).Count) 0 "Zero SQL queries ran when Docker context non-local"

        $wsImg = New-MockAndroidWorkspace -Name 'an4-img' -DbConfig @{ docker_container_image = 'postgres:15' }
        $imgRes = Invoke-FixtureWithMockDocker -Workspace $wsImg -Action 'seed' -FixtureLabel 'android-r1'
        Assert-Equal $imgRes.ExitCode 1 "Wrong Postgres container image rejected with exit 1"
        $imgState = [System.IO.File]::ReadAllText($wsImg.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal (@($imgState['sql_calls']).Count) 0 "Zero SQL queries ran when Docker image mismatched"
    }

    Invoke-Control 'android_an5_reverse_initial_absent_and_conflict_handling' {
        # Case A: Reverse initially ABSENT => restored to ABSENT after run (never left active)
        $wsAbs = New-MockAndroidWorkspace -Name 'an5-abs'
        $mockAbs = New-MockAndroidAppHarness -Workspace $wsAbs -Behavior @{ InitialReverseActive = $false }
        $resAbs = Invoke-AndroidLifecycleRun -RepoRoot $wsAbs.Root -FixtureLabel 'android-r1' -Label 'an5-abs' -OutDir '.build/out-an5' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockAbs.AdbRunner -InjectedFixtureRunner $mockAbs.FixtureRunner -InjectedSleepBlock $mockAbs.SleepBlock
        Assert-Equal $resAbs.ExitCode 0 "Initial-absent run PASS ($($resAbs.Receipt['case_error']))"
        Assert-True (-not $mockAbs.State.ReverseActive) "Reverse restored to initial ABSENT in finally"
        Assert-Equal $resAbs.Receipt['cleanup']['reverse_initial_present'] $false "Receipt notes reverse_initial_present=false"
        Assert-Equal $resAbs.Receipt['cleanup']['reverse_restored'] $true "Receipt notes reverse_restored=true"

        # Case B: Conflicting reverse mapping on port 54321 rejected before any mutation
        $wsConf = New-MockAndroidWorkspace -Name 'an5-conf'
        $mockConf = New-MockAndroidAppHarness -Workspace $wsConf -Behavior @{ CustomReverseList = "UsbFfs tcp:54321 tcp:59999`n" }
        $resConf = Invoke-AndroidLifecycleRun -RepoRoot $wsConf.Root -FixtureLabel 'android-r1' -Label 'an5-conf' -OutDir '.build/out-an5' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockConf.AdbRunner -InjectedFixtureRunner $mockConf.FixtureRunner -InjectedSleepBlock $mockConf.SleepBlock
        Assert-Equal $resConf.ExitCode 1 "Conflicting tcp:54321 mapping exits 1"
        Assert-Equal $mockConf.State.ReverseSetCalls 0 "Did not overwrite conflicting reverse mapping"
        Assert-Equal $mockConf.State.ClearCalls 0 "Stopped before pm clear on reverse conflict"
    }

    Invoke-Control 'android_an6_checkin_swapped_order_and_clipped_row' {
        $wsSwap = New-MockAndroidWorkspace -Name 'an6-swap'
        $mockSwap = New-MockAndroidAppHarness -Workspace $wsSwap -Behavior @{ SwappedPlayerOrder = $true }
        $resSwap = Invoke-AndroidLifecycleRun -RepoRoot $wsSwap.Root -FixtureLabel 'android-r1' -Label 'an6-swap' -OutDir '.build/out-an6' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockSwap.AdbRunner -InjectedFixtureRunner $mockSwap.FixtureRunner -InjectedSleepBlock $mockSwap.SleepBlock
        Assert-Equal $resSwap.ExitCode 0 "Swapped Guest->Member player order PASS ($($resSwap.Receipt['case_error']))"
        Assert-True ($mockSwap.State.MemberPresent -and $mockSwap.State.GuestPresent) "Both swapped players checked in"

        $wsClip = New-MockAndroidWorkspace -Name 'an6-clip'
        $mockClip = New-MockAndroidAppHarness -Workspace $wsClip -Behavior @{ ClippedSecondRow = $true }
        $resClip = Invoke-AndroidLifecycleRun -RepoRoot $wsClip.Root -FixtureLabel 'android-r1' -Label 'an6-clip' -OutDir '.build/out-an6' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockClip.AdbRunner -InjectedFixtureRunner $mockClip.FixtureRunner -InjectedSleepBlock $mockClip.SleepBlock
        Assert-Equal $resClip.ExitCode 0 "Clipped second row scrolled cleanly into view and checked in ($($resClip.Receipt['case_error']))"
        Assert-True ($mockClip.State.MemberPresent -and $mockClip.State.GuestPresent) "Both players checked in after scroll"
    }

    Invoke-Control 'android_an7_late_offline_fake_success_with_merged_summary' {
        $ws = New-MockAndroidWorkspace -Name 'an7-late-ok'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ LateOfflineFakeSuccess = $true; MergedSummaryHeading = $true }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an7-late' -OutDir '.build/out-an7' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
        Assert-Equal $res.ExitCode 2 "Late offline fake success after initial error fails with exit 2"
        Assert-Equal $res.Receipt['case_error'] 'OFFLINE_FAKE_SUCCESS' "Detected OFFLINE_FAKE_SUCCESS across observation window"
        Assert-Equal $res.Receipt['steps']['step_d']['attempted'] $false "Stopped before online retry"
    }

    Invoke-Control 'android_an8_shared_deadline_rejects_overtime_dump_and_passes_remaining_timeout' {
        $seenTimeouts = [System.Collections.Generic.List[int]]::new()
        $overtimeCode = ''
        try {
            $null = Wait-AndroidUiCondition -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 150 -PollIntervalMs 10 -WaitTag 'overtime' -SleepBlock ({ param($m) }) -InjectedAdbRunner ({
                param($fa, $t, $tag)
                [void]$seenTimeouts.Add($t)
                if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'uiautomator') {
                    Start-Sleep -Milliseconds 180
                    return [pscustomobject]@{ ExitCode = 0; StdOut = 'ok'; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'MATCH_LATE' -Bounds '[0,0][100,100]'))); StdErr = '' }
            }.GetNewClosure()) -Condition ({
                param($t)
                Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'MATCH_LATE'
            })
        } catch {
            $overtimeCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $overtimeCode 'UI_WAIT_TIMEOUT' "Sample finishing past shared deadline is rejected with UI_WAIT_TIMEOUT"
        Assert-True (@($seenTimeouts | Where-Object { $_ -le 150 }).Count -eq $seenTimeouts.Count) "Subcommands received capped remaining deadline <= 150ms"
    }

    Invoke-Control 'android_an9_private_dump_path_and_cleanup_verification_error' {
        $ws = New-MockAndroidWorkspace -Name 'an9-dump'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ FailDumpCleanup = $true }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an9-dump' -OutDir '.build/out-an9' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
        Assert-True ($mock.State.DumpedPaths.Count -ge 1) "At least one UI dump occurred"
        foreach ($dp in $mock.State.DumpedPaths) {
            Assert-True ($dp.StartsWith('/data/local/tmp/bh07_ui_dump_')) "Dump path is private per-run /data/local/tmp path ($dp)"
            Assert-True (-not $dp.StartsWith('/sdcard/')) "Dump path never uses /sdcard ($dp)"
        }
        Assert-Equal $res.ExitCode 1 "Unverified dump deletion fails run with exit 1 ERROR (never PASS)"
        Assert-Equal $res.Receipt['verdict'] 'ERROR' "Verdict ERROR when dump deletion cannot be verified"

        # Clean run scrubs raw UUIDs from ownership file after verified cleanup
        $wsClean = New-MockAndroidWorkspace -Name 'an9-scrub'
        $mockClean = New-MockAndroidAppHarness -Workspace $wsClean
        $resClean = Invoke-AndroidLifecycleRun -RepoRoot $wsClean.Root -FixtureLabel 'android-r1' -Label 'an9-scrub' -OutDir '.build/out-an9' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockClean.AdbRunner -InjectedFixtureRunner $mockClean.FixtureRunner -InjectedSleepBlock $mockClean.SleepBlock
        Assert-Equal $resClean.ExitCode 0 "Clean AN9 run PASS"
        $ownFile = Join-Path $wsClean.Root '.build\bh07-android-lifecycle\android-r1-ownership.json'
        $ownRaw = [System.IO.File]::ReadAllText($ownFile, [System.Text.UTF8Encoding]::new($false))
        Assert-True (-not ($ownRaw -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "Ownership receipt has raw UUIDs scrubbed after verified cleanup"
    }

    Invoke-Control 'android_an10_uuid_label_and_dryrun_redaction_blocked' {
        $uuidLabel = 'run-11111111-2222-4333-8444-555555555555'
        $dryUuid = Invoke-PwshScript -ScriptPath $runScriptPath -Arguments @('-FixtureLabel', 'android-r1', '-Label', $uuidLabel, '-DryRun')
        Assert-Equal $dryUuid.ExitCode 1 "DryRun rejects UUID inside -Label"
        Assert-True (-not ($dryUuid.StdOut -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "DryRun error JSON never echoes raw UUID label"

        $wsCan = New-MockAndroidWorkspace -Name 'an10-canary'
        $dryCan = Invoke-AndroidLifecycleRun -RepoRoot $wsCan.Root -FixtureLabel 'android-r1' -Label 'can-secret' -OutDir '.build/out-an10' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'can-secret' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$true
        Assert-Equal $dryCan.ExitCode 1 "DryRun rejects label colliding with password canary"
        $jsonCan = $dryCan.Receipt | ConvertTo-Json -Depth 6 -Compress
        Assert-True (-not $jsonCan.Contains('can-secret')) "Error receipt never echoes private canary label"
    }

    Invoke-Control 'android_an11_collection_error_at_gate_exits_1_vs_oracle_exits_2' {
        $ws = New-MockAndroidWorkspace -Name 'an11-col' -DbConfig @{ fail_sql_once_at_offline = $true }
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an11-col' -OutDir '.build/out-an11' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock
        Assert-Equal $res.ExitCode 1 "SQL connection drop during offline gate exits 1 (collection error), not 2"
        Assert-Equal $res.Receipt['verdict'] 'ERROR' "Verdict ERROR on collection failure"
        Assert-Equal $res.Receipt['case_error'] 'FIXTURE_COLLECTION_ERROR' "Exact FIXTURE_COLLECTION_ERROR code"
        Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Subsequent cleanup still succeeded"
    }

    Invoke-Control 'android_an12_sql_filter_contract_and_native_ui_variants' {
        $fxSrc = [System.IO.File]::ReadAllText($fixtureScriptPath, [System.Text.UTF8Encoding]::new($false))
        Assert-True ($fxSrc -notmatch '(?i)\brequest_id\s+IN\s*\(\s*SELECT\s+request_id\s+FROM\s+audit_events') "Zero bare request_id IN subqueries anywhere in fixture SQL"
        Assert-True ($fxSrc.Contains('FOR UPDATE')) "Cleanup locks fixture session row FOR UPDATE"
        Assert-True ($fxSrc.Contains('o.actor_user_id = sma.actor_user_id') -and $fxSrc.Contains('o.operation = sma.expected_op') -and $fxSrc.Contains('o.request_id = sma.request_id')) "Fixture SQL uses full composite PK join"
        Assert-True ($fxSrc.Contains('OR (actor_user_id, operation, request_id) IN')) "Post-delete remaining check explicitly verifies captured composite tuples"

        # Case-sensitive Flutter UI dialog variant ('Đăng xuất' tile vs 'Đăng Xuất' button, merged summary heading)
        $wsVar = New-MockAndroidWorkspace -Name 'an12-var'
        $mockVar = New-MockAndroidAppHarness -Workspace $wsVar -Behavior @{ MergedSummaryHeading = $true }
        $resVar = Invoke-AndroidLifecycleRun -RepoRoot $wsVar.Root -FixtureLabel 'android-r1' -Label 'an12-var' -OutDir '.build/out-an12' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockVar.AdbRunner -InjectedFixtureRunner $mockVar.FixtureRunner -InjectedSleepBlock $mockVar.SleepBlock
        Assert-Equal $resVar.ExitCode 0 "Merged summary heading and case-sensitive logout variants PASS ($($resVar.Receipt['case_error']))"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$shaBlock = [ordered]@{
    android_ui                = Get-FileSha256Lower -FilePath $uiLibPath
    android_lifecycle_fixture = Get-FileSha256Lower -FilePath $fixtureScriptPath
    android_lifecycle_run     = Get-FileSha256Lower -FilePath $runScriptPath
    android_lifecycle_controls = Get-FileSha256Lower -FilePath $PSCommandPath
}

$summary = [ordered]@{
    total_controls  = $script:TotalControls
    failed_controls = $script:FailedControls
    file_sha256     = $shaBlock
} | ConvertTo-Json -Compress
Write-Output $summary

if ($script:FailedControls -gt 0) {
    exit 1
}
exit 0
