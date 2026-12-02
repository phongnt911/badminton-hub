param([switch]$WithPostgres)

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
    'Test-AndroidExactInt', 'Parse-StrictSingleJsonObject', 'Invoke-AndroidFixtureCommand', 'Test-AndroidGateOutcome', 'Complete-AndroidGateEvaluation',
    'Get-AndroidReverse54321Snapshot', 'Test-AndroidReverse54321Active', 'Set-AndroidReverse54321', 'Remove-AndroidReverse54321',
    'Assert-TextRedacted', 'Save-AndroidUiXmlFailureArtifacts', 'New-StepStatusRecord', 'Get-ScopedPlayerRowRegion', 'Complete-PlayerCheckIn',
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
        $runtimeAnon = if ($DbConfig.ContainsKey('runtime_anon_key')) { [string]$DbConfig['runtime_anon_key'] } else { 'mock-anon-local-jwt' }
        $runtimeObj = [ordered]@{
            APP_ENV           = $runtimeEnv
            SUPABASE_URL      = $runtimeUrl
            SUPABASE_ANON_KEY = $runtimeAnon
        }
        [System.IO.File]::WriteAllText((Join-Path $runtimeDir 'flutter-local.json'), ($runtimeObj | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
    }

    $skipApkManifest = [bool]($DbConfig.ContainsKey('skip_apk_manifest') -and $DbConfig['skip_apk_manifest'])
    if (-not $skipApkManifest) {
        $mAnon = if ($DbConfig.ContainsKey('manifest_anon_key')) { [string]$DbConfig['manifest_anon_key'] } else { 'mock-anon-local-jwt' }
        $shaAlg = [System.Security.Cryptography.SHA256]::Create()
        try {
            $mAnonSha12 = ([System.BitConverter]::ToString($shaAlg.ComputeHash([System.Text.UTF8Encoding]::new($false).GetBytes($mAnon)))).Replace('-', '').ToLowerInvariant().Substring(0, 12)
        } finally {
            $shaAlg.Dispose()
        }
        $manifestObj = [ordered]@{
            package_name    = if ($DbConfig.ContainsKey('manifest_package_name')) { [string]$DbConfig['manifest_package_name'] } else { 'com.badmintonhub.badminton_hub' }
            build_mode      = if ($DbConfig.ContainsKey('manifest_build_mode')) { [string]$DbConfig['manifest_build_mode'] } else { 'debug' }
            app_env         = if ($DbConfig.ContainsKey('manifest_app_env')) { [string]$DbConfig['manifest_app_env'] } else { 'test' }
            supabase_url    = if ($DbConfig.ContainsKey('manifest_supabase_url')) { [string]$DbConfig['manifest_supabase_url'] } else { 'http://127.0.0.1:54321' }
            anon_key_sha12  = if ($DbConfig.ContainsKey('manifest_anon_key_sha12')) { [string]$DbConfig['manifest_anon_key_sha12'] } else { $mAnonSha12 }
            apk_sha256      = if ($DbConfig.ContainsKey('manifest_apk_sha256')) { [string]$DbConfig['manifest_apk_sha256'] } else { $apkSha256 }
        }
        [System.IO.File]::WriteAllText((Join-Path $runtimeDir 'android-apk-manifest.json'), ($manifestObj | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
    }

    $statePath = Join-Path $wsRoot 'mock-docker-state.json'
    $gateActiveFlagPath = Join-Path $wsRoot 'mock-offline-gate-active.flag'
    $appCompletedFlagPath = Join-Path $wsRoot 'mock-app-completed.flag'
    $defaultNetId = 'net1111222233334444555566667777888899990000aaaabbbbccccddddeeee'
    $defaultDbCid = '1111222233334444555566667777888899990000aaaabbbbccccddddeeeeffff'
    $stateObj = [ordered]@{
        collision_count                             = if ($DbConfig.ContainsKey('collision_count')) { [int]$DbConfig['collision_count'] } else { 0 }
        title_collision_count                       = if ($DbConfig.ContainsKey('title_collision_count')) { [int]$DbConfig['title_collision_count'] } else { 0 }
        force_unowned                               = if ($DbConfig.ContainsKey('force_unowned')) { [bool]$DbConfig['force_unowned'] } else { $false }
        offline_complete_operations                 = if ($DbConfig.ContainsKey('offline_complete_operations')) { [int]$DbConfig['offline_complete_operations'] } else { 0 }
        offline_completed_audits                    = if ($DbConfig.ContainsKey('offline_completed_audits')) { [int]$DbConfig['offline_completed_audits'] } else { 0 }
        offline_matched_pairs                       = if ($DbConfig.ContainsKey('offline_matched_pairs')) { [int]$DbConfig['offline_matched_pairs'] } else { 0 }
        completed_operations_count                  = if ($DbConfig.ContainsKey('completed_operations_count')) { [int]$DbConfig['completed_operations_count'] } else { 1 }
        completed_audits_count                      = if ($DbConfig.ContainsKey('completed_audits_count')) { [int]$DbConfig['completed_audits_count'] } else { 1 }
        completed_matched_pairs                     = if ($DbConfig.ContainsKey('completed_matched_pairs')) { [int]$DbConfig['completed_matched_pairs'] } else { 1 }
        cleanup_fail_sql                            = if ($DbConfig.ContainsKey('cleanup_fail_sql')) { [bool]$DbConfig['cleanup_fail_sql'] } else { $false }
        cleanup_leftover_sessions                   = if ($DbConfig.ContainsKey('cleanup_leftover_sessions')) { [int]$DbConfig['cleanup_leftover_sessions'] } else { 0 }
        fail_after_insert_seed_sql                  = if ($DbConfig.ContainsKey('fail_after_insert_seed_sql')) { [bool]$DbConfig['fail_after_insert_seed_sql'] } else { $false }
        fail_before_insert_commit                  = if ($DbConfig.ContainsKey('fail_before_insert_commit')) { [bool]$DbConfig['fail_before_insert_commit'] } else { $false }
        sleep_after_insert_commit_ms                = if ($DbConfig.ContainsKey('sleep_after_insert_commit_ms')) { [int]$DbConfig['sleep_after_insert_commit_ms'] } else { 0 }
        fail_sql_once_at_offline                    = if ($DbConfig.ContainsKey('fail_sql_once_at_offline')) { [bool]$DbConfig['fail_sql_once_at_offline'] } else { $false }
        offline_gate_sleep_ms                       = if ($DbConfig.ContainsKey('offline_gate_sleep_ms')) { [int]$DbConfig['offline_gate_sleep_ms'] } else { 0 }
        gate_active_flag_path                       = $gateActiveFlagPath
        app_completed_flag_path                     = $appCompletedFlagPath
        sibling_collision                           = if ($DbConfig.ContainsKey('sibling_collision')) { [bool]$DbConfig['sibling_collision'] } else { $false }
        skip_delete_attendance_op                   = if ($DbConfig.ContainsKey('skip_delete_attendance_op')) { [bool]$DbConfig['skip_delete_attendance_op'] } else { $false }
        extra_unmatched_audit                       = if ($DbConfig.ContainsKey('extra_unmatched_audit')) { [bool]$DbConfig['extra_unmatched_audit'] } else { $false }
        extra_complete_operation                    = if ($DbConfig.ContainsKey('extra_complete_operation')) { [bool]$DbConfig['extra_complete_operation'] } else { $false }
        extra_complete_on_post_logout               = if ($DbConfig.ContainsKey('extra_complete_on_post_logout')) { [bool]$DbConfig['extra_complete_on_post_logout'] } else { $false }
        duplicate_start_audit_with_orphan_finalize  = if ($DbConfig.ContainsKey('duplicate_start_audit_with_orphan_finalize')) { [bool]$DbConfig['duplicate_start_audit_with_orphan_finalize'] } else { $false }
        flip_marker_before_for_update               = if ($DbConfig.ContainsKey('flip_marker_before_for_update')) { [bool]$DbConfig['flip_marker_before_for_update'] } else { $false }
        vanish_session_before_for_update            = if ($DbConfig.ContainsKey('vanish_session_before_for_update')) { [bool]$DbConfig['vanish_session_before_for_update'] } else { $false }
        gate_override_json                          = if ($DbConfig.ContainsKey('gate_override_json')) { $DbConfig['gate_override_json'] } else { $null }
        cleanup_targets_override_json               = if ($DbConfig.ContainsKey('cleanup_targets_override_json')) { $DbConfig['cleanup_targets_override_json'] } else { $null }
        cleanup_remaining_override_json             = if ($DbConfig.ContainsKey('cleanup_remaining_override_json')) { $DbConfig['cleanup_remaining_override_json'] } else { $null }
        docker_context_name                         = if ($DbConfig.ContainsKey('docker_context_name')) { [string]$DbConfig['docker_context_name'] } else { 'default' }
        docker_context_host                         = if ($DbConfig.ContainsKey('docker_context_host')) { [string]$DbConfig['docker_context_host'] } else { 'npipe:////./pipe/docker_engine' }
        docker_container_id                         = if ($DbConfig.ContainsKey('docker_container_id')) { [string]$DbConfig['docker_container_id'] } else { $defaultDbCid }
        docker_container_running                    = if ($DbConfig.ContainsKey('docker_container_running')) { [bool]$DbConfig['docker_container_running'] } else { $true }
        docker_container_image                      = if ($DbConfig.ContainsKey('docker_container_image')) { [string]$DbConfig['docker_container_image'] } else { 'postgres:17' }
        docker_container_network                    = if ($DbConfig.ContainsKey('docker_container_network')) { [string]$DbConfig['docker_container_network'] } else { 'bh07-android-network' }
        docker_network_id                           = if ($DbConfig.ContainsKey('docker_network_id')) { [string]$DbConfig['docker_network_id'] } else { $defaultNetId }
        docker_has_postgres_password                = if ($DbConfig.ContainsKey('docker_has_postgres_password')) { [bool]$DbConfig['docker_has_postgres_password'] } else { $true }
        kong_running                                = if ($DbConfig.ContainsKey('kong_running')) { [bool]$DbConfig['kong_running'] } else { $true }
        kong_port                                   = if ($DbConfig.ContainsKey('kong_port')) { [string]$DbConfig['kong_port'] } else { '54321' }
        kong_rest_url                               = if ($DbConfig.ContainsKey('kong_rest_url')) { [string]$DbConfig['kong_rest_url'] } else { 'http://bh07-android-rest:3000/' }
        kong_network_id                             = if ($DbConfig.ContainsKey('kong_network_id')) { [string]$DbConfig['kong_network_id'] } else { $defaultNetId }
        rest_db_host                                = if ($DbConfig.ContainsKey('rest_db_host')) { [string]$DbConfig['rest_db_host'] } else { 'bh07-android-db:5432/postgres' }
        auth_db_host                                = if ($DbConfig.ContainsKey('auth_db_host')) { [string]$DbConfig['auth_db_host'] } else { 'bh07-android-db:5432/postgres' }
        seeded                                      = $false
        deleted                                     = $false
        session_id                                  = $null
        marker                                      = $null
        title                                       = $null
        lifecycle                                   = 'published'
        version                                     = 1
        completed_gate_calls                        = 0
        sql_calls                                   = @()
        docker_commands                             = @()
        tables_initialized                          = $false
        audit_events                                = @()
        operation_requests                          = @()
    }
    [System.IO.File]::WriteAllText($statePath, ($stateObj | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))

    $mockDockerPy = @'
import hashlib
import json
import os
import re
import sys
import time
from pathlib import Path

OWNER_A_ID = '11111111-1111-4111-8111-111111111111'
OTHER_ACTOR_ID = '22222222-2222-4222-8222-222222222222'
START_REQ_ID = '99999999-9999-4999-8999-999999999990'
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
raw_args = sys.argv[1:]
state['docker_commands'].append(' '.join(raw_args[:6]))

args = list(raw_args)
if len(args) >= 2 and args[0] == '--context':
    ctx_arg = args[1]
    if ctx_arg != state['docker_context_name']:
        sys.exit(1)
    args = args[2:]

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

if len(args) >= 3 and args[0] == 'network' and args[1] == 'inspect':
    net_name = args[-1]
    save()
    if net_name != state.get('docker_container_network', 'bh07-android-network'):
        sys.exit(1)
    net_id = state.get('docker_network_id', 'net1111')
    kong_net_id = state.get('kong_network_id', net_id)
    containers_map = {
        state.get('docker_container_id', 'db-id'): {'Name': 'bh07-android-db'},
        'rest-id-2222': {'Name': 'bh07-android-rest'},
        'auth-id-3333': {'Name': 'bh07-android-auth'},
    }
    if kong_net_id == net_id:
        containers_map['4' * 64] = {'Name': 'bh07-android-kong'}
    print(json.dumps([{'Name': net_name, 'Id': net_id, 'Internal': True, 'Containers': containers_map}]))
    sys.exit(0)

if len(args) >= 2 and args[0] == 'inspect':
    target = args[-1]
    save()
    net_name = state.get('docker_container_network', 'bh07-android-network')
    net_id = state.get('docker_network_id', 'net1111')
    if target == 'bh07-android-db':
        envs = ['POSTGRES_PASSWORD=mock-local-pass'] if state['docker_has_postgres_password'] else []
        nets = {net_name: {'NetworkID': net_id}} if net_name else {}
        print(json.dumps([{
            'Id': state.get('docker_container_id'),
            'Name': '/' + target,
            'State': {'Running': state['docker_container_running']},
            'Config': {'Image': state['docker_container_image'], 'Env': envs},
            'NetworkSettings': {'Networks': nets},
        }]))
        sys.exit(0)
    if target == 'bh07-android-rest':
        nets = {net_name: {'NetworkID': net_id}}
        print(json.dumps([{
            'Id': 'rest-id-2222',
            'Name': '/' + target,
            'State': {'Running': True},
            'Config': {'Image': 'ghcr.io/supabase/postgrest:v16.4', 'Env': [f"PGRST_DB_URI=postgres://authenticator:pass@{state.get('rest_db_host', 'bh07-android-db:5432/postgres')}"]},
            'NetworkSettings': {'Networks': nets},
        }]))
        sys.exit(0)
    if target == 'bh07-android-auth':
        nets = {net_name: {'NetworkID': net_id}}
        print(json.dumps([{
            'Id': 'auth-id-3333',
            'Name': '/' + target,
            'State': {'Running': True},
            'Config': {'Image': 'ghcr.io/supabase/gotrue:v2.197.0', 'Env': [f"GOTRUE_DB_DATABASE_URL=postgres://supabase_auth_admin:pass@{state.get('auth_db_host', 'bh07-android-db:5432/postgres')}?search_path=auth"]},
            'NetworkSettings': {'Networks': nets},
        }]))
        sys.exit(0)
    if target == 'bh07-android-kong':
        kong_net_id = state.get('kong_network_id', net_id)
        nets = {net_name: {'NetworkID': kong_net_id}, 'bridge': {'NetworkID': 'bridge-net'}}
        ports = {'8000/tcp': [{'HostIp': '127.0.0.1', 'HostPort': str(state.get('kong_port', '54321'))}]}
        print(json.dumps([{
            'Id': '4' * 64,
            'Name': '/' + target,
            'State': {'Running': state.get('kong_running', True)},
            'Config': {'Image': 'ghcr.io/supabase/kong:2.8.1', 'Env': ['KONG_DATABASE=off', 'KONG_DECLARATIVE_CONFIG=/home/kong/kong.json']},
            'NetworkSettings': {'Networks': nets, 'Ports': ports},
        }]))
        sys.exit(0)
    sys.exit(1)

if args and args[0] == 'exec':
    if args[1:] == ['4' * 64, 'cat', '/home/kong/kong.json']:
        save()
        print(json.dumps({'services': [
            {'name': 'auth', 'url': 'http://bh07-android-auth:9999/', 'routes': [{'paths': ['/auth/v1/'], 'strip_path': True}]},
            {'name': 'rest', 'url': state.get('kong_rest_url', 'http://bh07-android-rest:3000/'), 'routes': [{'paths': ['/rest/v1/'], 'strip_path': True}]},
        ]}))
        sys.exit(0)
    exec_target = None
    for tok in args[1:]:
        if not tok.startswith('-'):
            exec_target = tok
            break
    if exec_target not in ('bh07-android-db', state.get('docker_container_id')):
        save()
        sys.exit(1)

sql = sys.stdin.read()
state['sql_calls'].append(sql[:120].replace('\n', ' '))

def expected_complete_hash(sid: str, ver: int = 2) -> str:
    return hashlib.md5(json.dumps([sid, ver], separators=(', ', ': ')).encode('utf-8')).hexdigest()

def ensure_stage_tables(sid: str, stage: str):
    if state.get('tables_initialized'):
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
    if state.get('duplicate_start_audit_with_orphan_finalize'):
        if not any(a['session_id'] == sid and a['request_id'] == START_REQ_ID for a in auds):
            auds.extend([
                {'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'START_SESSION', 'request_id': START_REQ_ID},
                {'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'START_SESSION', 'request_id': START_REQ_ID},
            ])
            ops.extend([
                {'actor_user_id': OWNER_A_ID, 'operation': 'start_session', 'request_id': START_REQ_ID, 'payload_hash': 'start-1', 'result': {'session_id': sid}},
                {'actor_user_id': OWNER_A_ID, 'operation': 'finalize_session_charges', 'request_id': FIN_REQ_ID, 'payload_hash': 'fin-orphan', 'result': {'session_id': sid}},
            ])
    elif not any(a['session_id'] == sid and a['request_id'] == SHARED_REQ_ID for a in auds):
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
    if state.get('fail_before_insert_commit'):
        save()
        sys.exit(1)
    state['seeded'] = True
    state['deleted'] = False
    state['lifecycle'] = 'published'
    state['version'] = 1
    ensure_stage_tables(state['session_id'] or '', 'offline')
    save()
elif "'owned', description=" in sql:
    if state.get('sleep_after_insert_commit_ms', 0) > 0:
        save()
        time.sleep(state['sleep_after_insert_commit_ms'] / 1000.0)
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
    if stage == 'auto':
        done_flag = state.get('app_completed_flag_path')
        stage = 'completed' if (done_flag and Path(done_flag).exists()) else 'offline'
    if "'completed_audits'" in sql and 'WHERE' in sql:
        pass
    if state.get('gate_override_json') is not None:
        save()
        print(state['gate_override_json'])
        sys.exit(0)
    if stage == 'offline' and state.get('fail_sql_once_at_offline'):
        state['fail_sql_once_at_offline'] = False
        save()
        sys.exit(1)
    if stage == 'offline' and state.get('offline_gate_sleep_ms', 0) > 0:
        flag_p = Path(state['gate_active_flag_path'])
        flag_p.write_text('active', encoding='utf-8')
        try:
            time.sleep(state['offline_gate_sleep_ms'] / 1000.0)
        finally:
            flag_p.unlink(missing_ok=True)
    sid = state.get('session_id') or ''
    ensure_stage_tables(sid, stage)
    if stage == 'completed':
        state['completed_gate_calls'] = state.get('completed_gate_calls', 0) + 1
        if state.get('extra_complete_on_post_logout') and state['completed_gate_calls'] >= 2:
            if not any(o['request_id'] == '99999999-9999-4999-8999-999999999977' for o in state['operation_requests']):
                state['operation_requests'].append({'actor_user_id': OWNER_A_ID, 'operation': 'complete_session', 'request_id': '99999999-9999-4999-8999-999999999977', 'payload_hash': expected_complete_hash(sid, 2), 'result': {'id': sid}})
                state['audit_events'].append({'session_id': sid, 'actor_user_id': OWNER_A_ID, 'action': 'SESSION_COMPLETED', 'request_id': '99999999-9999-4999-8999-999999999977'})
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
    distinct_mapped_audit_keys = len({
        (a['actor_user_id'], ACTION_TO_OP[a['action']], a['request_id'])
        for a in auds
        if a['session_id'] == sid and a['action'] in ACTION_TO_OP and a.get('actor_user_id') and a.get('request_id')
    })
    related_ops = [o for o in ops if row_matches_fixture_composite(o, sid, auds)]
    total_session_ops = len(related_ops)
    orphan_session_ops = sum(
        1 for o in related_ops
        if not any(
            a['session_id'] == sid and ACTION_TO_OP.get(a['action']) == o['operation']
            and a['actor_user_id'] == o['actor_user_id'] and a['request_id'] == o['request_id']
            for a in auds
        )
    )
    payload_out = {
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
    }
    if 'distinct_mapped_audit_keys' in sql:
        payload_out['distinct_mapped_audit_keys'] = distinct_mapped_audit_keys
    if 'orphan_session_operations' in sql:
        payload_out['orphan_session_operations'] = orphan_session_ops
    save()
    print(json.dumps(payload_out))
elif "json_agg(json_build_object('actor_user_id'" in sql and 'DELETE FROM operation_requests' not in sql:
    if state.get('cleanup_targets_override_json') is not None:
        save()
        print(state['cleanup_targets_override_json'])
        sys.exit(0)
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
    if not state['seeded'] and "RAISE EXCEPTION 'pending seed has no visible owned row'" in sql:
        save()
        sys.exit(1)
    sid = state.get('session_id') or ''
    ensure_stage_tables(sid, state.get('last_stage', 'offline'))
    # Check whether FOR UPDATE locks BEFORE checking marker inside DO $$
    idx_for_update = sql.find('FOR UPDATE')
    idx_marker_cmp = sql.find('<>')
    locks_first = (idx_for_update != -1) and (idx_marker_cmp == -1 or idx_for_update < idx_marker_cmp)
    if state.get('flip_marker_before_for_update'):
        state['marker'] = 'ffffffff-ffff-4fff-8fff-ffffffffffff'
        if locks_first:
            save()
            sys.exit(1)
    if state.get('vanish_session_before_for_update'):
        state['seeded'] = False
        if 'ELSIF' in sql and 'vanished' in sql:
            save()
            sys.exit(1)
    auds = state['audit_events']
    ops = state['operation_requests']
    bare_mode = uses_bare_request_id_filter(sql)
    sid_aud_reqs = {a['request_id'] for a in auds if a['session_id'] == sid}
    targets = []
    kept_ops = []
    for o in ops:
        if bare_mode:
            should_del = (
                o['request_id'] in sid_aud_reqs
                or (o.get('result') or {}).get('id') == sid
                or ((o.get('result') or {}).get('session') or {}).get('id') == sid
                or (o['operation'] == 'complete_session' and o['actor_user_id'] == OWNER_A_ID and o.get('payload_hash') == expected_complete_hash(sid, 2))
            )
        else:
            should_del = row_matches_fixture_composite(o, sid, auds)
        if should_del:
            targets.append({'actor_user_id': o['actor_user_id'], 'operation': o['operation'], 'request_id': o['request_id']})
            if state.get('skip_delete_attendance_op') and o['operation'] == 'record_attendance' and o['actor_user_id'] == OWNER_A_ID:
                kept_ops.append(o)
        else:
            kept_ops.append(o)
    if state.get('skip_delete_attendance_op') and "RAISE EXCEPTION 'captured operations remain'" in sql:
        save()
        sys.exit(1)
    state['operation_requests'] = kept_ops
    state['audit_events'] = [a for a in auds if a['session_id'] != sid]
    state['deleted'] = True
    save()
    if "json_agg(json_build_object('actor_user_id'" in sql:
        if state.get('cleanup_targets_override_json') is not None:
            print(state['cleanup_targets_override_json'])
        else:
            print(json.dumps({'targets': targets}))
elif "'revisions'" in sql and "'operations'" in sql:
    if state.get('cleanup_remaining_override_json') is not None:
        save()
        print(state['cleanup_remaining_override_json'])
        sys.exit(0)
    sid = state.get('session_id') or ''
    ops = state['operation_requests']
    auds = state['audit_events']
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
        [bool]$Focused = $false,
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
    $fc = if ($Focused) { 'true' } else { 'false' }
    if ([string]::IsNullOrEmpty($Children)) {
        return "<node index=`"0`" text=`"$tx`" resource-id=`"`" class=`"$ClassName`" package=`"com.badmintonhub.badminton_hub`" content-desc=`"$cd`" hint=`"$hn`" clickable=`"$cl`" enabled=`"$en`" focusable=`"true`" focused=`"$fc`" bounds=`"$Bounds`" />"
    }
    return "<node index=`"0`" text=`"$tx`" resource-id=`"`" class=`"$ClassName`" package=`"com.badmintonhub.badminton_hub`" content-desc=`"$cd`" hint=`"$hn`" clickable=`"$cl`" enabled=`"$en`" focusable=`"true`" focused=`"$fc`" bounds=`"$Bounds`">$Children</node>"
}

function New-MockAndroidAppHarness {
    param(
        $Workspace,
        [hashtable]$Behavior = @{}
    )
    $initRevActive = if ($Behavior.ContainsKey('InitialReverseActive')) { [bool]$Behavior['InitialReverseActive'] } else { $true }
    $customRevList = if ($Behavior.ContainsKey('CustomReverseList')) { [string]$Behavior['CustomReverseList'] } else { '' }
    $gateFlagPath = Join-Path $Workspace.Root 'mock-offline-gate-active.flag'
    $appDoneFlagPath = Join-Path $Workspace.Root 'mock-app-completed.flag'
    $state = [ordered]@{
        Screen                          = 'guest_home'
        ReverseActive                   = $initRevActive
        CustomReverseList               = $customRevList
        ConflictBeforeRemove            = [bool]($Behavior['ConflictBeforeRemove'])
        ReverseSetCalls                 = 0
        ReverseRemoveCalls              = 0
        ClearCalls                      = 0
        ForceStopCalls                  = 0
        LaunchCalls                     = 0
        DumpCount                       = 0
        LoggedIn                        = $false
        ReasonMode                      = [string]$Behavior['ReasonMode']
        ReasonFocus                     = ''
        ReasonTexts                     = @{ reason = ''; other = '' }
        ReasonSelectAll                 = $false
        ReasonInputs                    = 0
        ReasonClears                    = 0
        FinalizeConfirmTaps             = 0
        GuestBannerSecondLine           = [bool]$Behavior['GuestBannerSecondLine']
        ReopenMixedGuestBanner          = [bool]$Behavior['ReopenMixedGuestBanner']
        OfflineSecondLineMarker         = [string]$Behavior['OfflineSecondLineMarker']
        LoginEntryTransitions           = [bool]$Behavior['LoginEntryTransitions']
        GuestAccountDumps               = 0
        LoginEntryTapDump               = 0
        NestedPeerRow                   = [bool]$Behavior['NestedPeerRow']
        BottomCheckInMode               = [string]$Behavior['BottomCheckInMode']
        TypedInputs                     = [System.Collections.Generic.List[string]]::new()
        AdbActions                      = [System.Collections.Generic.List[string]]::new()
        MockDbStage                     = 'offline'
        MemberPresent                   = $false
        GuestPresent                    = $false
        Finalized                       = $false
        Completed                       = $false
        Started                         = $false
        OfflineErrorVisible             = $false
        OfflineSubmitted                = $false
        OfflineErrorDumpsAfterSubmit    = 0
        TransientFakeSuccessBanner      = [bool]($Behavior['TransientFakeSuccessBanner'])
        TransientBannerActiveNow        = $false
        FakeSuccessOnlyDuringOfflineGate = [bool]($Behavior['FakeSuccessOnlyDuringOfflineGate'])
        GateFakeSuccessInjected         = $false
        GateActiveFlagPath              = $gateFlagPath
        OmitStartButton                 = [bool]($Behavior['OmitStartButton'])
        OfflineFakeSuccess              = [bool]($Behavior['OfflineFakeSuccess'])
        LateOfflineFakeSuccess          = [bool]($Behavior['LateOfflineFakeSuccess'])
        MergedSummaryHeading            = if ($Behavior.ContainsKey('MergedSummaryHeading')) { [bool]$Behavior['MergedSummaryHeading'] } else { $false }
        OfflineNoError                  = [bool]($Behavior['OfflineNoError'])
        LoseAuthOnReopen                = [bool]($Behavior['LoseAuthOnReopen'])
        LeaveResidualAfterLogout        = [bool]($Behavior['LeaveResidualAfterLogout'])
        SwappedPlayerOrder              = [bool]($Behavior['SwappedPlayerOrder'])
        ClippedSecondRow                = [bool]($Behavior['ClippedSecondRow'])
        ClippedButtonStub26px           = [bool]($Behavior['ClippedButtonStub26px'])
        MissingPeerLabelWithButton      = [bool]($Behavior['MissingPeerLabelWithButton'])
        ScrolledRows                    = $false
        FailReverseRestoreCount         = if ($Behavior.ContainsKey('FailReverseRestoreAfter')) { [int]$Behavior['FailReverseRestoreAfter'] } else { 999 }
        FailFinallyReverse              = [bool]($Behavior['FailFinallyReverse'])
        ThrowAfterOfflineRemove         = [bool]($Behavior['ThrowAfterOfflineRemove'])
        FailDumpCleanup                 = [bool]($Behavior['FailDumpCleanup'])
        FailDumpVerifyShellError        = [bool]($Behavior['FailDumpVerifyShellError'])
        LastDumpPath                    = ''
        DeviceFiles                     = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        DumpedPaths                     = [System.Collections.Generic.List[string]]::new()
        PrivateCanaryInXml              = if ($Behavior.ContainsKey('PrivateCanaryInXml')) { [string]$Behavior['PrivateCanaryInXml'] } else { '' }
        DeviceQemu                      = if ($Behavior.ContainsKey('DeviceQemu')) { [string]$Behavior['DeviceQemu'] } else { '1' }
        DeviceAvdName                   = if ($Behavior.ContainsKey('DeviceAvdName')) { [string]$Behavior['DeviceAvdName'] } else { 'bh07_api36' }
        DeviceApkPath                   = if ($Behavior.ContainsKey('DeviceApkPath')) { [string]$Behavior['DeviceApkPath'] } else { '/data/app/~~Ab_12-xy==/com.badmintonhub.badminton_hub-qr_Z==/base.apk' }
        DeviceApkSha256                 = if ($Behavior.ContainsKey('DeviceApkSha256')) { [string]$Behavior['DeviceApkSha256'] } else { [string]$Workspace.ApkSha256 }
        NowUtc                          = [datetime]::UtcNow
    }

    $renderScreenXml = {
        param($st)
        $nodes = [System.Collections.Generic.List[string]]::new()
        if (-not [string]::IsNullOrEmpty($st.PrivateCanaryInXml)) {
            [void]$nodes.Add((New-UiNodeXml -ContentDesc $st.PrivateCanaryInXml -Text 'sample-ui-text' -Hint 'sample-ui-hint' -Bounds '[10,10][200,50]'))
        }
        switch ($st.Screen) {
            'guest_home' {
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Buổi Chơi' -Bounds '[0,100][1080,200]'))
                [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Khám phá buổi công khai' -Clickable $true -Bounds '[40,240][1040,380]'))
                $guestBanner = if ($st.GuestBannerSecondLine) { "Chế độ xem`nBạn đang xem dưới dạng khách" } else { 'Bạn đang xem dưới dạng khách' }
                [void]$nodes.Add((New-UiNodeXml -ContentDesc $guestBanner -Bounds '[40,420][1040,500]'))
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
                if ($st.LoginEntryTransitions -and $st.GuestAccountDumps -lt 4) {
                    $loginLabel = if ($st.GuestAccountDumps -eq 1) { "Tài khoản`nĐăng Nhập / Đăng Ký" } else { 'Đăng Nhập / Đăng Ký' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $loginLabel -Clickable ($st.GuestAccountDumps -ne 2) -Enabled ($st.GuestAccountDumps -ne 3) -Bounds '[60,600][1020,720]'))
                } else {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng Nhập / Đăng Ký' -Clickable $true -Bounds '[60,600][1020,720]'))
                    if ($st.LoginEntryTransitions) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đăng Nhập / Đăng Ký' -Clickable $true -Enabled $false -Bounds '[60,730][1020,800]'))
                    }
                }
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
                if ($st.ReopenMixedGuestBanner -and $st.LaunchCalls -gt 1) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Chế độ xem`nBạn đang xem dưới dạng khách" -Bounds '[40,800][1040,880]'))
                }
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
                if ($st.NestedPeerRow) {
                    $guestStatus = if ($st.GuestPresent) { 'Có mặt' } else { 'Chưa điểm danh' }
                    $guestButton = if ($st.GuestPresent) { '' } else { New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1500][300,1580]' }
                    $guestRow = New-UiNodeXml -ContentDesc "Guest A`nĐã xác nhận · $guestStatus" -Bounds '[60,1360][1040,1610]' -Children $guestButton
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Member A`nĐã xác nhận · Chưa điểm danh" -Bounds '[40,1060][1040,1630]' -Children $guestRow))
                } elseif ($st.BottomCheckInMode) {
                    $memberStatus = if ($st.MemberPresent) { 'Có mặt' } else { 'Chưa điểm danh' }
                    $memberButton = if ($st.MemberPresent) { '' } else { New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Member A`nĐã xác nhận · $memberStatus" -Bounds '[40,1060][1040,1300]' -Children $memberButton))
                    $guestStatus = if ($st.GuestPresent) { 'Có mặt' } else { 'Chưa điểm danh' }
                    $guestButton = if ($st.GuestPresent) { '' } else { New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,2320][300,2400]' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Guest A`nĐã xác nhận · $guestStatus" -Bounds '[40,2200][1040,2400]' -Children $guestButton))
                } elseif ($st.MissingPeerLabelWithButton) {
                    # Adversarial AN6: Member A visible (no button), Guest A label missing from flat tree, but Guest A's button is visible below
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,1060][400,1120]'))
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã xác nhận · Có mặt' -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1500][300,1580]'))
                    }
                } elseif ($st.ClippedButtonStub26px -and (-not $st.ScrolledRows)) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[80,1060][400,1120]'))
                    $gStatus = if ($st.GuestPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $gStatus -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]'))
                    }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,2040][400,2100]'))
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã xác nhận · Chưa điểm danh' -Bounds '[80,2110][680,2170]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.MemberPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,2180][300,2206]'))
                    }
                } elseif ($st.ClippedSecondRow -and (-not $st.ScrolledRows)) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Guest A' -Bounds '[80,1060][400,1120]'))
                    $gStatus = if ($st.GuestPresent) { 'Đã xác nhận · Có mặt' } else { 'Đã xác nhận · Chưa điểm danh' }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc $gStatus -Bounds '[80,1130][680,1190]'))
                    if ($lc -ceq 'Đang diễn ra' -and (-not $st.GuestPresent)) {
                        [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,1200][300,1280]'))
                    }
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,2130][400,2170]'))
                } elseif ($st.SwappedPlayerOrder -or ($st.ClippedSecondRow -and $st.ScrolledRows) -or ($st.ClippedButtonStub26px -and $st.ScrolledRows)) {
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
                if ($st.TransientBannerActiveNow) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã kết thúc buổi chơi.' -Bounds '[40,2000][1040,2080]'))
                }
                if ($st.OfflineSecondLineMarker -and $st.OfflineErrorDumpsAfterSubmit -eq 2) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc "Thông báo`n$($st.OfflineSecondLineMarker)" -Bounds '[40,1970][1040,2070]'))
                }
                if ($st.OfflineErrorVisible) {
                    [void]$nodes.Add((New-UiNodeXml -ContentDesc 'Đã xảy ra lỗi. Vui lòng thử lại sau.' -Bounds '[40,2100][1040,2200]'))
                }
            }
            'finalize_dialog' {
                $reasonHint = if ($st.ReasonMode -cne 'partial') { 'Lý do *' } else { '' }
                $reasonText = if ($st.ReasonMode -ceq 'partial' -and -not $st.ReasonTexts.reason) { 'Lý do *' } else { $st.ReasonTexts.reason }
                $dialog = @(
                    (New-UiNodeXml -ContentDesc 'Chốt phí' -Bounds '[140,700][940,780]')
                    (New-UiNodeXml -Hint $reasonHint -Text $reasonText -ClassName 'android.widget.EditText' -Clickable $true -Focused ($st.ReasonFocus -ceq 'reason') -Bounds '[140,820][940,960]')
                    (New-UiNodeXml -ContentDesc 'Xác nhận' -Clickable $true -Bounds '[640,1040][920,1140]')
                )
                if ($st.ReasonMode -ceq 'wrong-field') {
                    $otherBounds = if ($st.ReasonTexts.other) { '[140,962][940,1026]' } else { '[140,970][940,1030]' }
                    $dialog += New-UiNodeXml -Hint 'Ghi chú thử nghiệm' -Text $st.ReasonTexts.other -ClassName 'android.widget.EditText' -Clickable $true -Focused ($st.ReasonFocus -ceq 'other') -Bounds $otherBounds
                }
                [void]$nodes.Add((New-UiNodeXml -Bounds '[120,680][960,1160]' -Children ($dialog -join '')))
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
            if ($FullArgs[3] -ceq 'cat' -and -not $state.DeviceFiles.Contains($FullArgs[4])) {
                return [pscustomobject]@{ ExitCode = 0; StdOut = "cat: $($FullArgs[4]): No such file or directory"; StdErr = '' }
            }
            if ($state.OfflineSubmitted) {
                $state.OfflineErrorDumpsAfterSubmit++
                if ($state.LateOfflineFakeSuccess -and $state.OfflineErrorDumpsAfterSubmit -ge 2) {
                    $state.Completed = $true
                    $state.OfflineErrorVisible = $false
                    $state.Screen = 'session_detail'
                }
                if ($state.TransientFakeSuccessBanner) {
                    $state.TransientBannerActiveNow = ($state.OfflineErrorDumpsAfterSubmit -eq 2)
                }
                if ($state.FakeSuccessOnlyDuringOfflineGate) {
                    if ((Test-Path -LiteralPath $state.GateActiveFlagPath) -and (-not $state.GateFakeSuccessInjected)) {
                        $state.GateFakeSuccessInjected = $true
                        $state.TransientBannerActiveNow = $true
                    } else {
                        $state.TransientBannerActiveNow = $false
                    }
                }
            }
            if ($state.Screen -ceq 'account_guest') { $state.GuestAccountDumps++ }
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
                $rmTarget = if ($FullArgs.Count -ge 6) { [string]$FullArgs[5] } else { '' }
                if ($state.FailDumpCleanup -and $ActionTag -ceq 'ui-dump-rm') {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'rm denied' }
                }
                [void]$state.DeviceFiles.Remove($rmTarget)
                $state.LastDumpPath = ''
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            if ($shCmd -ceq 'uiautomator') {
                $state.DumpCount++
                if ($FullArgs.Count -ge 6) {
                    $dp = [string]$FullArgs[5]
                    $state.LastDumpPath = $dp
                    [void]$state.DeviceFiles.Add($dp)
                    [void]$state.DumpedPaths.Add($dp)
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($state.LastDumpPath)"; StdErr = '' }
            }
            if ($shCmd -ceq 'dumpsys' -and $FullArgs[4] -ceq 'input') {
                if ($state.BottomCheckInMode -ceq 'adbfail') {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'error: closed' }
                }
                $navTop = if ($state.BottomCheckInMode -ceq 'covered') { 2310 } else { 2390 }
                $imeTop = if ($state.BottomCheckInMode -ceq 'ime') { 2000 } else { 2400 }
                $imeFlags = if ($state.BottomCheckInMode -ceq 'ime') { 'NOT_FOCUSABLE | TRUSTED_OVERLAY' } else { 'NOT_VISIBLE | NOT_TOUCHABLE' }
                $windows = @"
Input Dispatcher State:
  DispatchEnabled: true
  DispatchFrozen: false
  Displays:
    Display: 0
      logicalSize=1080x2400
      Windows:
        0: name=NavigationBar0, id=4, displayId=0, inputConfig=NOT_FOCUSABLE | TRUSTED_OVERLAY, alpha=1, frame=[0,${navTop}][1080,2400], touchableRegion=[0,${navTop}][1080,2400], token=0x4
        1: name=InputMethod, id=5, displayId=0, inputConfig=$imeFlags, alpha=1, frame=[0,$imeTop][1080,2400], touchableRegion=[0,$imeTop][1080,2400], token=0x5
        2: name=abc123 com.badmintonhub.badminton_hub/.MainActivity, id=6, displayId=0, inputConfig=0x0, alpha=1, frame=[0,0][1080,2400], touchableRegion=[0,0][1080,2400], token=0x6
  mMaximumObscuringOpacityForTouch: 0.8
"@
                if ($state.BottomCheckInMode -ceq 'unknown' -and $state.MemberPresent) {
                    $windows = $windows.Replace('touchableRegion=[0,0][1080,2400]', 'touchableRegion=<unknown>')
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = $windows; StdErr = '' }
            }
            if ($shCmd -ceq 'input') {
                $inOp = $FullArgs[4]
                if ($inOp -ceq 'text') {
                    [void]$state.TypedInputs.Add($FullArgs[5])
                    if ($state.Screen -ceq 'finalize_dialog' -and $state.ReasonFocus) {
                        $state.ReasonInputs++
                        if ($state.ReasonMode -ceq 'wrong-field') { $state.ReasonFocus = 'other' }
                        $value = ([string]$FullArgs[5]) -replace '%s', ' ' -replace "^'|'$", ''
                        if ($state.ReasonMode -ceq 'partial' -and $state.ReasonInputs -eq 1) { $value = $value.Substring(0, 4) }
                        $state.ReasonTexts[$state.ReasonFocus] += $value
                    }
                    return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                }
                if ($state.Screen -ceq 'finalize_dialog' -and $state.ReasonFocus) {
                    if ($inOp -ceq 'keycombination' -and $FullArgs[5] -ceq 'KEYCODE_CTRL_LEFT' -and $FullArgs[6] -ceq 'KEYCODE_A') {
                        $state.ReasonSelectAll = $true
                        return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                    }
                    if ($inOp -ceq 'keyevent' -and $FullArgs[5] -ceq 'KEYCODE_DEL' -and $state.ReasonSelectAll) {
                        $state.ReasonTexts[$state.ReasonFocus] = ''
                        $state.ReasonSelectAll = $false
                        $state.ReasonClears++
                        return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                    }
                }
                if ($inOp -ceq 'swipe') {
                    if ($state.ClippedSecondRow -or $state.ClippedButtonStub26px) {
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
                            elseif ($y -ge 600 -and $y -le 720) {
                                $state.LoginEntryTapDump = $state.GuestAccountDumps
                                $state.Screen = 'auth_login'
                            }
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
                            elseif ($state.BottomCheckInMode) {
                                if ($y -ge 1200 -and $y -le 1280) { $state.MemberPresent = $true }
                                elseif ($y -ge 2320 -and $y -lt 2400 -and $state.BottomCheckInMode -ceq 'safe') { $state.GuestPresent = $true }
                            }
                            elseif ($state.MissingPeerLabelWithButton) {
                                if ($y -ge 1500 -and $y -le 1580) { $state.GuestPresent = $true }
                            } elseif (($state.ClippedSecondRow -or $state.ClippedButtonStub26px) -and $state.ScrolledRows) {
                                if ($y -ge 1200 -and $y -le 1280) { $state.GuestPresent = $true }
                                elseif ($y -ge 1500 -and $y -le 1580) { $state.MemberPresent = $true }
                            } elseif ($state.ClippedSecondRow -or $state.ClippedButtonStub26px) {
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
                            if ($y -ge 820 -and $y -lt 960 -and $state.ReasonMode -cne 'miss') {
                                $state.ReasonFocus = 'reason'
                            } elseif ($y -ge 1040 -and $y -le 1140) {
                                $state.FinalizeConfirmTaps++
                                if ($state.ReasonTexts.reason -cne 'BH07 V2 Android finalize') { break }
                                $state.Finalized = $true
                                if ($state.ConflictBeforeRemove -and $state.ReverseActive) {
                                    $state.CustomReverseList = "UsbFfs tcp:54321 tcp:59999`n"
                                }
                                $state.Screen = 'session_finance'
                            }
                        }
                        'confirm_complete_dialog' {
                            if ($y -ge 1100 -and $x -ge 640) {
                                if ($state.ReverseActive) {
                                    $state.Completed = $true
                                    $state.MockDbStage = 'completed'
                                    [System.IO.File]::WriteAllText($appDoneFlagPath, 'completed', [System.Text.UTF8Encoding]::new($false))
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
            # AN14: Faithful ADB shell argument joining (`adb` joins args with spaces for /system/bin/sh -c)
            $joinedShell = ($FullArgs[3..($FullArgs.Count - 1)] -join ' ').Trim()
            if ($joinedShell -cmatch '^sh\s+-c\s+test\b') {
                # Unquoted nested `sh -c test ! -e ... && echo ABSENT || echo PRESENT`:
                # inner `sh -c` only sees `test` (exit 1), so outer shell prints PRESENT!
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'PRESENT'; StdErr = '' }
            }
            if ($joinedShell -cmatch "^if \[ ! -e '([^']+)' \]; then echo ABSENT; else echo PRESENT; fi$") {
                if ($state.FailDumpVerifyShellError) {
                    return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'sh: verify failed' }
                }
                $chkPath = $Matches[1]
                if ($state.FailDumpCleanup -or $state.DeviceFiles.Contains($chkPath)) {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = 'PRESENT'; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'ABSENT'; StdErr = '' }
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
        SleepBlock    = { param([int]$ms) $state.NowUtc = $state.NowUtc.AddMilliseconds($ms) }.GetNewClosure()
        UtcNowBlock   = { $state.NowUtc }.GetNewClosure()
    }
}

function Invoke-AoLifecycleControlRun {
    param($Workspace, $Mock, [string]$Label = 'ao-control', [string]$FixtureLabel = 'android-r1')

    Invoke-AndroidLifecycleRun -RepoRoot $Workspace.Root -FixtureLabel $FixtureLabel -Label $Label -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -OwnerEmail ('ownera' + '@' + 'example.test') -StepTimeoutMs 5000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $Mock.AdbRunner -InjectedFixtureRunner $Mock.FixtureRunner -InjectedSleepBlock $Mock.SleepBlock -InjectedUtcNowBlock $Mock.UtcNowBlock
}

try {
    Invoke-Control 'AO1_guest_home_banner_on_second_line' {
        $ws = New-MockAndroidWorkspace -Name 'ao1-guest'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ GuestBannerSecondLine = $true }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.steps.step_a.status 'PASS' 'Cold launch recognizes Guest banner on a later line'
        Assert-Equal $res.Receipt.steps.step_f.status 'PASS' 'Home after logout recognizes the same banner shape'
    }

    Invoke-Control 'AO1_reopen_mixed_owner_guest_tree_fails_closed' {
        $ws = New-MockAndroidWorkspace -Name 'ao1-reopen'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ ReopenMixedGuestBanner = $true }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.case_error 'REOPEN_NOT_LOGGED_IN' 'Guest banner overrides simultaneously visible Owner markers'
        Assert-Equal $res.Receipt.steps.step_f.status 'NOT_RUN' 'Logout must not follow a failed reopen'
    }

    Invoke-Control 'AO1_offline_success_markers_on_second_line_after_error' {
        $i = 0
        foreach ($marker in @('Tổng kết buổi', 'Hoàn tất buổi thành công')) {
            $i++
            $ws = New-MockAndroidWorkspace -Name "ao1-offline-$i"
            $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OfflineSecondLineMarker = $marker }
            $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
            Assert-Equal $res.Receipt.case_error 'OFFLINE_FAKE_SUCCESS' 'Later-line success is rejected even after an error sample'
            Assert-Equal $mock.State.OfflineErrorDumpsAfterSubmit 2 'Second sample contained the false success'
            Assert-Equal $res.Receipt.steps.step_d.status 'NOT_RUN' 'Online retry must not follow fake success'
        }
    }

    Invoke-Control 'AO2_login_wait_requires_exact_clickable_enabled_node' {
        $ws = New-MockAndroidWorkspace -Name 'ao2-login'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ LoginEntryTransitions = $true }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.steps.step_a.status 'PASS' 'Login waits past merged, non-clickable, and disabled samples'
        Assert-Equal $mock.State.LoginEntryTapDump 4 'First tap targets the exact clickable and enabled button'
    }

    Invoke-Control 'AO3_merged_member_cannot_borrow_nested_peer_button_or_status' {
        $ws = New-MockAndroidWorkspace -Name 'ao3-nested'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ NestedPeerRow = $true }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.case_error 'UI_NODE_NOT_FOUND' 'Mixed subtree cannot prove a Member row'
        Assert-True (-not $mock.State.AdbActions.Contains('tap:checkin:Member A')) 'Must not tap the nested Guest button for Member'
        Assert-True (-not $mock.State.GuestPresent) 'Guest state must not change during Member check-in'

        $guest = New-UiNodeXml -ContentDesc "Guest A`nĐã xác nhận · Có mặt" -Bounds '[80,1420][1020,1470]'
        $member = New-UiNodeXml -ContentDesc "Member A`nĐã xác nhận · Chưa điểm danh" -Bounds '[40,1300][1040,1520]' -Children $guest
        $tree = Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @($member))
        Assert-True ($null -eq (Get-ScopedPlayerRowRegion -UiTree $tree -PlayerName 'Member A' -AllPlayerNames @('Member A', 'Guest A'))) 'Nested peer status cannot verify Member after tap'
    }

    Invoke-Control 'AO3_rejects_two_status_lines_and_section_in_row' {
        $name = New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,1300][400,1360]'
        foreach ($secondLine in @('Đã xác nhận · Có mặt', 'Danh sách đăng ký')) {
            $status = New-UiNodeXml -ContentDesc "Đã xác nhận · Chưa điểm danh`n$secondLine" -Bounds '[80,1370][680,1450]'
            $row = New-UiNodeXml -Bounds '[40,1290][1040,1510]' -Children ($name + $status)
            $tree = Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @($row))
            Assert-True ($null -eq (Get-ScopedPlayerRowRegion -UiTree $tree -PlayerName 'Member A' -AllPlayerNames @('Member A', 'Guest A'))) 'Each status line counts and section headings invalidate a row wrapper'
        }
    }

    Invoke-Control 'AO4_bottom_button_requires_proven_touch_target' {
        foreach ($mode in @('covered', 'ime', 'unknown', 'safe')) {
            $ws = New-MockAndroidWorkspace -Name "ao4-$mode"
            $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ BottomCheckInMode = $mode }
            $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
            if ($mode -ceq 'safe') {
                Assert-Equal $res.Receipt.steps.step_b.status 'PASS' 'Fully visible bottom button can be used after window check'
                Assert-True $mock.State.GuestPresent 'Safe bottom button actually checks in Guest'
            } else {
                Assert-Equal $res.Receipt.case_error 'UI_TAP_REGION_UNSAFE' 'Covered or unknown touch target fails closed'
                Assert-True (-not $mock.State.AdbActions.Contains('tap:checkin:Guest A')) 'Unsafe coordinates must never be tapped'
            }
        }
    }

    Invoke-Control 'ARA1_touch_target_adb_failure_is_collection_error' {
        $ws = New-MockAndroidWorkspace -Name 'ara1-adbfail'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ BottomCheckInMode = 'adbfail' }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.case_error 'UI_ADB_COMMAND_FAILED' 'Window query failure is not reported as an unsafe touch target'
        Assert-Equal $res.ExitCode 1 'Collection error exits 1'
        Assert-True (-not $mock.State.AdbActions.Contains('tap:checkin:Guest A')) 'No tap without a proven touch target'
    }

    Invoke-Control 'ARA1_unsafe_sample_does_not_block_scroll' {
        $ws = New-MockAndroidWorkspace -Name 'ara1-scroll'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ BottomCheckInMode = 'covered' }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $res.Receipt.case_error 'UI_TAP_REGION_UNSAFE' 'Still covered after scrolling fails closed'
        $acts = @($mock.State.AdbActions)
        $firstCheck = [array]::IndexOf($acts, 'checkin_touch_target')
        $lastSwipe = [array]::LastIndexOf($acts, 'swipe')
        Assert-True ($firstCheck -ge 0 -and $lastSwipe -gt $firstCheck) 'Unsafe sample is followed by a scroll attempt'
    }

    Invoke-Control 'AO5_missed_reason_focus_does_not_type_or_confirm' {
        $ws = New-MockAndroidWorkspace -Name 'ao5-miss'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ ReasonMode = 'miss' }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal @($mock.State.AdbActions | Where-Object { $_ -ceq 'input_text:finalize_reason' }).Count 0 'A missed tap must not issue a text command'
        Assert-Equal $mock.State.FinalizeConfirmTaps 0 'A missed tap must not submit'
        Assert-Equal $res.Receipt.case_error 'UI_NODE_NOT_FOUND' 'Unverified reason fails closed'
    }

    Invoke-Control 'AO5_partial_reason_is_cleared_before_retry' {
        $ws = New-MockAndroidWorkspace -Name 'ao5-partial'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ ReasonMode = 'partial' }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-Equal $mock.State.ReasonClears 1 'Clear the partial value once'
        Assert-Equal $mock.State.ReasonInputs 2 'Type once more after clearing'
        Assert-Equal $mock.State.FinalizeConfirmTaps 1 'Submit only the verified value'
        Assert-Equal $res.Receipt.steps.step_b.status 'PASS' 'Recovered partial reason'
    }

    Invoke-Control 'AO5_matching_text_in_other_edittext_never_confirms' {
        $ws = New-MockAndroidWorkspace -Name 'ao5-wrong'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ ReasonMode = 'wrong-field' }
        $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
        Assert-True ($mock.State.ReasonTexts.other.StartsWith('BH07 V2 Android finalize')) 'Another field received the expected input'
        Assert-Equal $mock.State.ReasonTexts.reason '' 'Reason field remained empty'
        Assert-Equal $mock.State.FinalizeConfirmTaps 0 'A match in another field must never be submitted'
        Assert-Equal $res.Receipt.case_error 'UI_NODE_NOT_FOUND' 'Wrong field fails closed'
    }

    Invoke-Control 'AO6_diagnostic_is_structural_and_anchored_to_repo' {
        $ws = New-MockAndroidWorkspace -Name 'ao6-redacted'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OmitStartButton = $true; PrivateCanaryInXml = 'sample-ui-label' }
        Push-Location -LiteralPath $scratchDir
        try { $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock } finally { Pop-Location }
        $rel = ".build/android-local-private/ui-diag/run-$($res.Receipt.invocation_id).xml"
        $path = Join-Path $ws.Root $rel
        Assert-True (Test-Path -LiteralPath $path -PathType Leaf) 'Diagnostic is under RepoRoot even from a different working directory'
        $xml = [IO.File]::ReadAllText($path)
        Assert-True ($xml.Contains('[10,10][200,50]') -and $xml.Contains('&lt;redacted&gt;')) 'Diagnostic retains structural evidence'
        Assert-True ($xml -cnotmatch 'sample-ui-(label|text|hint)') 'Raw node description, text and hint are absent'
        Assert-True (($res.Receipt | ConvertTo-Json -Depth 12) -cnotmatch 'ui-diag|ui-dump-prefix|sample-ui-') 'No diagnostic path or payload in receipt'
    }

    Invoke-Control 'AO6_diagnostic_refuses_reparse_directory_and_target' {
        $ws = New-MockAndroidWorkspace -Name 'ao6-reparse'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OmitStartButton = $true }
        $parent = Join-Path $ws.Root '.build/android-local-private'
        $diagDir = Join-Path $parent 'ui-diag'
        $outside = Join-Path $ws.Root 'diagnostic-link-target'
        New-Item -ItemType Directory -Path $parent, $outside | Out-Null
        $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        New-Item -ItemType $linkType -Path $diagDir -Target $outside | Out-Null
        try {
            $res = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $mock
            Assert-Equal $res.Receipt.case_error 'UI_WAIT_TIMEOUT' 'Diagnostic rejection preserves the original failure'
            Assert-Equal @(Get-ChildItem -LiteralPath $outside -Force).Count 0 'Directory link must not redirect diagnostic writes'
        } finally {
            [IO.Directory]::Delete($diagDir)
        }
        New-Item -ItemType Directory -Path $diagDir | Out-Null
        $id = 'a06a06a06a06'
        $target = Join-Path $diagDir "run-$id.xml"
        New-Item -ItemType $linkType -Path $target -Target $outside | Out-Null
        try {
            $refused = $false
            try {
                Save-AndroidUiLastDiagnostic -RepoRoot $ws.Root -InvocationId $id -DiagnosticXml '<ui-dump-prefix/>'
            } catch [IO.IOException] { $refused = $true }
            Assert-True $refused 'An existing diagnostic target must be refused'
            Assert-Equal @(Get-ChildItem -LiteralPath $outside -Force).Count 0 'No target contents were written'
        } finally {
            [IO.Directory]::Delete($target)
        }
    }

    Invoke-Control 'AO7_latest_direct_sample_and_same_label_isolation' {
        $ws = New-MockAndroidWorkspace -Name 'ao7-samples'
        $reasonMock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ ReasonMode = 'wrong-field' }
        $offlineMock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OfflineSecondLineMarker = 'Hoàn tất buổi thành công' }
        $earlyMock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ DeviceQemu = '0' }
        $reason = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $reasonMock
        $early = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $earlyMock -FixtureLabel 'android-r2'
        $offline = Invoke-AoLifecycleControlRun -Workspace $ws -Mock $offlineMock -FixtureLabel 'android-r3'
        $dir = Join-Path $ws.Root '.build/android-local-private/ui-diag'
        $reasonPath = Join-Path $dir "run-$($reason.Receipt.invocation_id).xml"
        $earlyPath = Join-Path $dir "run-$($early.Receipt.invocation_id).xml"
        $offlinePath = Join-Path $dir "run-$($offline.Receipt.invocation_id).xml"
        Assert-True (-not (Test-Path -LiteralPath $earlyPath)) 'A run failing before any dump must not inherit a sample'
        Assert-Equal $earlyMock.State.DumpCount 0 'Early failure precedes collection'
        Assert-Equal @(Get-ChildItem -LiteralPath $dir -File).Count 2 'Same label still yields two separate files'
        $reasonXml = [IO.File]::ReadAllText($reasonPath)
        $offlineXml = [IO.File]::ReadAllText($offlinePath)
        Assert-True ($reasonXml.Contains('[140,962][940,1026]')) 'Reason diagnostic uses the dump after typing, not the initial wait'
        Assert-True ($offlineXml.Contains('[40,1970][1040,2070]')) 'Offline diagnostic uses the direct dump with the false success'
    }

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
            @{ Argv = @('-FixtureLabel', 'android-r100', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-Label', 'BAD_LABEL', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-OutDir', '.build/bh07-android-lifecycle', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-OutDir', 'scripts/outside', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-PackageName', 'com.other.app', '-DryRun'); Expected = 'GUARD_INVALID_PACKAGE' },
            @{ Argv = @('-FixtureLabel', 'android-r1', '-ExpectedAvdName', 'rogue_avd', '-DryRun'); Expected = 'GUARD_INVALID_AVD' },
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

        $parseCases = @(
            @{ Xml = ''; Subcode = 'XML_EMPTY' },
            @{ Xml = '<notHierarchy/>'; Subcode = 'XML_ROOT_NOT_HIERARCHY' },
            @{ Xml = '<hierarchy><node'; Subcode = 'XML_UNEXPECTED_EOF' },
            @{ Xml = '<hierarchy><node text="ownera@example.test'; Subcode = 'XML_UNEXPECTED_EOF' },
            @{ Xml = '<?xml version="1.0"?>'; Subcode = 'XML_EMPTY' },
            @{ Xml = ('<hierarchy>' + [char]1 + '</hierarchy>'); Subcode = 'XML_INVALID_CHAR' },
            @{ Xml = '<!DOCTYPE foo><hierarchy/>'; Subcode = 'XML_OTHER' }
        )
        foreach ($case in $parseCases) {
            $threw = $false
            try {
                $null = Parse-AndroidUiXml -XmlText $case.Xml
            } catch {
                $threw = $true
                Assert-Equal (Get-AndroidUiErrorCode -Exception $_.Exception) 'UI_XML_PARSE_FAILED' "Malformed/DTD XML fails with UI_XML_PARSE_FAILED"
                Assert-Equal $_.Exception.Data['AndroidUiXmlSubcode'] $case.Subcode "Fixed XML detail code"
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
            if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
            if ($fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' } }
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
                if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' } }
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
                if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' } }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'STILL_WAITING' -Bounds '[0,0][100,100]'))); StdErr = '' }
            }) -Condition ({ param($t) $false })
        } catch {
            $toCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $toCode 'UI_WAIT_TIMEOUT' "Deadline triggers UI_WAIT_TIMEOUT"
    }

    Invoke-Control 'android_ui_xml_parse_retry_with_shared_deadline' {
        foreach ($mode in @('recovers', 'persistent', 'adb_timeout_after_parse', 'forbidden_after_parse')) {
            $clock = @{ Now = [datetime]'2026-12-02T00:00:00Z'; Reads = 0; Conditions = 0 }
            $deadline = $clock.Now.AddMilliseconds(120)
            $waitArgs = @{
                AdbExe = 'mock-adb'
                DeviceSerial = 'emulator-5554'
                DeadlineUtc = $deadline
                PollIntervalMs = 50
                UtcNowBlock = { $clock.Now }.GetNewClosure()
                SleepBlock = { param($ms) $clock.Now = $clock.Now.AddMilliseconds($ms) }.GetNewClosure()
                Condition = { param($tree) $clock.Conditions++; return $true }.GetNewClosure()
                ForbiddenCondition = { param($tree) $mode -ceq 'forbidden_after_parse' }.GetNewClosure()
                InjectedAdbRunner = {
                    param($argv, $timeout, $tag)
                    if ($timeout -gt ($deadline - $clock.Now).TotalMilliseconds) {
                        throw 'ADB timeout exceeds original deadline'
                    }
                    if ($argv[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                    if ($tag -ceq 'uiautomator-dump') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($argv[5])"; StdErr = '' } }
                    $clock.Reads++
                    if ($clock.Reads -eq 2 -and $mode -ceq 'adb_timeout_after_parse') {
                        return [pscustomobject]@{ TimedOut = $true }
                    }
                    $xml = if ($clock.Reads -eq 1 -or $mode -ceq 'persistent') { '<hierarchy><node' } else { '<hierarchy/>' }
                    return [pscustomobject]@{ ExitCode = 0; StdOut = $xml; StdErr = '' }
                }.GetNewClosure()
            }
            $result = $null
            $code = ''
            try { $result = Wait-AndroidUiCondition @waitArgs }
            catch { $code = Get-AndroidUiErrorCode -Exception $_.Exception }
            $expected = @{
                recovers = ''
                persistent = 'UI_XML_PARSE_FAILED'
                adb_timeout_after_parse = 'UI_ADB_TIMEOUT'
                forbidden_after_parse = 'UI_FORBIDDEN_STATE'
            }
            Assert-Equal $code $expected[$mode] "Final code for $mode"
            if ($mode -ceq 'persistent') {
                Assert-Equal $clock.Now $deadline "Persistent parse failure uses the original budget"
                Assert-Equal $clock.Reads 3 "No additional read at the deadline"
            } else {
                Assert-Equal $clock.Reads 2 "Wait retried one malformed dump"
            }
            if ($mode -ceq 'recovers') {
                Assert-True $result.Result "A valid sample after malformed XML satisfies the wait"
                Assert-Equal $clock.Conditions 1 "Condition ran only on the valid sample"
            } else {
                Assert-Equal $clock.Conditions 0 "Failed samples and forbidden state cannot satisfy the wait"
            }
        }
    }

    Invoke-Control 'android_ui_dump_not_ready_retry_and_deadline' {
        foreach ($mode in @('recovery', 'persistent', 'deadline_after_null_root', 'deadline_without_sample')) {
            $clock = @{ Now = [datetime]'2026-12-02T00:00:00Z'; Dumps = 0; Reads = 0; Conditions = 0; FileExists = $true }
            $deadline = $clock.Now.AddMilliseconds(120)
            $waitArgs = @{
                AdbExe = 'mock-adb'
                DeviceSerial = 'emulator-5554'
                DeadlineUtc = $deadline
                PollIntervalMs = 50
                UtcNowBlock = { $clock.Now }.GetNewClosure()
                SleepBlock = { param($ms) $clock.Now = $clock.Now.AddMilliseconds($ms) }.GetNewClosure()
                Condition = { param($tree) $clock.Conditions++; return ($tree.NodeCount -eq 0) }.GetNewClosure()
                InjectedAdbRunner = {
                    param($argv, $timeout, $tag)
                    Assert-True ($timeout -gt 0 -and $timeout -le ($deadline - $clock.Now).TotalMilliseconds) 'ADB uses the remaining wait budget'
                    if ($argv[3] -ceq 'rm') {
                        $clock.FileExists = $false
                        return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                    }
                    if ($tag -ceq 'uiautomator-dump') {
                        Assert-True (-not $clock.FileExists) 'Old hierarchy removed before dump'
                        $clock.Dumps++
                        if ($mode -ceq 'deadline_without_sample' -or ($mode -ceq 'deadline_after_null_root' -and $clock.Dumps -eq 2)) {
                            $clock.Now = $clock.Now.AddMilliseconds($timeout)
                            return [pscustomobject]@{ TimedOut = $true }
                        }
                        if ($clock.Dumps -eq 1 -or $mode -ceq 'persistent') {
                            return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = 'ERROR: null root node returned by UiTestAutomationBridge.' }
                        }
                        $clock.FileExists = $true
                        return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($argv[5])"; StdErr = '' }
                    }
                    $clock.Reads++
                    Assert-True $clock.FileExists 'Only a generated hierarchy reaches cat'
                    return [pscustomobject]@{ ExitCode = 0; StdOut = '<hierarchy/>'; StdErr = '' }
                }.GetNewClosure()
            }
            $result = $null
            $code = ''
            try { $result = Wait-AndroidUiCondition @waitArgs }
            catch { $code = Get-AndroidUiErrorCode -Exception $_.Exception }
            if ($mode -ceq 'recovery') {
                Assert-Equal $code '' 'Recovered after null root'
                Assert-True $result.Result 'Fresh dump satisfied the condition'
                Assert-Equal $clock.Dumps 2 'Retried once'
                Assert-Equal $clock.Reads 1 'Read only the successful dump'
                Assert-Equal $clock.Conditions 1 'Evaluated only the successful dump'
            } else {
                $expectedCode = if ($mode -ceq 'deadline_without_sample') { 'UI_WAIT_TIMEOUT' } else { 'UI_DUMP_NOT_READY' }
                $expectedDumps = @{ persistent = 3; deadline_after_null_root = 2; deadline_without_sample = 1 }
                Assert-Equal $code $expectedCode "Fail-closed code for $mode"
                Assert-Equal $clock.Dumps $expectedDumps[$mode] "No dump started after deadline for $mode"
                Assert-Equal $clock.Now $deadline "Original deadline used for $mode"
                Assert-Equal $clock.Reads 0 'Did not read an unconfirmed dump'
                Assert-Equal $clock.Conditions 0 'Did not evaluate a missing hierarchy'
            }
        }
    }

    Invoke-Control 'android_ui_dump_rejects_wrong_path_and_cat_diagnostic' {
        $previousDiagnostics = $script:AndroidUiXmlFailures
        $script:AndroidUiXmlFailures = [System.Collections.Generic.List[object]]::new()
        try {
            foreach ($mode in @('missing_confirmation', 'wrong_path', 'stderr_error', 'missing_file', 'non_xml')) {
                $seen = @{ Reads = 0 }
                $adb = {
                    param($argv, $timeout, $tag)
                    if ($argv[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                    if ($tag -ceq 'uiautomator-dump') {
                        $confirmation = switch ($mode) {
                            'missing_confirmation' { '' }
                            'wrong_path' { "UI hierarchy dumped to: $($argv[5]).old" }
                            default { "UI hierarchy dumped to: $($argv[5])`r`n" }
                        }
                        $stderr = if ($mode -ceq 'stderr_error') { 'ERROR: Unable to write UI hierarchy.' } else { '' }
                        return [pscustomobject]@{ ExitCode = 0; StdOut = $confirmation; StdErr = $stderr }
                    }
                    $seen.Reads++
                    $output = if ($mode -ceq 'missing_file') { "cat: $($argv[4]): No such file or directory" } else { "$([char]0xFEFF)`t diagnostic" }
                    return [pscustomobject]@{ ExitCode = 0; StdOut = $output; StdErr = '' }
                }.GetNewClosure()
                $code = ''
                try { $null = Get-AndroidUiDump -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -InjectedAdbRunner $adb }
                catch { $code = Get-AndroidUiErrorCode -Exception $_.Exception }
                $expectedCode = if ($mode -in @('missing_confirmation', 'wrong_path')) { 'UI_DUMP_NOT_READY' } else { 'UI_DUMP_FAILED' }
                $expectedReads = if ($mode -in @('missing_file', 'non_xml')) { 1 } else { 0 }
                Assert-Equal $code $expectedCode "Rejects invalid ADB output for $mode"
                Assert-Equal $seen.Reads $expectedReads "Only reads this run's confirmed path for $mode"
                Assert-Equal $script:AndroidUiXmlFailures.Count 0 "No parser diagnostic for $mode"
            }
        } finally {
            $script:AndroidUiXmlFailures = $previousDiagnostics
        }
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
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-pass' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 5000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock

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
        Assert-Equal $res.Receipt['gates']['post_logout_completed']['counts']['complete_operations'] 1 "Post-logout ops=1"
        Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"
        Assert-Equal $res.Receipt['cleanup']['fixture_verified_absent'] $true "Fixture verified absent"
        Assert-True $mock.State.ReverseActive "adb reverse restored"
        Assert-Equal $mock.State.ReverseRemoveCalls 1 "adb reverse removed once"
        Assert-True ($mock.State.ForceStopCalls -ge 1) "force-stop ran"
    }

    Invoke-Control 'android_e2e_node_not_found_fails_with_fixed_code_and_runs_cleanup' {
        $ws = New-MockAndroidWorkspace -Name 'e2e-missing-node'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ OmitStartButton = $true }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-miss' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 250 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock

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
        $res1 = Invoke-AndroidLifecycleRun -RepoRoot $ws1.Root -FixtureLabel 'android-r1' -Label 'ctrl-fake' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock1.AdbRunner -InjectedFixtureRunner $mock1.FixtureRunner -InjectedSleepBlock $mock1.SleepBlock -InjectedUtcNowBlock $mock1.UtcNowBlock
        Assert-Equal $res1.ExitCode 2 "Offline fake success exits 2"
        Assert-Equal $res1.Receipt['case_error'] 'OFFLINE_FAKE_SUCCESS' "Exact OFFLINE_FAKE_SUCCESS code"
        Assert-Equal $res1.Receipt['cleanup']['cleanup_ok'] $true "Cleanup restored reverse and deleted fixture"
        Assert-True $mock1.State.ReverseActive "Reverse restored in finally"

        $ws2 = New-MockAndroidWorkspace -Name 'e2e-no-err'
        $mock2 = New-MockAndroidAppHarness -Workspace $ws2 -Behavior @{ OfflineNoError = $true }
        $res2 = Invoke-AndroidLifecycleRun -RepoRoot $ws2.Root -FixtureLabel 'android-r1' -Label 'ctrl-noerr' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 250 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock2.AdbRunner -InjectedFixtureRunner $mock2.FixtureRunner -InjectedSleepBlock $mock2.SleepBlock -InjectedUtcNowBlock $mock2.UtcNowBlock
        Assert-Equal $res2.ExitCode 2 "Offline missing error exits 2"
        Assert-Equal $res2.Receipt['case_error'] 'OFFLINE_ERROR_MISSING' "Exact OFFLINE_ERROR_MISSING code"
        Assert-Equal $res2.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok after missing error"
    }

    Invoke-Control 'android_e2e_offline_gate_has_operation_fails_exit_2' {
        $ws = New-MockAndroidWorkspace -Name 'e2e-offgate-op1' -DbConfig @{ offline_complete_operations = 1 }
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-offop1' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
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
            $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label "ctrl-c$badCount" -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
            Assert-Equal $res.ExitCode 2 "Completed ops=$badCount exits 2"
            Assert-Equal $res.Receipt['case_error'] 'GATE_NONZERO_EXIT' "Completed gate nonzero detected for $badCount"
            Assert-Equal $res.Receipt['steps']['step_e']['attempted'] $false "Stopped before step e"
            Assert-Equal $res.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok for completed=$badCount"
        }
    }

    Invoke-Control 'android_e2e_reopen_lost_session_and_logout_residual_fail_exit_2' {
        $ws1 = New-MockAndroidWorkspace -Name 'e2e-reopen-lost'
        $mock1 = New-MockAndroidAppHarness -Workspace $ws1 -Behavior @{ LoseAuthOnReopen = $true }
        $res1 = Invoke-AndroidLifecycleRun -RepoRoot $ws1.Root -FixtureLabel 'android-r1' -Label 'ctrl-reopen' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock1.AdbRunner -InjectedFixtureRunner $mock1.FixtureRunner -InjectedSleepBlock $mock1.SleepBlock -InjectedUtcNowBlock $mock1.UtcNowBlock
        Assert-Equal $res1.ExitCode 2 "Lost session on reopen exits 2"
        Assert-Equal $res1.Receipt['case_error'] 'REOPEN_NOT_LOGGED_IN' "Exact REOPEN_NOT_LOGGED_IN code"
        Assert-Equal $res1.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"

        $ws2 = New-MockAndroidWorkspace -Name 'e2e-logout-res'
        $mock2 = New-MockAndroidAppHarness -Workspace $ws2 -Behavior @{ LeaveResidualAfterLogout = $true }
        $res2 = Invoke-AndroidLifecycleRun -RepoRoot $ws2.Root -FixtureLabel 'android-r1' -Label 'ctrl-logout' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock2.AdbRunner -InjectedFixtureRunner $mock2.FixtureRunner -InjectedSleepBlock $mock2.SleepBlock -InjectedUtcNowBlock $mock2.UtcNowBlock
        Assert-Equal $res2.ExitCode 2 "Residual data after logout exits 2"
        Assert-Equal $res2.Receipt['case_error'] 'LOGOUT_RESIDUAL_DATA' "Exact LOGOUT_RESIDUAL_DATA code"
        Assert-Equal $res2.Receipt['cleanup']['cleanup_ok'] $true "Cleanup ok"
    }

    Invoke-Control 'android_e2e_cleanup_always_restores_reverse_and_blocks_pass_on_cleanup_fail' {
        # Case A: crash immediately after removing adb reverse => finally restores reverse & cleans fixture
        $wsA = New-MockAndroidWorkspace -Name 'e2e-crash-offline'
        $mockA = New-MockAndroidAppHarness -Workspace $wsA -Behavior @{ ThrowAfterOfflineRemove = $true }
        $resA = Invoke-AndroidLifecycleRun -RepoRoot $wsA.Root -FixtureLabel 'android-r1' -Label 'ctrl-crash' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockA.AdbRunner -InjectedFixtureRunner $mockA.FixtureRunner -InjectedSleepBlock $mockA.SleepBlock -InjectedUtcNowBlock $mockA.UtcNowBlock
        Assert-Equal $resA.ExitCode 1 "Mid-offline crash exits 1 ERROR"
        Assert-True $mockA.State.ReverseActive "finally restored reverse after mid-offline crash"
        Assert-Equal $resA.Receipt['cleanup']['reverse_restored'] $true "reverse_restored=true"
        Assert-Equal $resA.Receipt['cleanup']['fixture_verified_absent'] $true "fixture cleaned after mid-offline crash"

        # Case B: all steps pass, but final reverse restore fails => verdict becomes ERROR exit 1 (never PASS)
        $wsB = New-MockAndroidWorkspace -Name 'e2e-rev-fail'
        $mockB = New-MockAndroidAppHarness -Workspace $wsB -Behavior @{ FailFinallyReverse = $true }
        $resB = Invoke-AndroidLifecycleRun -RepoRoot $wsB.Root -FixtureLabel 'android-r1' -Label 'ctrl-revfail' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockB.AdbRunner -InjectedFixtureRunner $mockB.FixtureRunner -InjectedSleepBlock $mockB.SleepBlock -InjectedUtcNowBlock $mockB.UtcNowBlock
        Assert-Equal $resB.ExitCode 1 "Failed final reverse restore blocks PASS and exits 1"
        Assert-Equal $resB.Receipt['verdict'] 'ERROR' "Verdict ERROR on reverse restore failure"
        Assert-Equal $resB.Receipt['cleanup']['cleanup_ok'] $false "cleanup_ok=false"

        # Case C: all steps pass, but fixture cleanup fails => verdict ERROR exit 1
        $wsC = New-MockAndroidWorkspace -Name 'e2e-cln-fail' -DbConfig @{ cleanup_fail_sql = $true }
        $mockC = New-MockAndroidAppHarness -Workspace $wsC
        $resC = Invoke-AndroidLifecycleRun -RepoRoot $wsC.Root -FixtureLabel 'android-r1' -Label 'ctrl-clnfail' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockC.AdbRunner -InjectedFixtureRunner $mockC.FixtureRunner -InjectedSleepBlock $mockC.SleepBlock -InjectedUtcNowBlock $mockC.UtcNowBlock
        Assert-Equal $resC.ExitCode 1 "Failed fixture cleanup blocks PASS and exits 1"
        Assert-Equal $resC.Receipt['verdict'] 'ERROR' "Verdict ERROR on cleanup failure"
        Assert-Equal $resC.Receipt['cleanup']['cleanup_ok'] $false "cleanup_ok=false"
    }

    Invoke-Control 'android_e2e_redaction_no_private_canaries_in_receipt_or_logs' {
        $canaryPass = 'CANARY_PASS_SECRET_9911'
        $canaryXml = 'CANARY_XML_NODE_VALUE_8822_aaaaaaaa-1111-4111-8111-111111111111'
        $ws = New-MockAndroidWorkspace -Name 'e2e-redact'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ PrivateCanaryInXml = $canaryXml }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-redact' -OutDir '.build/out-redact' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword $canaryPass -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock

        Assert-Equal $res.ExitCode 0 "Redaction control run exits 0"
        $receiptFile = Join-Path $ws.Root $res.Receipt['receipt_path']
        Assert-True (Test-Path -LiteralPath $receiptFile -PathType Leaf) "Receipt file written"
        $receiptRaw = [System.IO.File]::ReadAllText($receiptFile, [System.Text.UTF8Encoding]::new($false))
        Assert-True (-not $receiptRaw.Contains($canaryPass)) "Receipt does not contain password canary"
        Assert-True (-not $receiptRaw.Contains($canaryXml)) "Receipt does not contain XML canary"
        Assert-True (-not $receiptRaw.Contains('ownera@example.test')) "Receipt does not contain raw owner email"
        Assert-True (-not ($receiptRaw -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) "Receipt contains zero raw UUIDs"

        # Check all non-ownership output artifacts under .build/bh07-android-lifecycle also lack raw UUIDs
        $lcFiles = @(Get-ChildItem -LiteralPath (Join-Path $ws.Root '.build\bh07-android-lifecycle') -Recurse -File | Where-Object { $_.Name -notlike '*-ownership.json' })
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

    Invoke-Control 'android_e2e_xml_parse_private_artifact_and_step_a_retry' {
        $email = 'ownera@example.test'
        $password = 'CANARY_XML_PASSWORD_43&73'
        $escapedPassword = [System.Security.SecurityElement]::Escape($password)
        $badXml = '<?xml version="1.0"?><hierarchy>' +
            '<node class="android.widget.EditText" text="' + $email + '" content-desc="' + $escapedPassword + '"/>' +
            '<node class="android.widget.TextView" text="' + $escapedPassword + '" content-desc="ownera&#64;example.test"/>' +
            '<node text="' + $email + $escapedPassword
        $ws = New-MockAndroidWorkspace -Name 'e2e-xml-parse'
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $injectedAt = [System.Collections.Generic.HashSet[int]]::new()
        $adb = {
            param($argv, $timeout, $tag)
            if ($tag -ceq 'uiautomator-dump' -and $mock.State.Screen -ceq 'guest_home' -and $injectedAt.Add(0)) {
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = 'ERROR: null root node returned by UiTestAutomationBridge.' }
            }
            $res = & $mock.AdbRunner $argv $timeout $tag
            $typed = $mock.State.TypedInputs.Count
            if ($tag -ceq 'uiautomator-read' -and $mock.State.Screen -ceq 'auth_login' -and
                $typed -in @(1, 2) -and $injectedAt.Add($typed)) {
                return [pscustomobject]@{ ExitCode = 0; StdOut = $badXml; StdErr = '' }
            }
            return $res
        }.GetNewClosure()

        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'ctrl-xml-parse' -OutDir '.build/out-e2e' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail $email -OwnerPassword $password -StepTimeoutMs 5000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $adb -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
        Assert-Equal $res.ExitCode 0 "Step a recovered from null root at launch and malformed XML at both login reads"
        Assert-True ($injectedAt.Contains(0)) 'Cold-start null root was injected'
        Assert-True $res.Receipt.cleanup.ui_dump_verified_absent "Native dump cleanup is still required"
        $receiptText = [System.IO.File]::ReadAllText((Join-Path $ws.Root $res.Receipt.receipt_path))
        $receipt = $receiptText | ConvertFrom-Json -AsHashtable
        Assert-Equal $receipt.ui_xml_parse_failures.Count 2 "Only the two malformed XML samples recorded"
        Assert-Equal $receipt.ui_xml_parse_failures[0].wait_tag 'login_password_field' "Direct password field dump retried"
        Assert-Equal $receipt.ui_xml_parse_failures[1].wait_tag 'login_submit_button' "Scroll lookup retried without consuming a swipe"
        foreach ($diag in $receipt.ui_xml_parse_failures) {
            Assert-Equal $diag.subcode 'XML_UNEXPECTED_EOF' "Fixed parse subcode"
            Assert-Equal $diag.length_chars $badXml.Length "Original input length only"
            Assert-Equal $diag.has_xml_declaration $true "XML declaration recorded"
            Assert-True ($diag.artifact_path -cmatch '^\.build/bh07-android-lifecycle/private/run-[a-f0-9]{12}/ui-xml-[12]\.xml$') "Repo-relative private path"
            $artifact = [System.IO.File]::ReadAllText((Join-Path $ws.Root $diag.artifact_path))
            foreach ($secret in @($email, $password, $escapedPassword, 'ownera&#64;example.test')) {
                Assert-True (-not ($artifact.Contains($secret) -or $receiptText.Contains($secret))) "Diagnostic output omits credential representations"
            }
            [xml]$copy = $artifact
            $edit = $copy.SelectSingleNode('//node[@class="android.widget.EditText"]')
            Assert-True ($null -ne $edit -and -not $edit.HasAttribute('text') -and -not $edit.HasAttribute('content-desc')) "EditText values removed"
            $label = $copy.SelectSingleNode('//node[@class="android.widget.TextView"]')
            Assert-Equal $label.GetAttribute('text') '<redacted>' "Other text replaced with a fixed marker"
            Assert-Equal $label.GetAttribute('content-desc') '<redacted>' "Other content-desc replaced with a fixed marker"
        }
    }

    Invoke-Control 'android_isolated_single_line_mutants' {
        $tokens = $null; $errors = $null
        $runAst = [System.Management.Automation.Language.Parser]::ParseFile($runScriptPath, [ref]$tokens, [ref]$errors)
        $uiAst = [System.Management.Automation.Language.Parser]::ParseFile($uiLibPath, [ref]$tokens, [ref]$errors)

        $invokeRunAst = $runAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-AndroidLifecycleRun' }, $true)
        $findNodesAst = $uiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Find-AndroidUiNodes' }, $true)
        $getDumpAst = $uiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-AndroidUiDump' }, $true)

        # Mutant M1: Drop OFFLINE_FAKE_SUCCESS forbidden condition check in step (c) => run falsely PASSes (exit 0)
        $m1Pat = 'if\s*\(&\s*\$testOfflineForbidden\s+\$(?:lastSampleTree|preReconnectTree)\)\s*\{\s*Fail-LifecycleCheck\s*''OFFLINE_FAKE_SUCCESS''[^\}]+\}'
        Assert-Equal ([regex]::Matches($invokeRunAst.Extent.Text, $m1Pat)).Count 3 "Exact three OFFLINE_FAKE_SUCCESS checks in offline window, async DB gate poll, and pre-reconnect"
        $m1Text = ($invokeRunAst.Extent.Text -replace 'function\s+Invoke-AndroidLifecycleRun', 'function Invoke-AndroidLifecycleRunMut1') -replace $m1Pat, 'if ($false) { }'
        . ([scriptblock]::Create($m1Text))
        $wsM1 = New-MockAndroidWorkspace -Name 'mut-m1'
        $mockM1 = New-MockAndroidAppHarness -Workspace $wsM1 -Behavior @{ TransientFakeSuccessBanner = $true }
        $resM1 = Invoke-AndroidLifecycleRunMut1 -RepoRoot $wsM1.Root -FixtureLabel 'android-r1' -Label 'mut1' -OutDir '.build/out-mut' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockM1.AdbRunner -InjectedFixtureRunner $mockM1.FixtureRunner -InjectedSleepBlock $mockM1.SleepBlock -InjectedUtcNowBlock $mockM1.UtcNowBlock
        Assert-Equal $resM1.ExitCode 0 "Mutant M1 dropping OFFLINE_FAKE_SUCCESS checks falsely PASSed E2E (exit 0)"
        Assert-Equal $resM1.Receipt['verdict'] 'PASS' "Mutant M1 falsely reported verdict PASS"
        Assert-Equal $resM1.Receipt['steps']['step_c']['status'] 'PASS' "Mutant M1 falsely passed step_c"
        Assert-Equal $resM1.Receipt['steps']['step_d']['attempted'] $true "Mutant M1 proceeded to step_d"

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
        $resM3 = Invoke-AndroidLifecycleRunMut3 -RepoRoot $wsM3.Root -FixtureLabel 'android-r1' -Label 'mut3' -OutDir '.build/out-mut' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 1000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockM3.AdbRunner -InjectedFixtureRunner $mockM3.FixtureRunner -InjectedSleepBlock $mockM3.SleepBlock -InjectedUtcNowBlock $mockM3.UtcNowBlock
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
        $m6Pat = 'if\s*\(\$null\s*-ne\s*\$DeadlineUtc\s*-and\s*\(\(&\s*\$nowFn\)\s*-gt\s*\[datetime\]\$DeadlineUtc\)\)\s*\{\s*Fail-AndroidUi\s*''UI_WAIT_TIMEOUT''[^\}]+\}'
        Assert-Equal ([regex]::Matches($getDumpAst.Extent.Text, $m6Pat)).Count 2 "Exact two post-dump deadline checks (post-cat and post-parse)"
        $m6Text = ($getDumpAst.Extent.Text -replace 'function\s+Get-AndroidUiDump', 'function Get-AndroidUiDumpMut6') -replace $m6Pat, ''
        . ([scriptblock]::Create($m6Text))
        $m6Clock = @{ Now = [datetime]'2026-12-02T00:00:00Z' }
        $m6Late = Get-AndroidUiDumpMut6 -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -TimeoutMs 100 -DeadlineUtc ($m6Clock.Now.AddMilliseconds(80)) -UtcNowBlock ({ $m6Clock.Now }.GetNewClosure()) -InjectedAdbRunner ({
            param($fa, $t, $tag)
            if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
            if ($fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' } }
            $m6Clock.Now = $m6Clock.Now.AddMilliseconds(130)
            return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'LATE_NODE' -Bounds '[0,0][100,100]'))); StdErr = '' }
        }.GetNewClosure())
        Assert-Equal $m6Late.NodeCount 1 "Mutant M6 falsely accepted UI dump arriving past deadline"
    }

    Invoke-Control 'android_ui_dump_stderr_guard_kills_mutant' {
        # Mutant M7: A valid-looking confirmation must never override a null root on stderr.
        $tokens = $null; $errors = $null
        $uiAst = [System.Management.Automation.Language.Parser]::ParseFile($uiLibPath, [ref]$tokens, [ref]$errors)
        $getDumpAst = $uiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-AndroidUiDump' }, $true)
        $stderrPattern = '\$dumpRes\.StdErr\b'
        Assert-Equal ([regex]::Matches($getDumpAst.Extent.Text, $stderrPattern)).Count 2 'Both dump error checks read stderr'
        $m7Text = ($getDumpAst.Extent.Text -replace 'function\s+Get-AndroidUiDump', 'function Get-AndroidUiDumpMut7') -replace $stderrPattern, "''"
        . ([scriptblock]::Create($m7Text))
        $dumpArgs = @{
            AdbExe = 'mock-adb'
            DeviceSerial = 'emulator-5554'
            InjectedAdbRunner = {
                param($argv, $timeout, $tag)
                if ($argv[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($tag -ceq 'uiautomator-dump') {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($argv[5])"; StdErr = 'ERROR: null root node returned by UiTestAutomationBridge.' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = '<hierarchy/>'; StdErr = '' }
            }
        }
        $stderrCode = ''
        try { $null = Get-AndroidUiDump @dumpArgs }
        catch { $stderrCode = Get-AndroidUiErrorCode -Exception $_.Exception }
        Assert-Equal $stderrCode 'UI_DUMP_NOT_READY' 'Real guard rejects confirmed dump with null root on stderr'
        Assert-Equal (Get-AndroidUiDumpMut7 @dumpArgs).NodeCount 0 'Mutant M7 falsely accepts the same dump'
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
        $resPass = Invoke-AndroidLifecycleRun -RepoRoot $wsPass.Root -FixtureLabel 'android-r3' -Label 'an1-scope' -OutDir '.build/out-an1' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockPass.AdbRunner -InjectedFixtureRunner $mockPass.FixtureRunner -InjectedSleepBlock $mockPass.SleepBlock -InjectedUtcNowBlock $mockPass.UtcNowBlock
        Assert-Equal $resPass.ExitCode 0 "Clean AN1 run exits 0"
        Assert-Equal $resPass.Receipt['request_id_continuity'] 'not_observed_ui_only' "Receipt declares request_id continuity not observed in UI-only mode"
        Assert-Equal $resPass.Receipt['payload_continuity'] 'not_observed_ui_only' "Receipt declares payload continuity not observed in UI-only mode"
        Assert-True ($null -ne $resPass.Receipt['declared_limits']['request_id_and_payload_continuity']) "Declared limits includes request_id/payload limit"
    }

    Invoke-Control 'android_an2_partial_seed_crash_recovery_and_hash_parity' {
        $ws = New-MockAndroidWorkspace -Name 'an2-crash' -DbConfig @{ fail_after_insert_seed_sql = $true }
        $mock = New-MockAndroidAppHarness -Workspace $ws
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an2-crash' -OutDir '.build/out-an2' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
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
        $resHash = Invoke-AndroidLifecycleRun -RepoRoot $wsHash.Root -FixtureLabel 'android-r1' -Label 'an2-hash' -OutDir '.build/out-an2h' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockHash.AdbRunner -InjectedFixtureRunner $fakeBadGateClosure -InjectedSleepBlock $mockHash.SleepBlock -InjectedUtcNowBlock $mockHash.UtcNowBlock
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

        # A failed operation deletion must preserve the audit needed for a retry.
        $wsLeak = New-MockAndroidWorkspace -Name 'an3-leak' -DbConfig @{ sibling_collision = $true; skip_delete_attendance_op = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsLeak -Action 'seed' -FixtureLabel 'android-r2').ExitCode 0 "Seed an3-leak"
        $clnLeak = Invoke-FixtureWithMockDocker -Workspace $wsLeak -Action 'cleanup' -FixtureLabel 'android-r2'
        Assert-True ($clnLeak.ExitCode -ne 0) 'A leftover record_attendance composite key fails cleanup'
        $afterFailedCleanup = [System.IO.File]::ReadAllText($wsLeak.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal $afterFailedCleanup['deleted'] $false 'Failed delete rolled back before deleting the fixture'
        Assert-True (@($afterFailedCleanup['audit_events']).Count -gt 0) 'Audit remains available for the next cleanup'
    }

    Invoke-Control 'android_an4_target_guards_block_unintended_targets_before_state_changes' {
        # Case 1: Physical device (ro.kernel.qemu = 0)
        $wsPhys = New-MockAndroidWorkspace -Name 'an4-phys'
        $mockPhys = New-MockAndroidAppHarness -Workspace $wsPhys -Behavior @{ DeviceQemu = '0' }
        $resPhys = Invoke-AndroidLifecycleRun -RepoRoot $wsPhys.Root -FixtureLabel 'android-r1' -Label 'an4-phys' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockPhys.AdbRunner -InjectedFixtureRunner $mockPhys.FixtureRunner -InjectedSleepBlock $mockPhys.SleepBlock -InjectedUtcNowBlock $mockPhys.UtcNowBlock
        Assert-Equal $resPhys.ExitCode 1 "Non-emulator ro.kernel.qemu=0 exits 1"
        Assert-Equal $mockPhys.State.ReverseSetCalls 0 "Blocked before reverse changes"
        Assert-Equal $mockPhys.State.ClearCalls 0 "Blocked before pm clear"

        # Case 2: Wrong AVD
        $wsAvd = New-MockAndroidWorkspace -Name 'an4-avd'
        $mockAvd = New-MockAndroidAppHarness -Workspace $wsAvd -Behavior @{ DeviceAvdName = 'other_avd_99' }
        $resAvd = Invoke-AndroidLifecycleRun -RepoRoot $wsAvd.Root -FixtureLabel 'android-r1' -Label 'an4-avd' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockAvd.AdbRunner -InjectedFixtureRunner $mockAvd.FixtureRunner -InjectedSleepBlock $mockAvd.SleepBlock -InjectedUtcNowBlock $mockAvd.UtcNowBlock
        Assert-Equal $resAvd.ExitCode 1 "Wrong AVD exits 1 before reverse/pm clear"
        Assert-Equal $mockAvd.State.ReverseSetCalls 0 "Wrong AVD blocked before reverse"
        Assert-Equal $mockAvd.State.ClearCalls 0 "Wrong AVD blocked before pm clear"

        # Case 3: Wrong APK SHA-256
        $wsApk = New-MockAndroidWorkspace -Name 'an4-apk'
        $mockApk = New-MockAndroidAppHarness -Workspace $wsApk -Behavior @{ DeviceApkSha256 = ('f' * 64) }
        $resApk = Invoke-AndroidLifecycleRun -RepoRoot $wsApk.Root -FixtureLabel 'android-r1' -Label 'an4-apk' -OutDir '.build/out-an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockApk.AdbRunner -InjectedFixtureRunner $mockApk.FixtureRunner -InjectedSleepBlock $mockApk.SleepBlock -InjectedUtcNowBlock $mockApk.UtcNowBlock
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
        $resAbs = Invoke-AndroidLifecycleRun -RepoRoot $wsAbs.Root -FixtureLabel 'android-r1' -Label 'an5-abs' -OutDir '.build/out-an5' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockAbs.AdbRunner -InjectedFixtureRunner $mockAbs.FixtureRunner -InjectedSleepBlock $mockAbs.SleepBlock -InjectedUtcNowBlock $mockAbs.UtcNowBlock
        Assert-Equal $resAbs.ExitCode 0 "Initial-absent run PASS ($($resAbs.Receipt['case_error']))"
        Assert-True (-not $mockAbs.State.ReverseActive) "Reverse restored to initial ABSENT in finally"
        Assert-Equal $resAbs.Receipt['cleanup']['reverse_initial_present'] $false "Receipt notes reverse_initial_present=false"
        Assert-Equal $resAbs.Receipt['cleanup']['reverse_restored'] $true "Receipt notes reverse_restored=true"

        # Case B: Conflicting reverse mapping on port 54321 rejected before any mutation
        $wsConf = New-MockAndroidWorkspace -Name 'an5-conf'
        $mockConf = New-MockAndroidAppHarness -Workspace $wsConf -Behavior @{ CustomReverseList = "UsbFfs tcp:54321 tcp:59999`n" }
        $resConf = Invoke-AndroidLifecycleRun -RepoRoot $wsConf.Root -FixtureLabel 'android-r1' -Label 'an5-conf' -OutDir '.build/out-an5' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockConf.AdbRunner -InjectedFixtureRunner $mockConf.FixtureRunner -InjectedSleepBlock $mockConf.SleepBlock -InjectedUtcNowBlock $mockConf.UtcNowBlock
        Assert-Equal $resConf.ExitCode 1 "Conflicting tcp:54321 mapping exits 1"
        Assert-Equal $mockConf.State.ReverseSetCalls 0 "Did not overwrite conflicting reverse mapping"
        Assert-Equal $mockConf.State.ClearCalls 0 "Stopped before pm clear on reverse conflict"
    }

    Invoke-Control 'android_an6_checkin_swapped_order_and_clipped_row' {
        $wsSwap = New-MockAndroidWorkspace -Name 'an6-swap'
        $mockSwap = New-MockAndroidAppHarness -Workspace $wsSwap -Behavior @{ SwappedPlayerOrder = $true }
        $resSwap = Invoke-AndroidLifecycleRun -RepoRoot $wsSwap.Root -FixtureLabel 'android-r1' -Label 'an6-swap' -OutDir '.build/out-an6' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockSwap.AdbRunner -InjectedFixtureRunner $mockSwap.FixtureRunner -InjectedSleepBlock $mockSwap.SleepBlock -InjectedUtcNowBlock $mockSwap.UtcNowBlock
        Assert-Equal $resSwap.ExitCode 0 "Swapped Guest->Member player order PASS ($($resSwap.Receipt['case_error']))"
        Assert-True ($mockSwap.State.MemberPresent -and $mockSwap.State.GuestPresent) "Both swapped players checked in"

        $wsClip = New-MockAndroidWorkspace -Name 'an6-clip'
        $mockClip = New-MockAndroidAppHarness -Workspace $wsClip -Behavior @{ ClippedSecondRow = $true }
        $resClip = Invoke-AndroidLifecycleRun -RepoRoot $wsClip.Root -FixtureLabel 'android-r1' -Label 'an6-clip' -OutDir '.build/out-an6' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockClip.AdbRunner -InjectedFixtureRunner $mockClip.FixtureRunner -InjectedSleepBlock $mockClip.SleepBlock -InjectedUtcNowBlock $mockClip.UtcNowBlock
        Assert-Equal $resClip.ExitCode 0 "Clipped second row scrolled cleanly into view and checked in ($($resClip.Receipt['case_error']))"
        Assert-True ($mockClip.State.MemberPresent -and $mockClip.State.GuestPresent) "Both players checked in after scroll"
    }

    Invoke-Control 'android_an7_late_offline_fake_success_with_merged_summary' {
        $ws = New-MockAndroidWorkspace -Name 'an7-late-ok'
        $mock = New-MockAndroidAppHarness -Workspace $ws -Behavior @{ LateOfflineFakeSuccess = $true; MergedSummaryHeading = $true }
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an7-late' -OutDir '.build/out-an7' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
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
                if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'uiautomator') {
                    Start-Sleep -Milliseconds 180
                    return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' }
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
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an9-dump' -OutDir '.build/out-an9' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
        Assert-True ($mock.State.DumpedPaths.Count -ge 1) "At least one UI dump occurred (verdict=$($res.Receipt['verdict']), case_error=$($res.Receipt['case_error']))"
        foreach ($dp in $mock.State.DumpedPaths) {
            Assert-True ($dp.StartsWith('/data/local/tmp/bh07_ui_dump_')) "Dump path is private per-run /data/local/tmp path ($dp)"
            Assert-True (-not $dp.StartsWith('/sdcard/')) "Dump path never uses /sdcard ($dp)"
        }
        Assert-Equal $res.ExitCode 1 "Unverified dump deletion fails run with exit 1 ERROR (never PASS)"
        Assert-Equal $res.Receipt['verdict'] 'ERROR' "Verdict ERROR when dump deletion cannot be verified"

        # Clean run scrubs raw UUIDs from ownership file after verified cleanup
        $wsClean = New-MockAndroidWorkspace -Name 'an9-scrub'
        $mockClean = New-MockAndroidAppHarness -Workspace $wsClean
        $resClean = Invoke-AndroidLifecycleRun -RepoRoot $wsClean.Root -FixtureLabel 'android-r1' -Label 'an9-scrub' -OutDir '.build/out-an9' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockClean.AdbRunner -InjectedFixtureRunner $mockClean.FixtureRunner -InjectedSleepBlock $mockClean.SleepBlock -InjectedUtcNowBlock $mockClean.UtcNowBlock
        Assert-Equal $resClean.ExitCode 0 "Clean AN9 run PASS"
        $ownFile = Join-Path $wsClean.Root '.build\bh07-android-lifecycle\private\android-r1-ownership.json'
        Assert-True (Test-Path -LiteralPath $ownFile -PathType Leaf) "Ownership receipt lives inside private/ subdirectory"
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
        $res = Invoke-AndroidLifecycleRun -RepoRoot $ws.Root -FixtureLabel 'android-r1' -Label 'an11-col' -OutDir '.build/out-an11' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mock.AdbRunner -InjectedFixtureRunner $mock.FixtureRunner -InjectedSleepBlock $mock.SleepBlock -InjectedUtcNowBlock $mock.UtcNowBlock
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
        $resVar = Invoke-AndroidLifecycleRun -RepoRoot $wsVar.Root -FixtureLabel 'android-r1' -Label 'an12-var' -OutDir '.build/out-an12' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockVar.AdbRunner -InjectedFixtureRunner $mockVar.FixtureRunner -InjectedSleepBlock $mockVar.SleepBlock -InjectedUtcNowBlock $mockVar.UtcNowBlock
        Assert-Equal $resVar.ExitCode 0 "Merged summary heading and case-sensitive logout variants PASS ($($resVar.Receipt['case_error']))"
    }

    Invoke-Control 'android_r2_an1_distinct_audit_keys_orphan_ops_and_post_logout_gate' {
        # Counterexample: total_session_audits=3, matched_session_op_audit_pairs=3, total_session_operations=3,
        # yet distinct mapped audit keys=2 and 1 orphan finalize_session_charges op!
        $wsDup = New-MockAndroidWorkspace -Name 'r2-an1-dup' -DbConfig @{ duplicate_start_audit_with_orphan_finalize = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsDup -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an1-dup"
        $compDup = Invoke-FixtureWithMockDocker -Workspace $wsDup -Action 'completed' -FixtureLabel 'android-r1' -MockDbStage 'completed'
        Assert-Equal $compDup.ExitCode 2 "Completed gate rejects 3/3/3 totals with only 2 distinct mapped audit keys and 1 orphan op"

        # Late extra complete_session appearing after step d (during reopen/logout) caught by post-logout gate before cleanup
        $wsLate = New-MockAndroidWorkspace -Name 'r2-an1-post' -DbConfig @{ extra_complete_on_post_logout = $true }
        $mockLate = New-MockAndroidAppHarness -Workspace $wsLate
        $resLate = Invoke-AndroidLifecycleRun -RepoRoot $wsLate.Root -FixtureLabel 'android-r2' -Label 'r2-an1-post' -OutDir '.build/out-r2an1' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockLate.AdbRunner -InjectedFixtureRunner $mockLate.FixtureRunner -InjectedSleepBlock $mockLate.SleepBlock -InjectedUtcNowBlock $mockLate.UtcNowBlock
        Assert-Equal $resLate.ExitCode 2 "Late completion pair after step d caught by post-logout gate before cleanup"
        Assert-Equal $resLate.Receipt['case_error'] 'GATE_NONZERO_EXIT' "Post-logout gate reports GATE_NONZERO_EXIT"
        Assert-Equal $resLate.Receipt['cleanup']['fixture_verified_absent'] $true "Cleanup still removed fixture after post-logout gate fail"
    }

    Invoke-Control 'android_r2_an2_real_kill_after_commit_lock_release_and_atomic_replace' {
        $fxSrc = [System.IO.File]::ReadAllText($fixtureScriptPath, [System.Text.UTF8Encoding]::new($false))
        Assert-True (-not $fxSrc.Contains('O_TRUNC')) "Ownership journal updates must use atomic temp+os.replace, never O_TRUNC"

        # Real child process kill ($proc.Kill($true)) AFTER mock_docker INSERT COMMIT while holding lock
        $wsKill = New-MockAndroidWorkspace -Name 'r2-an2-kill' -DbConfig @{ sleep_after_insert_commit_ms = 8000 }
        $mockKill = New-MockAndroidAppHarness -Workspace $wsKill
        $prevPath = $env:PATH
        $prevMockState = $env:BH07_MOCK_DOCKER_STATE
        $prevMockStage = $env:BH07_MOCK_DB_STAGE
        $resKill = $null
        try {
            $env:PATH = "$($wsKill.BinDir);$prevPath"
            $env:BH07_MOCK_DOCKER_STATE = $wsKill.StatePath
            $env:BH07_MOCK_DB_STAGE = 'offline'
            $resKill = Invoke-AndroidLifecycleRun -RepoRoot $wsKill.Root -FixtureLabel 'android-r1' -Label 'r2-an2-kill' -OutDir '.build/out-r2an2' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 3 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockKill.AdbRunner -InjectedSleepBlock $mockKill.SleepBlock -InjectedUtcNowBlock $mockKill.UtcNowBlock
        } finally {
            $env:PATH = $prevPath
            $env:BH07_MOCK_DOCKER_STATE = $prevMockState
            $env:BH07_MOCK_DB_STAGE = $prevMockStage
        }
        Assert-Equal $resKill.ExitCode 1 "Timed-out/killed seed exits 1 ERROR"
        Assert-Equal $resKill.Receipt['case_error'] 'SEED_TIMEOUT' "Exact SEED_TIMEOUT after real process kill"
        Assert-Equal $resKill.Receipt['cleanup']['fixture_cleanup_attempted'] $true "Cleanup attempted after real seed kill"
        Assert-Equal $resKill.Receipt['cleanup']['fixture_verified_absent'] $true "Cleanup acquired auto-released OS lock and verified committed row absent"
        $dbKillAfter = [System.IO.File]::ReadAllText($wsKill.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal $dbKillAfter['deleted'] $true "Committed session deleted after real process kill"

        $wsPending = New-MockAndroidWorkspace -Name 'r3-an2-pending' -DbConfig @{ fail_before_insert_commit = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsPending -Action 'seed' -FixtureLabel 'android-r1').ExitCode 1 'Simulated incomplete seed response'
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsPending -Action 'cleanup' -FixtureLabel 'android-r1').ExitCode 1 'An uncertain seed with no visible row cannot verify absence'
        $pendingState = [System.IO.File]::ReadAllText($wsPending.StatePath) | ConvertFrom-Json -AsHashtable
        $pendingState['seeded'] = $true
        [System.IO.File]::WriteAllText($wsPending.StatePath, ($pendingState | ConvertTo-Json -Depth 20))
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsPending -Action 'cleanup' -FixtureLabel 'android-r1').ExitCode 0 'Preserved ownership permits cleanup once the matching seed is visible'
    }

    Invoke-Control 'android_r2_an3_for_update_lock_before_marker_and_single_tx_capture' {
        # Marker flipped concurrently right before FOR UPDATE => must abort transaction WITHOUT deleting audit_events or operation_requests
        $wsFlip = New-MockAndroidWorkspace -Name 'r2-an3-flip' -DbConfig @{ flip_marker_before_for_update = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsFlip -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an3-flip"
        $clnFlip = Invoke-FixtureWithMockDocker -Workspace $wsFlip -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $clnFlip.ExitCode 1 "Cleanup aborts exit 1 when marker flips before FOR UPDATE"
        $stFlip = [System.IO.File]::ReadAllText($wsFlip.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal $stFlip['deleted'] $false "Unowned/flipped row transaction aborted without deleting"
        Assert-True ((@($stFlip['audit_events'])).Count -gt 0) "audit_events preserved when marker check fails under FOR UPDATE"
        Assert-True ((@($stFlip['operation_requests'])).Count -gt 0) "operation_requests preserved when marker check fails under FOR UPDATE"

        # Owned session vanishes before FOR UPDATE => must fail explicitly rather than deleting orphaned audits/ops blindly
        $wsVanish = New-MockAndroidWorkspace -Name 'r2-an3-vanish' -DbConfig @{ vanish_session_before_for_update = $true }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsVanish -Action 'seed' -FixtureLabel 'android-r2').ExitCode 0 "Seed r2-an3-vanish"
        $clnVanish = Invoke-FixtureWithMockDocker -Workspace $wsVanish -Action 'cleanup' -FixtureLabel 'android-r2'
        Assert-Equal $clnVanish.ExitCode 1 "Cleanup aborts exit 1 if owned session vanishes before FOR UPDATE"
        $stVanish = [System.IO.File]::ReadAllText($wsVanish.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal $stVanish['deleted'] $false "Vanished row aborts cleanup transaction safely"
    }

    Invoke-Control 'android_r2_an4_avd_manifest_endpoint_and_kong_stack_guards' {
        # 1. Empty or unapproved ExpectedAvdName rejected before reverse/pm clear
        $wsEmptyAvd = New-MockAndroidWorkspace -Name 'r2-an4-empty-avd'
        $mockEmptyAvd = New-MockAndroidAppHarness -Workspace $wsEmptyAvd
        $resEmptyAvd = Invoke-AndroidLifecycleRun -RepoRoot $wsEmptyAvd.Root -FixtureLabel 'android-r1' -Label 'r2-empty-avd' -OutDir '.build/out-r2an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -ExpectedAvdName '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockEmptyAvd.AdbRunner -InjectedFixtureRunner $mockEmptyAvd.FixtureRunner -InjectedSleepBlock $mockEmptyAvd.SleepBlock -InjectedUtcNowBlock $mockEmptyAvd.UtcNowBlock
        Assert-Equal $resEmptyAvd.ExitCode 1 "Empty ExpectedAvdName rejected exit 1"
        Assert-Equal $mockEmptyAvd.State.ReverseSetCalls 0 "Empty AVD blocked before reverse"

        # 2. APK SHA matches host file, flutter-local.json valid, but manifest supabase_url points elsewhere
        $wsBadMan = New-MockAndroidWorkspace -Name 'r2-an4-bad-manifest' -DbConfig @{ manifest_supabase_url = 'https://prod.example.invalid' }
        $mockBadMan = New-MockAndroidAppHarness -Workspace $wsBadMan
        $resBadMan = Invoke-AndroidLifecycleRun -RepoRoot $wsBadMan.Root -FixtureLabel 'android-r1' -Label 'r2-bad-man' -OutDir '.build/out-r2an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockBadMan.AdbRunner -InjectedFixtureRunner $mockBadMan.FixtureRunner -InjectedSleepBlock $mockBadMan.SleepBlock -InjectedUtcNowBlock $mockBadMan.UtcNowBlock
        Assert-Equal $resBadMan.ExitCode 1 "Mismatched APK build manifest URL rejected exit 1"
        Assert-Equal $mockBadMan.State.ReverseSetCalls 0 "Mismatched manifest blocked before reverse"
        Assert-Equal $mockBadMan.State.ClearCalls 0 "Mismatched manifest blocked before pm clear"

        # 3. Missing APK build manifest rejected
        $wsNoMan = New-MockAndroidWorkspace -Name 'r2-an4-no-manifest' -DbConfig @{ skip_apk_manifest = $true }
        $mockNoMan = New-MockAndroidAppHarness -Workspace $wsNoMan
        $resNoMan = Invoke-AndroidLifecycleRun -RepoRoot $wsNoMan.Root -FixtureLabel 'android-r1' -Label 'r2-no-man' -OutDir '.build/out-r2an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockNoMan.AdbRunner -InjectedFixtureRunner $mockNoMan.FixtureRunner -InjectedSleepBlock $mockNoMan.SleepBlock -InjectedUtcNowBlock $mockNoMan.UtcNowBlock
        Assert-Equal $resNoMan.ExitCode 1 "Missing APK build manifest rejected exit 1"

        # 4. Kong wrong port / different network / rest wrong DB target rejected before reverse/pm clear/SQL
        $wsKong = New-MockAndroidWorkspace -Name 'r2-an4-kong' -DbConfig @{ kong_port = '54399' }
        $mockKong = New-MockAndroidAppHarness -Workspace $wsKong
        $resKong = Invoke-AndroidLifecycleRun -RepoRoot $wsKong.Root -FixtureLabel 'android-r1' -Label 'r2-kong' -OutDir '.build/out-r2an4' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockKong.AdbRunner -InjectedFixtureRunner $mockKong.FixtureRunner -InjectedSleepBlock $mockKong.SleepBlock -InjectedUtcNowBlock $mockKong.UtcNowBlock
        Assert-Equal $resKong.ExitCode 1 "Kong port mismatch rejected exit 1 before reverse/pm clear"
        Assert-Equal $mockKong.State.ReverseSetCalls 0 "Kong mismatch blocked before reverse"
        Assert-Equal $mockKong.State.ClearCalls 0 "Kong mismatch blocked before pm clear"
        $kongState = [System.IO.File]::ReadAllText($wsKong.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal (@($kongState['sql_calls']).Count) 0 "Zero SQL calls on Kong mismatch"

        $wsNet = New-MockAndroidWorkspace -Name 'r2-an4-net' -DbConfig @{ kong_network_id = 'foreign-net-999' }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsNet -Action 'seed' -FixtureLabel 'android-r1').ExitCode 1 "Kong on different Docker network rejected exit 1"

        # 5. Clean fixture uses pinned 64-hex container ID in docker exec (not mutable name)
        $wsCid = New-MockAndroidWorkspace -Name 'r2-an4-cid'
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsCid -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed with pinned container ID"
        $cidState = [System.IO.File]::ReadAllText($wsCid.StatePath) | ConvertFrom-Json -AsHashtable
        $execCmds = @($cidState['docker_commands'] | Where-Object { $_ -like '*exec -i*' })
        Assert-True ($execCmds.Count -ge 1) "Docker exec commands recorded"
        $expectedCid = [string]$cidState['docker_container_id']
        foreach ($ec in $execCmds) {
            Assert-True ($ec.Contains($expectedCid)) "docker exec pins immutable 64-hex container ID ($ec)"
        }

        $wsRoute = New-MockAndroidWorkspace -Name 'r3-kong-route' -DbConfig @{ kong_rest_url = 'http://different-backend.invalid:3000/' }
        $badRoute = Invoke-FixtureWithMockDocker -Workspace $wsRoute -Action 'seed' -FixtureLabel 'android-r1'
        Assert-Equal $badRoute.ExitCode 1 'Kong with the right port but wrong REST upstream is rejected'
        $routeState = [System.IO.File]::ReadAllText($wsRoute.StatePath) | ConvertFrom-Json -AsHashtable
        Assert-Equal (@($routeState['sql_calls']).Count) 0 'Mismatched Kong route prevented SQL'

        $wsPipe = New-MockAndroidWorkspace -Name 'r3-remote-pipe' -DbConfig @{ docker_context_host = 'npipe:////remote-host/pipe/docker_engine' }
        $remotePipe = Invoke-FixtureWithMockDocker -Workspace $wsPipe -Action 'preflight' -FixtureLabel 'android-r1'
        Assert-Equal $remotePipe.ExitCode 1 'Remote named pipe is rejected'

        $cidState['docker_container_id'] = '2' * 64
        $cidState['sql_calls'] = @()
        [System.IO.File]::WriteAllText($wsCid.StatePath, ($cidState | ConvertTo-Json -Depth 20))
        $replacement = Invoke-FixtureWithMockDocker -Workspace $wsCid -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $replacement.ExitCode 1 'Cleanup refuses a replacement DB container'
        Assert-Equal (($replacement.StdOut | ConvertFrom-Json).code) 'OWNERSHIP_DB_TARGET_MISMATCH' 'Replacement rejected by the ownership check'
    }

    Invoke-Control 'android_r2_an5_cross_process_reverse_lock_and_pre_remove_conflict' {
        # 1. Cross-process serial/port lock blocks concurrent runner before reverse snapshot or seed
        $wsLock = New-MockAndroidWorkspace -Name 'r2-an5-lock'
        $mockLock = New-MockAndroidAppHarness -Workspace $wsLock
        $lockDir = Join-Path $wsLock.Root '.build\bh07-android-lifecycle'
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
        $lockPath = Join-Path $lockDir 'emulator-5554-tcp54321.lock'
        $fsLock = [System.IO.FileStream]::new($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            $resLock = Invoke-AndroidLifecycleRun -RepoRoot $wsLock.Root -FixtureLabel 'android-r2' -Label 'r2-an5-lock' -OutDir '.build/out-r2an5' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockLock.AdbRunner -InjectedFixtureRunner $mockLock.FixtureRunner -InjectedSleepBlock $mockLock.SleepBlock -InjectedUtcNowBlock $mockLock.UtcNowBlock
            Assert-Equal $resLock.ExitCode 1 "Held serial/port lock blocks second runner exit 1"
            Assert-Equal $resLock.Receipt['case_error'] 'REVERSE_PORT_LOCKED' "Exact REVERSE_PORT_LOCKED error"
            Assert-Equal $mockLock.State.ClearCalls 0 "Blocked before pm clear"
        } finally {
            $fsLock.Dispose()
        }

        # 2. Target conflict appearing right before Remove-AndroidReverse54321 refuses --remove
        $wsPre = New-MockAndroidWorkspace -Name 'r2-an5-preremove'
        $mockPre = New-MockAndroidAppHarness -Workspace $wsPre -Behavior @{ ConflictBeforeRemove = $true }
        $resPre = Invoke-AndroidLifecycleRun -RepoRoot $wsPre.Root -FixtureLabel 'android-r1' -Label 'r2-an5-pre' -OutDir '.build/out-r2an5p' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockPre.AdbRunner -InjectedFixtureRunner $mockPre.FixtureRunner -InjectedSleepBlock $mockPre.SleepBlock -InjectedUtcNowBlock $mockPre.UtcNowBlock
        Assert-Equal $resPre.ExitCode 1 "Conflict right before reverse --remove aborts with REVERSE_CONFLICT"
        Assert-Equal $resPre.Receipt['case_error'] 'REVERSE_CONFLICT' "Exact REVERSE_CONFLICT code"
        Assert-Equal $mockPre.State.ReverseRemoveCalls 0 "Refused --remove when tcp:54321 target conflicted"
    }

    Invoke-Control 'android_r2_an6_row_proof_missing_peer_and_clipped_26px_stub' {
        $decoy = Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @(
            (New-UiNodeXml -ContentDesc 'Member A' -Bounds '[80,300][400,360]'),
            (New-UiNodeXml -ContentDesc 'Đã xác nhận · Chưa điểm danh' -Bounds '[80,370][680,430]'),
            (New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[80,500][300,580]'),
            (New-UiNodeXml -ContentDesc 'Tài chính' -Bounds '[80,700][400,780]')
        ))
        Assert-True ($null -eq (Get-ScopedPlayerRowRegion -UiTree $decoy -PlayerName 'Member A' -AllPlayerNames @('Member A', 'Guest A'))) 'A section heading cannot prove ownership of an exposed unlabeled peer button'
        # 1. Missing peer label with peer button visible must fail closed, never tap peer button for Member A
        $wsMiss = New-MockAndroidWorkspace -Name 'r2-an6-miss'
        $mockMiss = New-MockAndroidAppHarness -Workspace $wsMiss -Behavior @{ MissingPeerLabelWithButton = $true }
        $resMiss = Invoke-AndroidLifecycleRun -RepoRoot $wsMiss.Root -FixtureLabel 'android-r1' -Label 'r2-an6-miss' -OutDir '.build/out-r2an6' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 500 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockMiss.AdbRunner -InjectedFixtureRunner $mockMiss.FixtureRunner -InjectedSleepBlock $mockMiss.SleepBlock -InjectedUtcNowBlock $mockMiss.UtcNowBlock
        Assert-Equal $resMiss.ExitCode 2 "Missing peer label with exposed peer button fails closed (exit 2, verdict=$($resMiss.Receipt['verdict']), case_error=$($resMiss.Receipt['case_error']))"
        Assert-True (-not $mockMiss.State.GuestPresent) "Never tapped unlabeled peer button while checking Member A"

        # 2. Clipped 26px button stub must be rejected (>=48px required), scrolled into full view, and checked in cleanly
        $wsStub = New-MockAndroidWorkspace -Name 'r2-an6-stub'
        $mockStub = New-MockAndroidAppHarness -Workspace $wsStub -Behavior @{ ClippedButtonStub26px = $true }
        $resStub = Invoke-AndroidLifecycleRun -RepoRoot $wsStub.Root -FixtureLabel 'android-r1' -Label 'r2-an6-stub' -OutDir '.build/out-r2an6s' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 3000 -OfflineObserveWindowMs 300 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockStub.AdbRunner -InjectedFixtureRunner $mockStub.FixtureRunner -InjectedSleepBlock $mockStub.SleepBlock -InjectedUtcNowBlock $mockStub.UtcNowBlock
        Assert-Equal $resStub.ExitCode 0 "Scrolled past 26px clipped stub and completed check-in cleanly ($($resStub.Receipt['case_error']))"
        Assert-True ($mockStub.State.ScrolledRows) "Confirmed scroll occurred instead of tapping 26px clipped stub"
        Assert-True ($mockStub.State.MemberPresent -and $mockStub.State.GuestPresent) "Both players checked in after scrolling full row"
    }

    Invoke-Control 'android_r2_an7_async_gate_sampling_duration_gaps_and_transient_during_gate' {
        # Fake success appears and disappears strictly DURING async offline DB gate execution
        $wsGate = New-MockAndroidWorkspace -Name 'r2-an7-gate' -DbConfig @{ offline_gate_sleep_ms = 600 }
        $mockGate = New-MockAndroidAppHarness -Workspace $wsGate -Behavior @{ FakeSuccessOnlyDuringOfflineGate = $true }
        $prevPath = $env:PATH
        $prevMockState = $env:BH07_MOCK_DOCKER_STATE
        $prevMockStage = $env:BH07_MOCK_DB_STAGE
        $resGate = $null
        try {
            $env:PATH = "$($wsGate.BinDir);$prevPath"
            $env:BH07_MOCK_DOCKER_STATE = $wsGate.StatePath
            $env:BH07_MOCK_DB_STAGE = 'offline'
            $resGate = Invoke-AndroidLifecycleRun -RepoRoot $wsGate.Root -FixtureLabel 'android-r1' -Label 'r2-an7-gate' -OutDir '.build/out-r2an7' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 5000 -OfflineObserveWindowMs 400 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockGate.AdbRunner
        } finally {
            $env:PATH = $prevPath
            $env:BH07_MOCK_DOCKER_STATE = $prevMockState
            $env:BH07_MOCK_DB_STAGE = $prevMockStage
        }
        Assert-Equal $resGate.ExitCode 2 "Transient fake success during async DB gate caught with exit 2"
        Assert-Equal $resGate.Receipt['case_error'] 'OFFLINE_FAKE_SUCCESS' "Caught OFFLINE_FAKE_SUCCESS during DB gate"
        Assert-Equal $resGate.Receipt['steps']['step_b']['status'] 'PASS' 'Completed preparation retains PASS'
        Assert-Equal $resGate.Receipt['steps']['step_c']['status'] 'FAIL' 'Offline failure belongs to the attempted step'
        Assert-Equal $resGate.Receipt['steps']['step_d']['attempted'] $false "Stopped before online retry"

        # Clean run with async gate records full duration, sample counts, and max gap
        $wsTel = New-MockAndroidWorkspace -Name 'r2-an7-tel' -DbConfig @{ offline_gate_sleep_ms = 400 }
        $mockTel = New-MockAndroidAppHarness -Workspace $wsTel
        $prevPath2 = $env:PATH; $prevMockState2 = $env:BH07_MOCK_DOCKER_STATE; $prevMockStage2 = $env:BH07_MOCK_DB_STAGE
        $resTel = $null
        try {
            $env:PATH = "$($wsTel.BinDir);$prevPath2"
            $env:BH07_MOCK_DOCKER_STATE = $wsTel.StatePath
            $env:BH07_MOCK_DB_STAGE = 'auto'
            $resTel = Invoke-AndroidLifecycleRun -RepoRoot $wsTel.Root -FixtureLabel 'android-r2' -Label 'r2-an7-tel' -OutDir '.build/out-r2an7t' -DeviceSerial 'emulator-5554' -PackageName 'com.badmintonhub.badminton_hub' -AdbPath '' -OwnerEmail 'ownera@example.test' -OwnerPassword 'bh07-http-pass-123456' -StepTimeoutMs 5000 -OfflineObserveWindowMs 500 -GateTimeoutSeconds 20 -KeepAliveDrainSeconds 0 -DryRun:$false -InjectedAdbRunner $mockTel.AdbRunner
        } finally {
            $env:PATH = $prevPath2; $env:BH07_MOCK_DOCKER_STATE = $prevMockState2; $env:BH07_MOCK_DB_STAGE = $prevMockStage2
        }
        Assert-Equal $resTel.ExitCode 0 "Clean async-gate telemetry run exits 0 ($($resTel.Receipt['case_error']))"
        $obs = $resTel.Receipt['offline_observation']
        Assert-True ($null -ne $obs) "Receipt includes offline_observation telemetry"
        Assert-True ($obs['observed_duration_ms'] -ge 500) "Enforced full observation duration >= 500ms"
        Assert-True ($obs['during_gate_samples'] -ge 1) "Continued UI sampling during DB gate ($($obs['during_gate_samples']))"
        Assert-True ($obs['max_gap_ms'] -ge 0) "Recorded max_gap_ms ($($obs['max_gap_ms']))"

        # A delayed poll can first collect a process after it already exited over budget.
        $lateHandle = [pscustomobject]@{
            Proc = [pscustomobject]@{ HasExited = $true; ExitTime = [datetime]::UtcNow; ExitCode = 0 }
            OutTask = [System.Threading.Tasks.Task]::CompletedTask
            ErrTask = [System.Threading.Tasks.Task]::CompletedTask
            StartedUtc = [datetime]::UtcNow.AddSeconds(-2)
        }
        $lateHandle.Proc | Add-Member -MemberType ScriptMethod -Name Dispose -Value {}
        $lateGate = Invoke-AndroidFixtureCommand -AsyncHandle $lateHandle -TimeoutSec 1
        Assert-Equal $lateGate.TimedOut $true 'Exit after the gate deadline is a timeout even when already reaped'
    }

    Invoke-Control 'android_r2_an8_shared_deadline_for_tap_wait_and_post_scroll_match' {
        # 1. Expired DeadlineUtc passed to Invoke-AndroidTapNode rejects BEFORE calling adb input tap
        $tapCalls = 0
        $tapErr = ''
        $btnNode = (Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'Có mặt' -Clickable $true -Bounds '[10,10][110,70]')))).Nodes[0]
        try {
            Invoke-AndroidTapNode -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -Node $btnNode -DeadlineUtc ([datetime]::UtcNow.AddMilliseconds(-5)) -TargetTag 'late_tap' -InjectedAdbRunner ({
                param($fa, $t, $tag)
                $script:tapCalls++
                return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
            })
        } catch {
            $tapErr = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $tapErr 'UI_WAIT_TIMEOUT' "Expired deadline rejects tap with UI_WAIT_TIMEOUT"
        Assert-Equal $tapCalls 0 "Zero adb tap side effects executed after expired deadline"

        # 2. Wait-AndroidUiCondition with 20ms DeadlineUtc must NOT inflate to 100ms
        $waitStart = [datetime]::UtcNow
        $waitTimeouts = [System.Collections.Generic.List[int]]::new()
        $waitCode = ''
        try {
            $null = Wait-AndroidUiCondition -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -DeadlineUtc ($waitStart.AddMilliseconds(25)) -PollIntervalMs 50 -WaitTag 'tight_wait' -InjectedAdbRunner ({
                param($fa, $t, $tag)
                [void]$waitTimeouts.Add($t)
                if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($fa[3] -ceq 'uiautomator') { return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' } }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'WAIT' -Bounds '[0,0][100,100]'))); StdErr = '' }
            }.GetNewClosure()) -Condition ({ param($t) $false })
        } catch {
            $waitCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $waitCode 'UI_WAIT_TIMEOUT' "Shared DeadlineUtc in Wait-AndroidUiCondition times out"
        Assert-True ($waitTimeouts.Count -ge 1 -and $waitTimeouts[0] -le 30) "Wait did not inflate remaining deadline to 100ms (saw $($waitTimeouts[0])ms)"

        # 3. Find-AndroidUiNodeWithScroll rejects match if deadline expired right after dump/parse
        $scrollCode = ''
        $scrollStart = [datetime]::UtcNow
        try {
            $null = Find-AndroidUiNodeWithScroll -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -ExactContentDesc 'TARGET' -DeadlineUtc ($scrollStart.AddMilliseconds(40)) -TargetTag 'late_scroll' -InjectedAdbRunner ({
                param($fa, $t, $tag)
                if ($fa[3] -ceq 'rm') { return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
                if ($fa[3] -ceq 'uiautomator') {
                    Start-Sleep -Milliseconds 50
                    return [pscustomobject]@{ ExitCode = 0; StdOut = "UI hierchary dumped to: $($fa[5])"; StdErr = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; StdOut = (New-UiXml -Nodes @((New-UiNodeXml -ContentDesc 'TARGET' -Bounds '[0,0][100,100]'))); StdErr = '' }
            })
        } catch {
            $scrollCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $scrollCode 'UI_WAIT_TIMEOUT' "Find-AndroidUiNodeWithScroll rejects match arriving past shared deadline"
    }

    Invoke-Control 'android_r2_an9_windows_acl_verified_private_journal_storage' {
        $fxSrc = [System.IO.File]::ReadAllText($fixtureScriptPath, [System.Text.UTF8Encoding]::new($false))
        Assert-True (-not [regex]::IsMatch($fxSrc, 'def _set_private_mode[\s\S]{0,120}pass')) "No ignored OSError pass in private mode setup"

        $wsAcl = New-MockAndroidWorkspace -Name 'r2-an9-acl'
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsAcl -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an9-acl"
        $privDir = Join-Path $wsAcl.Root '.build\bh07-android-lifecycle\private'
        $ownPath = Join-Path $privDir 'android-r1-ownership.json'
        Assert-True (Test-Path -LiteralPath $privDir -PathType Container) "Private ACL directory exists"
        Assert-True (Test-Path -LiteralPath $ownPath -PathType Leaf) "Ownership journal lives inside private/ directory"

        if ($IsWindows) {
            $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            foreach ($targetPath in @($privDir, $ownPath)) {
                $acl = Get-Acl -LiteralPath $targetPath
                Assert-True $acl.AreAccessRulesProtected "DACL inheritance is protected (disabled) on $targetPath"
                $rules = @($acl.Access)
                Assert-True ($rules.Count -ge 1) "At least one explicit owner ACE on $targetPath"
                foreach ($rule in $rules) {
                    $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
                    Assert-Equal $sid $currentSid "Only current user SID allowed on $targetPath (found $sid)"
                }
            }
        }
    }

    Invoke-Control 'android_r2_an11_malformed_or_bad_type_gate_json_exits_1' {
        # 1. Fixture receiving {} from SQL exits 1 (CollectionError), NOT 2
        $wsEmpty = New-MockAndroidWorkspace -Name 'r2-an11-empty' -DbConfig @{ gate_override_json = '{}' }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsEmpty -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an11-empty"
        $resEmpty = Invoke-FixtureWithMockDocker -Workspace $wsEmpty -Action 'offline' -FixtureLabel 'android-r1' -MockDbStage 'offline'
        Assert-Equal $resEmpty.ExitCode 1 "Empty SQL gate JSON {} exits 1 (collection schema error), not 2"

        # 2. Fixture receiving string instead of int exits 1, NOT 2
        $badTypeJson = '{"lifecycle":"in_progress","version":"2","billing_input_version":3,"players_present":"2","revision_count":1,"charge_count":2,"charge_total":200000,"completed_audits":0,"complete_operations":0,"owner_request_matched_pairs":0,"total_session_audits":2,"matched_session_op_audit_pairs":2,"total_session_operations":2,"distinct_mapped_audit_keys":2,"orphan_session_operations":0,"unmapped_session_audits":0,"charges":[100000,100000],"payments":0,"billing_current":true}'
        $wsType = New-MockAndroidWorkspace -Name 'r2-an11-type' -DbConfig @{ gate_override_json = $badTypeJson }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsType -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an11-type"
        $resType = Invoke-FixtureWithMockDocker -Workspace $wsType -Action 'offline' -FixtureLabel 'android-r1' -MockDbStage 'offline'
        Assert-Equal $resType.ExitCode 1 "String-typed gate counters exit 1 (collection schema error), not 2"

        # 3. Runner Test-AndroidGateOutcome classifies {} and wrong-type stdout (even with exit 0) as ERROR (not FAIL)
        $evEmpty = Test-AndroidGateOutcome -ExpectedAction 'offline' -ExpectedFixtureLabel 'android-r1' -ProcResult ([pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = ''; TimedOut = $false })
        Assert-Equal $evEmpty.category 'ERROR' "Test-AndroidGateOutcome classifies {} as ERROR"
        Assert-Equal $evEmpty.gate_error 'GATE_OUTPUT_INVALID' "Test-AndroidGateOutcome returns GATE_OUTPUT_INVALID for {}"

        $badRunnerOut = '{"status":"PASS","label":"android-r1","stage":"offline","db_gate":"PASS","run_id":"arun-1","session_sha12":"0123456789ab","lifecycle":"in_progress","version":2,"billing_input_version":3,"players_present":"2","revision_count":1,"charge_count":2,"charge_total":200000,"completed_audits":0,"complete_operations":0,"owner_request_matched_pairs":0,"total_session_audits":2,"matched_session_op_audit_pairs":2,"total_session_operations":2,"distinct_mapped_audit_keys":2,"orphan_session_operations":0,"unmapped_session_audits":0,"charges":[100000,100000],"payments":0,"billing_current":true}'
        $evType = Test-AndroidGateOutcome -ExpectedAction 'offline' -ExpectedFixtureLabel 'android-r1' -ExpectedSessionSha12 '0123456789ab' -ExpectedRunId 'arun-1' -ProcResult ([pscustomobject]@{ ExitCode = 0; StdOut = $badRunnerOut; StdErr = ''; TimedOut = $false })
        Assert-Equal $evType.category 'ERROR' "Test-AndroidGateOutcome classifies string players_present as ERROR"
        Assert-Equal $evType.gate_error 'GATE_OUTPUT_INVALID' "Test-AndroidGateOutcome returns GATE_OUTPUT_INVALID for wrong field type"
    }

    Invoke-Control 'android_r2_an12_synthetic_android_xml_selectors' {
        # Realistic nested Android/Flutter hierarchy XML (FrameLayout -> ScrollView -> Card containers -> EditText/Buttons)
        $cardMemberChildren = (New-UiNodeXml -ContentDesc 'M' -Bounds '[100,1060][180,1140]') +
            (New-UiNodeXml -ContentDesc 'Member A' -Bounds '[210,1050][500,1110]') +
            (New-UiNodeXml -ContentDesc 'Đã xác nhận · Có mặt' -Bounds '[210,1115][720,1165]') +
            (New-UiNodeXml -ContentDesc 'Vắng' -ClassName 'android.widget.Button' -Clickable $true -Bounds '[100,1190][260,1260]') +
            (New-UiNodeXml -ContentDesc 'Huỷ' -ClassName 'android.widget.Button' -Clickable $true -Bounds '[280,1190][420,1260]')
        $cardMember = New-UiNodeXml -ClassName 'android.view.View' -Bounds '[40,1030][1040,1280]' -Children $cardMemberChildren
        # Peer button placed outside Member A's Card container with missing peer label
        $unlabeledPeerBtn = New-UiNodeXml -ContentDesc 'Có mặt' -ClassName 'android.widget.Button' -Clickable $true -Bounds '[100,1490][300,1570]'
        $scrollView = New-UiNodeXml -ClassName 'android.widget.ScrollView' -Bounds '[0,220][1080,2200]' -Children (
            (New-UiNodeXml -ContentDesc 'Chi tiết buổi chơi' -Bounds '[120,100][800,180]') +
            (New-UiNodeXml -ContentDesc 'Danh sách đăng ký' -Bounds '[40,950][600,1010]') +
            $cardMember +
            $unlabeledPeerBtn
        )
        $nestedDetailTree = Parse-AndroidUiXml -XmlText (New-UiXml -Nodes @((New-UiNodeXml -ClassName 'android.widget.FrameLayout' -Bounds '[0,0][1080,2400]' -Children $scrollView)))

        # With tree container proof, Member A's region strictly encloses only Card [1030..1280] and excludes unlabeled peer button at 1490!
        $reg = Get-ScopedPlayerRowRegion -UiTree $nestedDetailTree -PlayerName 'Member A' -AllPlayerNames @('Member A', 'Guest A')
        Assert-True ($null -ne $reg) "Tree container resolves Member A row even when peer is offscreen/unlabeled"
        Assert-True ($reg.MaxTop -le 1280) "Row container bounds exclude unlabeled peer button at 1490 (MaxTop=$($reg.MaxTop))"
        $leakedBtns = @(Find-AndroidUiNodes -UiTree $nestedDetailTree -ExactContentDesc 'Có mặt' -MinTop $reg.MinTop -MaxBottom $reg.MaxTop)
        Assert-Equal $leakedBtns.Count 0 "Zero peer buttons leaked into Member A row container"

        # Nested auth/dialog/summary native selectors
        $authNested = New-UiXml -Nodes @(
            (New-UiNodeXml -ClassName 'android.widget.FrameLayout' -Bounds '[0,0][1080,2400]' -Children (
                (New-UiNodeXml -ContentDesc "Đăng Nhập`nTab 1 of 3" -ClassName 'android.view.View' -Clickable $true -Bounds '[0,200][360,300]') +
                (New-UiNodeXml -Hint 'Email' -Text '' -ClassName 'android.widget.EditText' -Clickable $true -Bounds '[60,500][1020,620]') +
                (New-UiNodeXml -ContentDesc 'Đăng Nhập' -ClassName 'android.widget.Button' -Clickable $true -Bounds '[60,840][1020,960]')
            ))
        )
        $authTree = Parse-AndroidUiXml -XmlText $authNested
        $submit = Find-AndroidUiNode -UiTree $authTree -ExactContentDesc 'Đăng Nhập' -RequireClickable -RequireEnabled
        Assert-Equal $submit.Bounds.top 840 "Nested auth XML selects exact submit Button rather than Tab"
    }

    if ($WithPostgres) {
        Invoke-Control 'android_r3_an12_postgres_composite_cleanup' {
            $sqlControl = @'
import json
import runpy
import sys

fx = runpy.run_path(sys.argv[1])
docker = fx['_resolve_docker']()
db = fx['_verify_docker_target'](docker)
session, actor, other, request = (f'00000000-0000-4000-8000-{i:012}' for i in range(1, 5))
marker = 'test-marker'
setup = f"""
SET search_path = pg_temp, pg_catalog;
CREATE TEMP TABLE sessions (id uuid PRIMARY KEY, description text);
CREATE TEMP TABLE audit_events (session_id uuid, actor_user_id uuid, action text, request_id uuid);
CREATE TEMP TABLE operation_requests (
  actor_user_id uuid, operation text, request_id uuid, result jsonb, payload_hash text,
  PRIMARY KEY (actor_user_id, operation, request_id)
);
INSERT INTO sessions VALUES ('{session}', '{marker}');
INSERT INTO audit_events VALUES ('{session}', '{actor}', 'RECORD_ATTENDANCE', '{request}');
INSERT INTO operation_requests VALUES
  ('{actor}', 'record_attendance', '{request}', '{{}}', ''),
  ('{other}', 'record_attendance', '{request}', '{{}}', ''),
  ('{actor}', 'start_session', '{request}', '{{}}', '');
"""
check = """
SELECT json_build_object('operations', (SELECT json_agg(actor_user_id::text || ':' || operation ORDER BY actor_user_id, operation) FROM operation_requests),
                         'audit', (SELECT count(*) FROM audit_events),
                         'sessions', (SELECT count(*) FROM sessions));
"""
cleanup = fx['_cleanup_transaction_sql'](session, marker, 1, 0)
actor_filter = 'AND o.actor_user_id = sma.actor_user_id'
assert cleanup.count(actor_filter) == 1
siblings = [f'{actor}:start_session', f'{other}:record_attendance']
for sql, expected in ((cleanup, siblings), (cleanup.replace(actor_filter, ''), siblings[:1])):
    targets, remaining = map(json.loads, fx['_sql'](docker, db, setup + sql + '\n' + check).splitlines())
    assert len(targets['targets']) == 3 - len(expected), targets
    assert remaining == {'operations': expected, 'audit': 0, 'sessions': 0}, remaining
'@
            $py = (Get-Command python -ErrorAction Stop).Source
            $res = Invoke-ChildProcess -ExePath $py -Arguments @('-I', '-c', $sqlControl, $fixtureScriptPath)
            Assert-Equal $res.ExitCode 0 'Real PostgreSQL cleanup preserved both sibling keys and exposed the actor-filter mutant'
        }
    }

    Invoke-Control 'android_r2_an14_adb_shell_argument_joining_dump_verify' {
        # 1. Absent file after rm -f => PASS
        $wsOk = New-MockAndroidWorkspace -Name 'r2-an14-ok'
        $mockOk = New-MockAndroidAppHarness -Workspace $wsOk
        $pOk = Set-AndroidUiDumpDevicePath -RunToken 'r2an14ok'
        $null = Invoke-AdbCommand -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -ArgList @('shell', 'uiautomator', 'dump', $pOk) -InjectedAdbRunner $mockOk.AdbRunner
        $rmRes = Remove-AndroidUiDumpFile -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -InjectedAdbRunner $mockOk.AdbRunner
        Assert-Equal $rmRes $true "Remove-AndroidUiDumpFile passes ADB shell joining check when file absent"

        # 2. File remains present (rm ignored) => UI_DUMP_CLEANUP_FAILED
        $wsPres = New-MockAndroidWorkspace -Name 'r2-an14-pres'
        $mockPres = New-MockAndroidAppHarness -Workspace $wsPres
        $pPres = Set-AndroidUiDumpDevicePath -RunToken 'r2an14pres'
        $null = Invoke-AdbCommand -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -ArgList @('shell', 'uiautomator', 'dump', $pPres) -InjectedAdbRunner $mockPres.AdbRunner
        $presCode = ''
        try {
            $null = Remove-AndroidUiDumpFile -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -InjectedAdbRunner ({
                param($fa, $t, $tag)
                if ($fa[2] -ceq 'shell' -and $fa[3] -ceq 'rm') {
                    return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
                }
                return (& $mockPres.AdbRunner $fa $t $tag)
            })
        } catch {
            $presCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $presCode 'UI_DUMP_CLEANUP_FAILED' "Detects PRESENT file after no-op rm"

        # 3. Verification shell returns nonzero => UI_DUMP_CLEANUP_FAILED
        $wsErr = New-MockAndroidWorkspace -Name 'r2-an14-err'
        $mockErr = New-MockAndroidAppHarness -Workspace $wsErr -Behavior @{ FailDumpVerifyShellError = $true }
        $pErr = Set-AndroidUiDumpDevicePath -RunToken 'r2an14err'
        $null = Invoke-AdbCommand -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -ArgList @('shell', 'uiautomator', 'dump', $pErr) -InjectedAdbRunner $mockErr.AdbRunner
        $errCode = ''
        try {
            $null = Remove-AndroidUiDumpFile -AdbExe 'mock-adb' -DeviceSerial 'emulator-5554' -InjectedAdbRunner $mockErr.AdbRunner
        } catch {
            $errCode = Get-AndroidUiErrorCode -Exception $_.Exception
        }
        Assert-Equal $errCode 'UI_DUMP_CLEANUP_FAILED' "Verification shell nonzero fails with UI_DUMP_CLEANUP_FAILED"
    }

    Invoke-Control 'android_r2_an15_cleanup_strict_targets_and_remaining_schema' {
        # 1. remaining = {} => exit 1 AND ownership journal NOT scrubbed
        $wsEmpty = New-MockAndroidWorkspace -Name 'r2-an15-empty' -DbConfig @{ cleanup_remaining_override_json = '{}' }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsEmpty -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an15-empty"
        $clnEmpty = Invoke-FixtureWithMockDocker -Workspace $wsEmpty -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $clnEmpty.ExitCode 1 "Cleanup remaining={} exits 1, never vacuously PASS"
        $ownEmpty = [System.IO.File]::ReadAllText((Join-Path $wsEmpty.Root '.build\bh07-android-lifecycle\private\android-r1-ownership.json'))
        Assert-True ($ownEmpty -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}') "Journal NOT scrubbed when remaining={} fails schema"

        # 2. remaining missing 'operations' key => exit 1 AND ownership journal NOT scrubbed
        $missingOpsJson = '{"sessions":0,"players":0,"expenses":0,"revisions":0,"charges":0,"audits":0}'
        $wsMissing = New-MockAndroidWorkspace -Name 'r2-an15-noops' -DbConfig @{ cleanup_remaining_override_json = $missingOpsJson }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsMissing -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an15-noops"
        $clnMissing = Invoke-FixtureWithMockDocker -Workspace $wsMissing -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $clnMissing.ExitCode 1 "Cleanup remaining missing operations exits 1"
        $ownMissing = [System.IO.File]::ReadAllText((Join-Path $wsMissing.Root '.build\bh07-android-lifecycle\private\android-r1-ownership.json'))
        Assert-True ($ownMissing -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}') "Journal NOT scrubbed when remaining missing operations"

        # 3. targets = {} => exit 1 AND ownership journal NOT scrubbed
        $wsTarg = New-MockAndroidWorkspace -Name 'r2-an15-targ' -DbConfig @{ cleanup_targets_override_json = '{}' }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsTarg -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 "Seed r2-an15-targ"
        $clnTarg = Invoke-FixtureWithMockDocker -Workspace $wsTarg -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal $clnTarg.ExitCode 1 "Cleanup targets={} exits 1"

        $numericOp = '{"targets":[{"actor_user_id":"11111111-1111-4111-8111-111111111111","operation":null,"request_id":"22222222-2222-4222-8222-222222222222"}]}'
        $wsType = New-MockAndroidWorkspace -Name 'r3-an15-type' -DbConfig @{ cleanup_targets_override_json = $numericOp }
        Assert-Equal (Invoke-FixtureWithMockDocker -Workspace $wsType -Action 'seed' -FixtureLabel 'android-r1').ExitCode 0 'Seed invalid operation type control'
        $invalid = Invoke-FixtureWithMockDocker -Workspace $wsType -Action 'cleanup' -FixtureLabel 'android-r1'
        Assert-Equal (($invalid.StdOut | ConvertFrom-Json).code) 'SQL_INVALID_TARGETS_SCHEMA' 'Null operation type is a schema error'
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
