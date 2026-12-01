param(
    [string]$FixtureLabel = '',
    [string]$Mode = '',
    [string]$Label = 'guarded-twophase',
    [string]$OutDir = '.build/bh07-firefox-headed-guarded-twophase',
    [string]$SampleIntervalMs = '500',
    [string]$MaxSamples = '360',
    [string]$MaxWindows = '32',
    [string]$OpenTimeoutSeconds = '60',
    [string]$DriverTimeoutSeconds = '180',
    [string]$GateTimeoutSeconds = '30',
    [string]$CloseTimeoutSeconds = '30',
    [string]$ObserverTimeoutMs = '2000',
    [string]$ProcessQueryTimeoutMs = '5000',
    [string]$Driver = '',
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$UnexpectedArgs = @()
)

$ErrorActionPreference = 'Stop'
$script:GuardErrorCode = 'GUARD_UNEXPECTED_ERROR'
$script:GuardErrorMsg = 'Guard failed: unexpected error'

. (Join-Path $PSScriptRoot 'firefox_headed_common.ps1')

function Import-GuardedRunHelpers {
    param([string]$GuardedRunPath)
    if (-not (Test-Path -LiteralPath $GuardedRunPath -PathType Leaf)) {
        Fail-Guard 'GUARD_MISSING_GUARDED_RUN' 'firefox_headed_guarded_run.ps1 not found'
    }
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($GuardedRunPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        Fail-Guard 'GUARD_INVALID_GUARDED_RUN' 'firefox_headed_guarded_run.ps1 failed AST parse'
    }
    $fnNames = @(
        'Test-GuardedLabel', 'Resolve-GuardedDriverFile', 'Test-StrictGuardedConfig',
        'Get-GuardedModeConfigSpec', 'Test-GuardedObserverSampleSchema', 'Test-GuardedCompleteObserverSample',
        'Test-GuardedPreconditionSample', 'ConvertFrom-GuardedRunCodeOutput',
        'New-GuardedNormalizedDriverResult', 'New-GuardedAbortedDriverOutcome',
        'Write-GuardedNormalizedDriverLog', 'Test-GuardedDriverOutcome'
    )
    $defs = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and ($fnNames -contains $node.Name)
    }, $true)
    $found = @($defs | ForEach-Object { $_.Name })
    foreach ($fn in $fnNames) {
        if ($found -notcontains $fn) {
            Fail-Guard 'GUARD_MISSING_GUARDED_HELPER' "missing helper '$fn' in firefox_headed_guarded_run.ps1"
        }
    }
    foreach ($def in $defs) {
        $fnText = $def.Extent.Text -replace '^\s*function\s+', 'function script:'
        . ([scriptblock]::Create($fnText))
    }
}

function Test-FixtureLabel {
    param([string]$FixtureLabel)
    if ([string]::IsNullOrEmpty($FixtureLabel)) {
        return $false
    }
    return ($FixtureLabel -cmatch '\Afirefox(-r[123])?\z')
}

function Initialize-SingleLinkCheckType {
    if (-not ('Bh07TwoPhase.Win32LinkProbe' -as [type])) {
        $src = @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Bh07TwoPhase {
    public static class Win32LinkProbe {
        [StructLayout(LayoutKind.Sequential)]
        private struct FILETIME {
            public uint dwLowDateTime;
            public uint dwHighDateTime;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct BY_HANDLE_FILE_INFORMATION {
            public uint FileAttributes;
            public FILETIME CreationTime;
            public FILETIME LastAccessTime;
            public FILETIME LastWriteTime;
            public uint VolumeSerialNumber;
            public uint FileSizeHigh;
            public uint FileSizeLow;
            public uint NumberOfLinks;
            public uint FileIndexHigh;
            public uint FileIndexLow;
        }
        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION lpFileInformation);

        public static int GetLinkCount(string path) {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                BY_HANDLE_FILE_INFORMATION info;
                if (!GetFileInformationByHandle(fs.SafeFileHandle, out info)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }
                return checked((int)info.NumberOfLinks);
            }
        }
    }
}
'@
        Add-Type -TypeDefinition $src -Language CSharp | Out-Null
    }
}

function Get-WindowsFileLinkCount {
    param([string]$Path)
    Initialize-SingleLinkCheckType
    return [Bh07TwoPhase.Win32LinkProbe]::GetLinkCount($Path)
}

function Assert-FileSafeSingleLink {
    param(
        [string]$FilePath,
        [string]$ExpectedDirFull = '',
        [string]$ErrorCode = 'GUARD_INVALID_HANDOFF_PATH',
        [switch]$AllowMissing
    )
    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        Fail-Guard $ErrorCode 'target path cannot be empty'
    }
    $canonTarget = [System.IO.Path]::GetFullPath($FilePath)
    if (-not [string]::IsNullOrWhiteSpace($ExpectedDirFull)) {
        $canonDir = [System.IO.Path]::GetFullPath($ExpectedDirFull)
        $parentCanon = [System.IO.Path]::GetFullPath((Split-Path -Parent $canonTarget))
        if ($parentCanon -ine $canonDir) {
            Fail-Guard $ErrorCode "canonical parent mismatch for $FilePath"
        }
    }
    if (-not (Test-Path -LiteralPath $canonTarget)) {
        if ($AllowMissing) {
            return $canonTarget
        }
        Fail-Guard $ErrorCode "expected file missing: $FilePath"
    }
    $item = Get-Item -LiteralPath $canonTarget -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $item.LinkTarget) -or $item.PSIsContainer) {
        Fail-Guard $ErrorCode "target cannot be a reparse point, link, or directory: $FilePath"
    }
    $linkCount = Get-WindowsFileLinkCount -Path $canonTarget
    if ($linkCount -ne 1) {
        Fail-Guard $ErrorCode "NTFS hard link rejected (NumberOfLinks=$linkCount) for $FilePath"
    }
    return $canonTarget
}

function Write-HandoffFileExclusiveNoAlias {
    param(
        [string]$TargetPath,
        [string]$ExpectedDirFull,
        [string]$Content = '',
        [byte[]]$Bytes = $null,
        [string]$FixtureLabel,
        [string]$ErrorCode = 'HANDOFF_TARGET_WRITE_FAILED'
    )
    $canonDir = [System.IO.Path]::GetFullPath($ExpectedDirFull)
    $dirItem = Get-Item -LiteralPath $canonDir -Force
    if (($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $dirItem.LinkTarget) -or (-not $dirItem.PSIsContainer)) {
        Fail-Guard $ErrorCode 'handoff directory cannot be a reparse point or non-directory'
    }
    $canonTarget = [System.IO.Path]::GetFullPath($TargetPath)
    $parentCanon = [System.IO.Path]::GetFullPath((Split-Path -Parent $canonTarget))
    if ($parentCanon -ine $canonDir) {
        Fail-Guard $ErrorCode 'handoff target canonical directory mismatch'
    }
    if (Test-Path -LiteralPath $canonTarget) {
        Fail-Guard $ErrorCode 'handoff target already exists (refusing overwrite / alias)'
    }

    $writeBytes = if ($null -ne $Bytes) { $Bytes } else { [System.Text.UTF8Encoding]::new($false).GetBytes($Content) }
    $expectedSha = Get-BytesSha256Hex -Bytes $writeBytes
    $tmpName = ".$FixtureLabel-" + ([guid]::NewGuid().ToString('N').Substring(0, 12)) + '.tmp'
    $tmpFull = [System.IO.Path]::GetFullPath((Join-Path $canonDir $tmpName))

    try {
        $fs = [System.IO.FileStream]::new($tmpFull, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $fs.Write($writeBytes, 0, $writeBytes.Length)
            $fs.Flush()
        } finally {
            $fs.Dispose()
        }
        $null = Assert-FileSafeSingleLink -FilePath $tmpFull -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
        if (Test-Path -LiteralPath $canonTarget) {
            Fail-Guard $ErrorCode 'handoff target appeared before atomic move'
        }
        [System.IO.File]::Move($tmpFull, $canonTarget, $false)
        $null = Assert-FileSafeSingleLink -FilePath $canonTarget -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
        Assert-WrittenFileSha256 -FilePath $canonTarget -ExpectedSha256 $expectedSha
        return $expectedSha
    } finally {
        if (Test-Path -LiteralPath $tmpFull) {
            Remove-Item -LiteralPath $tmpFull -Force -ErrorAction SilentlyContinue
        }
    }
}

function Replace-SafeExistingHandoffFile {
    param(
        [string]$TargetPath,
        [string]$ExpectedDirFull,
        [byte[]]$Bytes,
        [string]$ExpectedBeforeSha256,
        [string]$FixtureLabel,
        [string]$ErrorCode = 'HANDOFF_TARGET_WRITE_FAILED'
    )
    $canonDir = [System.IO.Path]::GetFullPath($ExpectedDirFull)
    $dirItem = Get-Item -LiteralPath $canonDir -Force
    if (($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $dirItem.LinkTarget) -or (-not $dirItem.PSIsContainer)) {
        Fail-Guard $ErrorCode 'handoff directory cannot be a reparse point or non-directory'
    }
    $canonTarget = Assert-FileSafeSingleLink -FilePath $TargetPath -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
    $curBytes = [System.IO.File]::ReadAllBytes($canonTarget)
    $curSha = Get-BytesSha256Hex -Bytes $curBytes
    if ($curSha -cne $ExpectedBeforeSha256) {
        Fail-Guard $ErrorCode 'existing target changed unexpectedly before safe atomic replace'
    }

    $expectedSha = Get-BytesSha256Hex -Bytes $Bytes
    $tmpName = ".$FixtureLabel-" + ([guid]::NewGuid().ToString('N').Substring(0, 12)) + '.tmp'
    $tmpFull = [System.IO.Path]::GetFullPath((Join-Path $canonDir $tmpName))

    try {
        $fs = [System.IO.FileStream]::new($tmpFull, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $fs.Write($Bytes, 0, $Bytes.Length)
            $fs.Flush()
        } finally {
            $fs.Dispose()
        }
        $null = Assert-FileSafeSingleLink -FilePath $tmpFull -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
        $null = Assert-FileSafeSingleLink -FilePath $canonTarget -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
        [System.IO.File]::Move($tmpFull, $canonTarget, $true)
        $null = Assert-FileSafeSingleLink -FilePath $canonTarget -ExpectedDirFull $canonDir -ErrorCode $ErrorCode
        Assert-WrittenFileSha256 -FilePath $canonTarget -ExpectedSha256 $expectedSha
        return $expectedSha
    } finally {
        if (Test-Path -LiteralPath $tmpFull) {
            Remove-Item -LiteralPath $tmpFull -Force -ErrorAction SilentlyContinue
        }
    }
}

function Resolve-GuardedNonReparseLeafFile {
    param(
        [string]$RepoRoot,
        [string]$RelPath,
        [string]$ErrorCode,
        [string]$LabelForError
    )
    if ([string]::IsNullOrWhiteSpace($RelPath) -or (-not (Test-SafeCmdArgument -Arg $RelPath))) {
        Fail-Guard $ErrorCode "$LabelForError path invalid"
    }
    $segments = @($RelPath.Trim().Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($segments.Count -eq 0 -or ($segments -contains '..') -or ($segments -contains '.')) {
        Fail-Guard $ErrorCode "$LabelForError path contains invalid segments"
    }
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $walk = $canonRepo
    for ($i = 0; $i -lt $segments.Count; $i++) {
        $walk = [System.IO.Path]::GetFullPath((Join-Path $walk $segments[$i]))
        if (-not (Test-Path -LiteralPath $walk)) {
            Fail-Guard $ErrorCode "$LabelForError not found"
        }
        $item = Get-Item -LiteralPath $walk -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $item.LinkTarget)) {
            Fail-Guard $ErrorCode "$LabelForError path or ancestor is a reparse point"
        }
        $isLast = ($i -eq ($segments.Count - 1))
        if ($isLast) {
            if ($item.PSIsContainer) {
                Fail-Guard $ErrorCode "$LabelForError must be a file, not a directory"
            }
        } elseif (-not $item.PSIsContainer) {
            Fail-Guard $ErrorCode "$LabelForError ancestor segment is not a directory"
        }
    }
    return (Assert-FileSafeSingleLink -FilePath $walk -ErrorCode $ErrorCode)
}

function Test-BuildHandoffTargetSafe {
    param(
        [string]$RepoRoot,
        [string]$FixtureLabel,
        [switch]$RequireCleanPhaseOutputs
    )
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $buildRoot = [System.IO.Path]::GetFullPath((Join-Path $canonRepo '.build'))
    if (-not (Test-Path -LiteralPath $buildRoot)) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build directory does not exist'
    }
    $bItem = Get-Item -LiteralPath $buildRoot -Force
    if (($bItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $bItem.LinkTarget) -or (-not $bItem.PSIsContainer)) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build must be a real non-reparse directory'
    }
    if (([System.IO.Path]::GetFullPath((Split-Path -Parent $buildRoot))) -ine $canonRepo) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build canonical parent mismatch'
    }

    $lcDir = [System.IO.Path]::GetFullPath((Join-Path $buildRoot 'web-lifecycle-20261113'))
    if (-not (Test-Path -LiteralPath $lcDir)) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build/web-lifecycle-20261113 directory does not exist'
    }
    $lcItem = Get-Item -LiteralPath $lcDir -Force
    if (($lcItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $lcItem.LinkTarget) -or (-not $lcItem.PSIsContainer)) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build/web-lifecycle-20261113 must be a real non-reparse directory'
    }
    if (([System.IO.Path]::GetFullPath((Split-Path -Parent $lcDir))) -ine $buildRoot) {
        Fail-Guard 'GUARD_INVALID_HANDOFF_PATH' '.build/web-lifecycle-20261113 canonical parent mismatch'
    }

    $phaseOutputs = @(
        "$FixtureLabel-prepare.log",
        "$FixtureLabel-retry.js",
        "$FixtureLabel-offline-db.json",
        "$FixtureLabel-retry.log",
        "$FixtureLabel-completed-db.json"
    )
    $allFixtureLeaves = @(
        "$FixtureLabel-prepare.js",
        "$FixtureLabel-ownership.json",
        "$FixtureLabel-seed.json"
    ) + $phaseOutputs

    foreach ($leaf in $allFixtureLeaves) {
        $p = [System.IO.Path]::GetFullPath((Join-Path $lcDir $leaf))
        $null = Assert-FileSafeSingleLink -FilePath $p -ExpectedDirFull $lcDir -ErrorCode 'GUARD_INVALID_HANDOFF_PATH' -AllowMissing
        if ($RequireCleanPhaseOutputs -and ($phaseOutputs -contains $leaf) -and (Test-Path -LiteralPath $p)) {
            Fail-Guard 'GUARD_STALE_PHASE_OUTPUTS' "pre-existing phase output $leaf refuses stale overwrite"
        }
    }
    return $lcDir
}

function Test-ExactInt {
    param($Val)
    if ($null -eq $Val -or ($Val -is [bool]) -or ($Val -is [string])) {
        return $false
    }
    return ($Val -is [int] -or $Val -is [int64] -or $Val -is [long])
}

function Test-PositiveFiniteNumber {
    param($Val)
    if ($null -eq $Val -or ($Val -is [bool]) -or ($Val -is [string]) -or
        ($Val -is [System.Collections.IDictionary]) -or ($Val -is [System.Array]) -or ($Val -is [System.Collections.IList])) {
        return $false
    }
    if (-not ($Val -is [int] -or $Val -is [int64] -or $Val -is [long] -or $Val -is [decimal] -or $Val -is [double])) {
        return $false
    }
    $d = [double]$Val
    return (-not [double]::IsNaN($d)) -and (-not [double]::IsInfinity($d)) -and ($d -gt 0)
}

function Test-Phase1PreparePayload {
    param($ParsedObject)
    $failOut = [ordered]@{
        valid                = $false
        error                = 'INVALID_PHASE1_HANDOFF_PAYLOAD'
        handoff_json         = $null
        document_time_origin = $null
        session_id_sha256_12 = $null
        request_id_sha256_12 = $null
        payload_sha256_12    = $null
    }
    if ($null -eq $ParsedObject -or ($ParsedObject -isnot [System.Collections.IDictionary])) {
        return $failOut
    }
    if ((-not $ParsedObject.Contains('ok')) -or ($ParsedObject['ok'] -isnot [bool]) -or ($ParsedObject['ok'] -ne $true)) {
        return $failOut
    }
    if ($ParsedObject.Contains('phase')) {
        if (($ParsedObject['phase'] -isnot [string]) -or ($ParsedObject['phase'] -cne 'prepare_offline')) {
            return $failOut
        }
    }
    if ((-not $ParsedObject.Contains('document_time_origin')) -or (-not (Test-PositiveFiniteNumber -Val $ParsedObject['document_time_origin']))) {
        return $failOut
    }
    if ((-not $ParsedObject.Contains('FIRST_COMPLETE_PAYLOAD')) -or ($null -eq $ParsedObject['FIRST_COMPLETE_PAYLOAD']) -or ($ParsedObject['FIRST_COMPLETE_PAYLOAD'] -isnot [System.Collections.IDictionary])) {
        return $failOut
    }

    $payload = $ParsedObject['FIRST_COMPLETE_PAYLOAD']
    if ($payload.Count -ne 3) {
        return $failOut
    }
    $keySet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($pk in $payload.Keys) {
        [void]$keySet.Add([string]$pk)
    }
    foreach ($reqKey in @('p_session_id', 'p_expected_version', 'p_request_id')) {
        if (-not $keySet.Contains($reqKey)) {
            return $failOut
        }
    }

    $uuidRe = '\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z'
    $psid = $payload['p_session_id']
    if (($psid -isnot [string]) -or ($psid -cnotmatch $uuidRe)) {
        return $failOut
    }
    if ($ParsedObject.Contains('session_id')) {
        if (($ParsedObject['session_id'] -isnot [string]) -or ($ParsedObject['session_id'] -cne $psid)) {
            return $failOut
        }
    }
    if ((-not (Test-ExactInt -Val $payload['p_expected_version'])) -or ([int64]$payload['p_expected_version'] -ne 2L)) {
        return $failOut
    }
    $prid = $payload['p_request_id']
    if (($prid -isnot [string]) -or ($prid -cnotmatch $uuidRe)) {
        return $failOut
    }

    $docOrigin = $ParsedObject['document_time_origin']
    $minimalPayload = [ordered]@{
        p_session_id       = [string]$psid
        p_expected_version = [int64]$payload['p_expected_version']
        p_request_id       = [string]$prid
    }
    $handoffObj = [ordered]@{
        ok                     = $true
        FIRST_COMPLETE_PAYLOAD = $minimalPayload
        document_time_origin   = $docOrigin
    }
    $handoffJson = $handoffObj | ConvertTo-Json -Depth 4 -Compress
    if ([string]::IsNullOrWhiteSpace($handoffJson) -or (-not $handoffJson.StartsWith('{')) -or ($handoffJson -match '[\r\n]') -or $handoffJson.Contains('### Error')) {
        return $failOut
    }

    $sidSha12 = (Get-TextSha256Hex -Text ([string]$psid)).Substring(0, 12)
    $ridSha12 = (Get-TextSha256Hex -Text ([string]$prid)).Substring(0, 12)
    $payloadSha12 = (Get-TextSha256Hex -Text ($minimalPayload | ConvertTo-Json -Depth 4 -Compress)).Substring(0, 12)

    return [ordered]@{
        valid                = $true
        error                = $null
        handoff_json         = $handoffJson
        document_time_origin = $docOrigin
        session_id_sha256_12 = $sidSha12
        request_id_sha256_12 = $ridSha12
        payload_sha256_12    = $payloadSha12
    }
}

function Read-VerifiedRetryDriverBuffer {
    param(
        [byte[]]$TemplateBytes,
        [byte[]]$PrepareLogBytes,
        [string]$RetryDriverPath,
        [string]$ExpectedDirFull = '',
        [string]$OwnershipJsonPath = ''
    )
    $failRes = [ordered]@{
        valid  = $false
        error  = 'PHASE2_RETRY_TEMPLATE_MISMATCH'
        bytes  = $null
        text   = $null
        sha256 = $null
    }
    try {
        $retCanon = Assert-FileSafeSingleLink -FilePath $RetryDriverPath -ExpectedDirFull $ExpectedDirFull -ErrorCode 'PHASE2_RETRY_TEMPLATE_MISMATCH'
        $utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)

        $prepText = $utf8Strict.GetString($PrepareLogBytes).Trim()
        $prepObj = $prepText | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
        $p1Val = Test-Phase1PreparePayload -ParsedObject $prepObj
        if (-not $p1Val.valid) {
            return $failRes
        }
        $p = $prepObj['FIRST_COMPLETE_PAYLOAD']
        $sid = [string]$p['p_session_id']
        $orderedPayload = [ordered]@{
            p_session_id       = $sid
            p_expected_version = [int64]$p['p_expected_version']
            p_request_id       = [string]$p['p_request_id']
        }
        $compactPayload = $orderedPayload | ConvertTo-Json -Depth 4 -Compress

        if (-not [string]::IsNullOrWhiteSpace($OwnershipJsonPath) -and (Test-Path -LiteralPath $OwnershipJsonPath)) {
            $ownCanon = Assert-FileSafeSingleLink -FilePath $OwnershipJsonPath -ExpectedDirFull $ExpectedDirFull -ErrorCode 'PHASE2_RETRY_TEMPLATE_MISMATCH'
            $ownText = $utf8Strict.GetString([System.IO.File]::ReadAllBytes($ownCanon))
            $ownObj = $ownText | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if (($null -eq $ownObj) -or (-not $ownObj.Contains('session')) -or ($ownObj['session'] -cne $sid)) {
                return $failRes
            }
        }

        if ($null -eq $TemplateBytes -or $TemplateBytes.Length -eq 0) {
            return $failRes
        }
        if ($TemplateBytes.Length -ge 3 -and $TemplateBytes[0] -eq 0xEF -and $TemplateBytes[1] -eq 0xBB -and $TemplateBytes[2] -eq 0xBF) {
            return $failRes
        }

        # Single atomic disk read of generated retry.js into one buffer used for BOTH validation and SHA-256
        [byte[]]$retBytes = [System.IO.File]::ReadAllBytes($retCanon)
        if ($retBytes.Length -eq 0) {
            return $failRes
        }
        if ($retBytes.Length -ge 3 -and $retBytes[0] -eq 0xEF -and $retBytes[1] -eq 0xBB -and $retBytes[2] -eq 0xBF) {
            return $failRes
        }
        if ($retBytes.Length -ge 2 -and (($retBytes[0] -eq 0xFF -and $retBytes[1] -eq 0xFE) -or ($retBytes[0] -eq 0xFE -and $retBytes[1] -eq 0xFF))) {
            return $failRes
        }

        $retText = $utf8Strict.GetString($retBytes)
        if ($retText.Contains('/*BH07_RETRY_START*/') -or $retText.Contains('/*BH07_RETRY_END*/')) {
            return $failRes
        }
        $tplNorm = ($utf8Strict.GetString($TemplateBytes)).Replace("`r`n", "`n")
        $actualNorm = $retText.Replace("`r`n", "`n")

        $expectedNorm = $tplNorm.Replace("const SESSION_ID = '__BH07_SESSION_ID__';", "const SESSION_ID = '$sid';")
        $expectedNorm = $expectedNorm.Replace("const PHASE = 'prepare_offline';", "const PHASE = 'retry_online';")
        $expectedNorm = $expectedNorm.Replace('const FIRST_COMPLETE_PAYLOAD = null;', "const FIRST_COMPLETE_PAYLOAD = $compactPayload;")

        if (($expectedNorm -ceq $tplNorm) -or ($actualNorm -cne $expectedNorm)) {
            return $failRes
        }

        $retSha256 = Get-BytesSha256Hex -Bytes $retBytes
        return [ordered]@{
            valid  = $true
            error  = $null
            bytes  = $retBytes
            text   = $retText
            sha256 = $retSha256
        }
    } catch {
        return $failRes
    }
}

function New-CompositePhase2DriverText {
    param(
        [string]$RetryDriverText,
        $ExpectedDocumentTimeOrigin
    )
    if ([string]::IsNullOrWhiteSpace($RetryDriverText)) {
        Fail-Guard 'PHASE2_DRIVER_INVALID' 'retry driver text cannot be empty'
    }
    if ($RetryDriverText.Contains('/*BH07_RETRY_START*/') -or $RetryDriverText.Contains('/*BH07_RETRY_END*/')) {
        Fail-Guard 'PHASE2_DRIVER_INVALID' 'retry driver text contains reserved composite marker'
    }
    if (-not (Test-PositiveFiniteNumber -Val $ExpectedDocumentTimeOrigin)) {
        Fail-Guard 'PHASE2_DRIVER_INVALID' 'invalid phase 1 document_time_origin for composite driver'
    }
    $docOriginLiteral = ([double]$ExpectedDocumentTimeOrigin).ToString('G17', [System.Globalization.CultureInfo]::InvariantCulture)

    $prefix = @"
async page => {
  const EXPECTED_ORIGIN = 'http://127.0.0.1:8088';
  const EXPECTED_DOC_TIME_ORIGIN = $docOriginLiteral;
  class Bh07DocumentChangedError extends Error {
    constructor() {
      super('DOCUMENT_CHANGED');
    }
  }
  async function assertDocumentUnchanged() {
    if (!page || (typeof page.isClosed === 'function' && page.isClosed())) {
      throw new Bh07DocumentChangedError();
    }
    const info = await page.evaluate(() => ({
      location_origin: (window && window.location) ? String(window.location.origin) : '',
      document_time_origin: (typeof performance !== 'undefined') ? performance.timeOrigin : null
    }));
    if (!info || info.location_origin !== EXPECTED_ORIGIN || typeof info.document_time_origin !== 'number' || !Number.isFinite(info.document_time_origin) || info.document_time_origin !== EXPECTED_DOC_TIME_ORIGIN) {
      throw new Bh07DocumentChangedError();
    }
  }
  try {
    await assertDocumentUnchanged();
  } catch (preErr) {
    if (preErr instanceof Bh07DocumentChangedError) {
      return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED' };
    }
    throw preErr;
  }
  const innerRetry = (/*BH07_RETRY_START*/
"@.TrimEnd("`r", "`n")

    $suffix = @'
/*BH07_RETRY_END*/);
  const guardedPage = new Proxy(page, {
    get(target, prop) {
      if (prop === 'getByRole') {
        return (role, options) => {
          const loc = target.getByRole(role, options);
          if (role === 'button' && options && (options.name === '\u0110\u1ed3ng \u00fd' || options.name === 'K\u1ebft th\u00fac bu\u1ed5i ch\u01a1i') && loc && (typeof loc === 'object' || typeof loc === 'function')) {
            return new Proxy(loc, {
              get(lTarget, lProp) {
                if (lProp === 'click') {
                  return async (...clickArgs) => {
                    await assertDocumentUnchanged();
                    await lTarget.click(...clickArgs);
                    // Locator auto-waiting can re-target before click resolves.
                    await assertDocumentUnchanged();
                  };
                }
                const lv = Reflect.get(lTarget, lProp, lTarget);
                return typeof lv === 'function' ? lv.bind(lTarget) : lv;
              }
            });
          }
          return loc;
        };
      }
      if (prop === 'waitForResponse') {
        return (...args) => {
          const p = target.waitForResponse(...args);
          if (p && typeof p.catch === 'function') {
            p.catch(() => {});
          }
          return p;
        };
      }
      const val = Reflect.get(target, prop, target);
      return typeof val === 'function' ? val.bind(target) : val;
    }
  });
  try {
    const retryRes = await innerRetry(guardedPage);
    if (!retryRes || retryRes.ok !== true || retryRes.document_time_origin !== EXPECTED_DOC_TIME_ORIGIN) {
      return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED' };
    }
    return retryRes;
  } catch (runErr) {
    if (runErr instanceof Bh07DocumentChangedError) {
      return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED' };
    }
    throw runErr;
  }
}
'@

    return ($prefix + $RetryDriverText + $suffix + "`n")
}

function Get-EmbeddedRetryBytesFromCompositeText {
    param([string]$CompositeText)
    $startMarker = '/*BH07_RETRY_START*/'
    $endMarker = '/*BH07_RETRY_END*/'
    if ([string]::IsNullOrEmpty($CompositeText)) {
        Fail-Guard 'DRIVER_TAMPERED_MID_RUN' 'composite driver text empty'
    }
    $firstStart = $CompositeText.IndexOf($startMarker, [System.StringComparison]::Ordinal)
    if ($firstStart -lt 0) {
        Fail-Guard 'DRIVER_TAMPERED_MID_RUN' 'composite driver missing start marker'
    }
    $secondStart = $CompositeText.IndexOf($startMarker, $firstStart + $startMarker.Length, [System.StringComparison]::Ordinal)
    if ($secondStart -ge 0) {
        Fail-Guard 'DRIVER_TAMPERED_MID_RUN' 'composite driver has duplicate start marker'
    }
    $bodyStart = $firstStart + $startMarker.Length
    $firstEnd = $CompositeText.IndexOf($endMarker, $bodyStart, [System.StringComparison]::Ordinal)
    if ($firstEnd -lt 0) {
        Fail-Guard 'DRIVER_TAMPERED_MID_RUN' 'composite driver missing end marker'
    }
    $secondEnd = $CompositeText.IndexOf($endMarker, $firstEnd + $endMarker.Length, [System.StringComparison]::Ordinal)
    if ($secondEnd -ge 0) {
        Fail-Guard 'DRIVER_TAMPERED_MID_RUN' 'composite driver has duplicate end marker'
    }
    $innerText = $CompositeText.Substring($bodyStart, $firstEnd - $bodyStart)
    return ([System.Text.UTF8Encoding]::new($false, $true).GetBytes($innerText))
}

function Assert-CompositePhase2DriverBeforeRun {
    param(
        [string]$CompositeDriverFullPath,
        [string]$RunSubDirFull,
        [string]$ExpectedCompositeSha256,
        [string]$ExpectedRetrySha256
    )
    try {
        $canonComp = Assert-FileSafeSingleLink -FilePath $CompositeDriverFullPath -ExpectedDirFull $RunSubDirFull -ErrorCode 'DRIVER_TAMPERED_MID_RUN'
        $compBytes = [System.IO.File]::ReadAllBytes($canonComp)
        $compSha = Get-BytesSha256Hex -Bytes $compBytes
        if ($compSha -cne $ExpectedCompositeSha256) {
            return [ordered]@{ valid = $false; composite_sha256 = $compSha; embedded_retry_sha256 = $null }
        }
        $compText = [System.Text.UTF8Encoding]::new($false, $true).GetString($compBytes)
        $embeddedBytes = Get-EmbeddedRetryBytesFromCompositeText -CompositeText $compText
        $embeddedSha = Get-BytesSha256Hex -Bytes $embeddedBytes
        if ($embeddedSha -cne $ExpectedRetrySha256) {
            return [ordered]@{ valid = $false; composite_sha256 = $compSha; embedded_retry_sha256 = $embeddedSha }
        }
        return [ordered]@{ valid = $true; composite_sha256 = $compSha; embedded_retry_sha256 = $embeddedSha }
    } catch {
        return [ordered]@{ valid = $false; composite_sha256 = $null; embedded_retry_sha256 = $null }
    }
}

function Test-Phase2RetryPayload {
    param(
        $ParsedObject,
        $ExpectedDocumentTimeOrigin,
        [string]$ExpectedSessionIdSha256_12
    )
    $failOut = [ordered]@{
        valid                     = $false
        error                     = 'INVALID_PHASE2_HANDOFF_PAYLOAD'
        handoff_json              = $null
        document_time_origin_same = $false
    }
    if ($null -eq $ParsedObject -or ($ParsedObject -isnot [System.Collections.IDictionary])) {
        return $failOut
    }
    if ((-not $ParsedObject.Contains('ok')) -or ($ParsedObject['ok'] -isnot [bool]) -or ($ParsedObject['ok'] -ne $true)) {
        return $failOut
    }
    if ($ParsedObject.Contains('phase')) {
        if (($ParsedObject['phase'] -isnot [string]) -or ($ParsedObject['phase'] -cne 'retry_online')) {
            return $failOut
        }
    }
    if ($ParsedObject.Contains('session_id')) {
        $uuidRe = '\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z'
        if (($ParsedObject['session_id'] -isnot [string]) -or ($ParsedObject['session_id'] -cnotmatch $uuidRe)) {
            return $failOut
        }
        $gotSid12 = (Get-TextSha256Hex -Text ([string]$ParsedObject['session_id'])).Substring(0, 12)
        if ($gotSid12 -cne $ExpectedSessionIdSha256_12) {
            return $failOut
        }
    }
    if ((-not $ParsedObject.Contains('document_time_origin')) -or (-not (Test-PositiveFiniteNumber -Val $ParsedObject['document_time_origin']))) {
        return $failOut
    }
    if ([double]$ParsedObject['document_time_origin'] -ne [double]$ExpectedDocumentTimeOrigin) {
        $failOut['error'] = 'PHASE2_DOCUMENT_CHANGED'
        return $failOut
    }
    if ((-not $ParsedObject.Contains('full_payload_same')) -or ($ParsedObject['full_payload_same'] -isnot [bool]) -or ($ParsedObject['full_payload_same'] -ne $true)) {
        return $failOut
    }
    if ((-not $ParsedObject.Contains('request_id_same')) -or ($ParsedObject['request_id_same'] -isnot [bool]) -or ($ParsedObject['request_id_same'] -ne $true)) {
        return $failOut
    }
    if ((-not $ParsedObject.Contains('rpc_status')) -or (-not (Test-ExactInt -Val $ParsedObject['rpc_status'])) -or ([int64]$ParsedObject['rpc_status'] -ne 200L)) {
        return $failOut
    }

    $handoffObj = [ordered]@{
        ok                   = $true
        document_time_origin = $ParsedObject['document_time_origin']
        full_payload_same    = $true
        request_id_same      = $true
        rpc_status           = 200L
    }
    $handoffJson = $handoffObj | ConvertTo-Json -Depth 4 -Compress
    if ([string]::IsNullOrWhiteSpace($handoffJson) -or (-not $handoffJson.StartsWith('{')) -or ($handoffJson -match '[\r\n]') -or $handoffJson.Contains('### Error')) {
        return $failOut
    }

    return [ordered]@{
        valid                     = $true
        error                     = $null
        handoff_json              = $handoffJson
        document_time_origin_same = $true
    }
}

function Test-GuardedGateOutcome {
    param(
        [string]$ExpectedAction,
        [string]$ExpectedFixtureLabel,
        [int]$ExitCode,
        [bool]$TimedOut,
        [bool]$CleanupOk,
        [string]$RawOutput
    )
    if ($ExpectedAction -cne 'offline' -and $ExpectedAction -cne 'completed') {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_INVALID_ACTION'; stdout_normalized = $null }
    }
    if ($TimedOut) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_TIMEOUT'; stdout_normalized = $null }
    }
    if (-not $CleanupOk) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_CLEANUP_INCOMPLETE'; stdout_normalized = $null }
    }
    if ($ExitCode -ne 0) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_NONZERO_EXIT'; stdout_normalized = $null }
    }
    if ([string]::IsNullOrWhiteSpace($RawOutput)) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_OUTPUT_EMPTY'; stdout_normalized = $null }
    }

    $candidate = $RawOutput.Trim()
    $obj = $null
    try {
        $jsonOptions = [System.Text.Json.JsonDocumentOptions]::new()
        $jsonOptions.MaxDepth = 64
        $doc = [System.Text.Json.JsonDocument]::Parse($candidate, $jsonOptions)
        try {
            if ($doc.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
                return [ordered]@{ gate_ok = $false; gate_error = 'GATE_OUTPUT_INVALID'; stdout_normalized = $null }
            }
            $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($prop in $doc.RootElement.EnumerateObject()) {
                if (-not $names.Add($prop.Name)) {
                    return [ordered]@{ gate_ok = $false; gate_error = 'GATE_OUTPUT_INVALID'; stdout_normalized = $null }
                }
            }
        } finally {
            $doc.Dispose()
        }
        $obj = $candidate | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    } catch {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_OUTPUT_INVALID'; stdout_normalized = $null }
    }

    if ($null -eq $obj -or ($obj -isnot [System.Collections.IDictionary])) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_OUTPUT_INVALID'; stdout_normalized = $null }
    }

    $expLifecycle = if ($ExpectedAction -ceq 'offline') { 'in_progress' } else { 'completed' }
    $expVersion = if ($ExpectedAction -ceq 'offline') { 2L } else { 3L }
    $expDone = if ($ExpectedAction -ceq 'offline') { 0L } else { 1L }

    $enumChecks = @(
        @{ Key = 'label'; Expected = $ExpectedFixtureLabel },
        @{ Key = 'stage'; Expected = $ExpectedAction },
        @{ Key = 'db_gate'; Expected = 'PASS' },
        @{ Key = 'lifecycle'; Expected = $expLifecycle }
    )
    foreach ($ec in $enumChecks) {
        if ((-not $obj.Contains($ec.Key)) -or ($obj[$ec.Key] -isnot [string]) -or ($obj[$ec.Key] -cne $ec.Expected)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
    }

    $intChecks = @(
        @{ Key = 'version'; Expected = $expVersion; Min = $null },
        @{ Key = 'billing_input_version'; Expected = $null; Min = 1L },
        @{ Key = 'players_present'; Expected = 2L; Min = $null },
        @{ Key = 'revision_count'; Expected = 1L; Min = $null },
        @{ Key = 'charge_count'; Expected = 2L; Min = $null },
        @{ Key = 'charge_total'; Expected = 200000L; Min = $null },
        @{ Key = 'completed_audits'; Expected = $expDone; Min = $null },
        @{ Key = 'complete_operations'; Expected = $expDone; Min = $null },
        @{ Key = 'exact_request_operations'; Expected = $expDone; Min = $null },
        @{ Key = 'exact_request_audits'; Expected = $expDone; Min = $null },
        @{ Key = 'payments'; Expected = 0L; Min = $null }
    )
    foreach ($ic in $intChecks) {
        if (-not $obj.Contains($ic.Key)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
        $iv = $obj[$ic.Key]
        if (-not (Test-ExactInt -Val $iv)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
        if ($null -ne $ic.Expected -and ([int64]$iv -ne [int64]$ic.Expected)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
        if ($null -ne $ic.Min -and ([int64]$iv -lt [int64]$ic.Min)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
    }

    if ((-not $obj.Contains('billing_current')) -or ($obj['billing_current'] -isnot [bool]) -or ($obj['billing_current'] -ne $true)) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
    }

    if (-not $obj.Contains('charges')) {
        return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
    }
    if ($obj.Contains('charges')) {
        $ch = $obj['charges']
        if (($null -eq $ch) -or (-not (($ch -is [System.Array]) -or ($ch -is [System.Collections.IList]))) -or ($ch.Count -ne 2)) {
            return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
        }
        foreach ($cv in $ch) {
            if ((-not (Test-ExactInt -Val $cv)) -or ([int64]$cv -ne 100000L)) {
                return [ordered]@{ gate_ok = $false; gate_error = 'GATE_RESULT_MISMATCH'; stdout_normalized = $null }
            }
        }
    }

    # Strictly scalar allowlisted number/bool/enum-string fields only
    $normalized = [ordered]@{
        label                    = [string]$obj['label']
        stage                    = [string]$obj['stage']
        db_gate                  = [string]$obj['db_gate']
        lifecycle                = [string]$obj['lifecycle']
        version                  = [int64]$obj['version']
        billing_input_version    = [int64]$obj['billing_input_version']
        players_present          = [int64]$obj['players_present']
        revision_count           = [int64]$obj['revision_count']
        charge_count             = [int64]$obj['charge_count']
        charge_total             = [int64]$obj['charge_total']
        completed_audits         = [int64]$obj['completed_audits']
        complete_operations      = [int64]$obj['complete_operations']
        exact_request_operations = [int64]$obj['exact_request_operations']
        exact_request_audits     = [int64]$obj['exact_request_audits']
        payments                 = [int64]$obj['payments']
        billing_current          = [bool]$obj['billing_current']
    }

    return [ordered]@{
        gate_ok           = $true
        gate_error        = $null
        stdout_normalized = $normalized
    }
}

function Write-GuardedNormalizedGateLog {
    param(
        [string]$LogFilePath,
        [string]$Action,
        [string]$RawOutput,
        [bool]$TimedOut,
        [bool]$CleanupOk,
        [int]$ExitCode,
        [bool]$GateOk,
        $GateError,
        $StdoutNormalized
    )
    $rawStr = if ($null -eq $RawOutput) { '' } else { [string]$RawOutput }
    $rawBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($rawStr)
    $rawSha256 = Get-BytesSha256Hex -Bytes $rawBytes
    $logObj = [ordered]@{
        contract          = 'guarded_gate_log_v1'
        action            = $Action
        timed_out         = $TimedOut
        cleanup_ok        = $CleanupOk
        exit_code         = $ExitCode
        raw_byte_length   = $rawBytes.Length
        raw_output_sha256 = $rawSha256
        gate_ok           = $GateOk
        gate_error        = $GateError
        stdout_normalized = $StdoutNormalized
    }
    $logJson = $logObj | ConvertTo-Json -Depth 8
    Write-Utf8NoBomSafe -FilePath $LogFilePath -Content $logJson
    $writtenSha = Get-BytesSha256Hex -Bytes ([System.IO.File]::ReadAllBytes($LogFilePath))
    return [ordered]@{
        log_sha256        = $writtenSha
        raw_output_sha256 = $rawSha256
    }
}

function Invoke-GateProcessWithDeadline {
    param(
        [string]$Action,
        [string[]]$GateArgv,
        [string]$RepoRoot,
        [string]$GateWorkDir = '',
        [string]$FixtureFullPath = '',
        [string]$FixtureLabel,
        [string]$PythonExe,
        [int]$GateTimeoutSec,
        [scriptblock]$InjectedGateRunner = $null,
        [scriptblock]$InjectedStartGateProcess = $null,
        [scriptblock]$InjectedGatePoll = $null
    )
    $effectiveWorkDir = if (-not [string]::IsNullOrWhiteSpace($GateWorkDir)) { $GateWorkDir } else { $RepoRoot }
    if ($null -ne $InjectedGateRunner -and $null -eq $InjectedStartGateProcess) {
        return (& $InjectedGateRunner $Action $GateArgv $effectiveWorkDir ($GateTimeoutSec * 1000) $FixtureLabel)
    }

    $scriptTarget = if (-not [string]::IsNullOrWhiteSpace($FixtureFullPath)) { $FixtureFullPath } else { $GateArgv[2] }
    $gateArgsOnly = [string[]]@('-I', $scriptTarget, $Action, $FixtureLabel)
    $gateHandle = $null
    $timedOut = $false
    try {
        $gateDeadline = [datetime]::UtcNow.AddSeconds($GateTimeoutSec)
        $gateHandle = if ($null -ne $InjectedStartGateProcess) {
            & $InjectedStartGateProcess $Action $gateArgsOnly $effectiveWorkDir
        } else {
            Start-BoundedChildProcess -ExePath $PythonExe -ArgList $gateArgsOnly -WorkDir $effectiveWorkDir
        }
        $procObj = $gateHandle.Process

        while (-not $procObj.HasExited) {
            $remMs = [int]([Math]::Max(0, ($gateDeadline - [datetime]::UtcNow).TotalMilliseconds))
            if ($remMs -le 0) {
                $timedOut = $true
                break
            }
            $waitMs = [Math]::Min(100, $remMs)
            [void]$procObj.WaitForExit($waitMs)
            if ($null -ne $InjectedGatePoll) {
                & $InjectedGatePoll
            }
        }

        if (-not $timedOut) {
            if (-not $procObj.HasExited) {
                $timedOut = $true
            } else {
                try {
                    $finalGateExitUtc = $procObj.ExitTime.ToUniversalTime()
                    if ($finalGateExitUtc -gt $gateDeadline) {
                        $timedOut = $true
                    }
                } catch {
                    $timedOut = $true
                }
            }
        }

        $doneGate = Complete-BoundedChildProcess -Handle $gateHandle -KillOnNotExited $timedOut
        $gateHandle = $null
        return [pscustomobject]@{
            ExitCode  = [int]$doneGate.ExitCode
            Output    = [string]$doneGate.Output
            TimedOut  = [bool]$timedOut
            CleanupOk = [bool]$doneGate.CleanupOk
        }
    } finally {
        if ($null -ne $gateHandle) {
            try { $null = Complete-BoundedChildProcess -Handle $gateHandle -KillOnNotExited $true } catch {}
        }
    }
}

function Invoke-GuardedDbGate {
    param(
        [string]$Action,
        [string]$RepoRoot,
        [string]$GateWorkDir = '',
        [string]$GateWorkDirRelForward = '',
        [string]$FixtureFullPath = '',
        [string]$FixtureLabel,
        [string[]]$GateArgv,
        [string]$PythonExe,
        [int]$GateTimeoutSec,
        [string]$GateLogFullPath,
        [string]$GateLogRelForward,
        [scriptblock]$InjectedGateRunner = $null,
        [scriptblock]$InjectedStartGateProcess = $null,
        [scriptblock]$InjectedGatePoll = $null
    )
    if ($Action -cne 'offline' -and $Action -cne 'completed') {
        Fail-Guard 'GUARD_INVALID_GATE_ACTION' 'only offline and completed gate actions are allowlisted'
    }

    $procRes = Invoke-GateProcessWithDeadline `
        -Action $Action `
        -GateArgv $GateArgv `
        -RepoRoot $RepoRoot `
        -GateWorkDir $GateWorkDir `
        -FixtureFullPath $FixtureFullPath `
        -FixtureLabel $FixtureLabel `
        -PythonExe $PythonExe `
        -GateTimeoutSec $GateTimeoutSec `
        -InjectedGateRunner $InjectedGateRunner `
        -InjectedStartGateProcess $InjectedStartGateProcess `
        -InjectedGatePoll $InjectedGatePoll

    $exitCode = [int]$procRes.ExitCode
    $timedOut = [bool]$procRes.TimedOut
    $cleanupOk = [bool]$procRes.CleanupOk
    $rawOut = [string]$procRes.Output

    $outcome = Test-GuardedGateOutcome `
        -ExpectedAction $Action `
        -ExpectedFixtureLabel $FixtureLabel `
        -ExitCode $exitCode `
        -TimedOut $timedOut `
        -CleanupOk $cleanupOk `
        -RawOutput $rawOut

    $logWrite = Write-GuardedNormalizedGateLog `
        -LogFilePath $GateLogFullPath `
        -Action $Action `
        -RawOutput $rawOut `
        -TimedOut $timedOut `
        -CleanupOk $cleanupOk `
        -ExitCode $exitCode `
        -GateOk ([bool]$outcome.gate_ok) `
        -GateError $outcome.gate_error `
        -StdoutNormalized $outcome.stdout_normalized

    $receiptBlock = [ordered]@{
        action            = $Action
        attempted         = $true
        gate_argv         = $GateArgv
        resolution_root  = 'repo_root'
        gate_work_dir     = if (-not [string]::IsNullOrWhiteSpace($GateWorkDirRelForward)) { $GateWorkDirRelForward } else { $null }
        exit_code         = $exitCode
        timed_out         = $timedOut
        cleanup_ok        = $cleanupOk
        gate_ok           = [bool]$outcome.gate_ok
        gate_error        = $outcome.gate_error
        raw_output_sha256 = $logWrite.raw_output_sha256
        gate_log_path     = $GateLogRelForward
        gate_log_sha256   = $logWrite.log_sha256
        stdout_normalized = $outcome.stdout_normalized
    }

    return [ordered]@{
        gate_ok      = [bool]$outcome.gate_ok
        gate_error   = $outcome.gate_error
        timed_out    = $timedOut
        cleanup_ok   = $cleanupOk
        gate_receipt = $receiptBlock
    }
}

function Invoke-GuardedRunCodeStage {
    param(
        [string]$PhaseTag,
        [string]$PhaseName,
        [string]$RepoRoot,
        [string]$Mode,
        [string]$SessionName,
        [string]$CfgRelForward,
        [hashtable]$DriverInfo,
        [string[]]$RunCodeArgv,
        [string]$DriverLogFullPath,
        [string]$DriverLogRelForward,
        $PreconditionSample,
        $PreconditionCheck,
        [int]$SampleIntervalMs,
        [int]$MaxSamples,
        [int]$MaxWindows,
        [int]$DriverTimeoutSec,
        [int]$ObserverTimeoutMs,
        [int]$ProcessQueryTimeoutMs,
        [datetime]$OpenStartedUtc,
        [object[]]$BeforeProcs,
        [string]$ExpectedCacheRoot,
        [hashtable]$OwnedLauncherMap,
        [hashtable]$TrackedPidMap,
        [int[]]$ActivePids,
        [scriptblock]$GetProcsBlock,
        [scriptblock]$RunObsBlock,
        [scriptblock]$TrackLauncherBlock,
        [hashtable]$CleanupTrack,
        [scriptblock]$InjectedCliRunner,
        [scriptblock]$InjectedStartRunCodeProcess,
        [string]$NpxExe
    )

    $stageCaseError = $null
    $stageCleanupOk = $true
    $stageCleanupError = $null
    $stageDriverAttempted = $false
    $runCodeExit = $null
    $driverLogSha256 = $null
    $driverRawSha256 = $null
    $driverOk = $false
    $driverError = $null
    $driverResult = $null
    $parsedObject = $null
    $parsedFailObject = $null
    $duringSamples = [System.Collections.Generic.List[object]]::new()
    $boundarySamples = [System.Collections.Generic.List[object]]::new()
    $duringCapped = $false
    $afterProbeSample = $null
    $observerSchemaOk = $true
    $pidAmbiguous = $false
    $pidReused = $false
    $pidsCapped = $false
    $runProcHandle = $null
    $driverReadLock = $null
    $curTrackedMap = $TrackedPidMap
    $curActivePids = $ActivePids

    try {
        # Phase 2 uses the invocation's write-new composite. Deny write/delete sharing
        # before the last hash and keep the handle through CLI exit and re-verification.
        try {
            if ($PhaseTag -ceq 'phase2') {
                $driverReadLock = [System.IO.File]::Open($DriverInfo.full_path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            }
            $null = Assert-FileSafeSingleLink -FilePath $DriverInfo.full_path -ErrorCode 'DRIVER_TAMPERED_MID_RUN'
            if ($PhaseTag -ceq 'phase2') {
                (Get-Item -LiteralPath $DriverInfo.full_path).IsReadOnly = $true
            }
            Assert-WrittenFileSha256 -FilePath $DriverInfo.full_path -ExpectedSha256 $DriverInfo.sha256
        } catch {
            $stageCaseError = 'DRIVER_TAMPERED_MID_RUN'
        }

        if ($null -eq $stageCaseError -and $PhaseTag -ceq 'phase2') {
            $PreconditionSample = & $RunObsBlock 'after_open' $curActivePids $ObserverTimeoutMs $PhaseTag
            $sampleComplete = Test-GuardedCompleteObserverSample -Sample $PreconditionSample -ExpectedStage 'after_open'
            $PreconditionCheck = Test-GuardedPreconditionSample -Sample $PreconditionSample
            if ($Mode -ceq 'precondition' -and ((-not $sampleComplete) -or (-not $PreconditionCheck.passed))) {
                $stageCaseError = 'PHASE2_PRECONDITION_FAILED'
            } elseif (-not $sampleComplete) {
                $stageCaseError = 'PHASE2_OBSERVER_SCHEMA_INVALID'
            }
        }

        if ($null -eq $stageCaseError) {
            $stageDriverAttempted = $true
            $runCodeCmdArgs = $RunCodeArgv[1..($RunCodeArgv.Count - 1)]
            $driverDeadline = [datetime]::UtcNow.AddSeconds($DriverTimeoutSec)
            $timedOut = $false
            $driverRawOut = ''

            if ($null -ne $InjectedStartRunCodeProcess -or $null -eq $InjectedCliRunner) {
                $runProcHandle = if ($null -ne $InjectedStartRunCodeProcess) {
                    & $InjectedStartRunCodeProcess $runCodeCmdArgs $RepoRoot
                } else {
                    Start-BoundedChildProcess -ExePath $NpxExe -ArgList $runCodeCmdArgs -WorkDir $RepoRoot
                }
                $procObj = $runProcHandle.Process

                while (-not $procObj.HasExited) {
                    $remMs = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
                    if ($remMs -le 0) {
                        $timedOut = $true
                        break
                    }
                    $waitMs = [Math]::Min($SampleIntervalMs, $remMs)
                    [void]$procObj.WaitForExit($waitMs)
                    if ($procObj.HasExited) { break }

                    $remAfterWait = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
                    if ($remAfterWait -le 0) {
                        $timedOut = $true
                        break
                    }

                    $snapBudget = [Math]::Min($ProcessQueryTimeoutMs, $remAfterWait)
                    $snapLoop = & $GetProcsBlock $false $snapBudget
                    if (-not $snapLoop.Ok) {
                        $stageCaseError = $snapLoop.Error
                        break
                    }
                    if ($procObj.HasExited) { break }

                    $trackUpdate = Update-TrackedFirefoxPids `
                        -TrackedPidMap $curTrackedMap `
                        -CurrentProcesses $snapLoop.Processes `
                        -OpenStartedUtc $OpenStartedUtc `
                        -ExpectedCacheRoot $ExpectedCacheRoot `
                        -BeforeProcesses $BeforeProcs `
                        -OwnedLauncherMap $OwnedLauncherMap `
                        -SessionName $SessionName `
                        -RunConfigRelPath $CfgRelForward
                    $curTrackedMap = $trackUpdate.updated_pid_map
                    if ($trackUpdate.reused_detected) {
                        $pidReused = $true
                    }
                    if ($trackUpdate.ambiguous_detected) {
                        $pidAmbiguous = $true
                        $stageCaseError = 'AMBIGUOUS_FIREFOX_ROOT'
                        break
                    }
                    if ($trackUpdate.pids_capped) {
                        $pidsCapped = $true
                        $stageCaseError = 'PID_TREE_CAPPED'
                        break
                    }
                    if ($trackUpdate.active_pids.Count -gt 0) {
                        $curActivePids = $trackUpdate.active_pids
                    } else {
                        $curActivePids = @()
                        $stageCaseError = 'TARGET_PID_LOST'
                        break
                    }

                    $remBeforeObs = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
                    if ($remBeforeObs -le 0) {
                        $timedOut = $true
                        break
                    }
                    if ($procObj.HasExited) { break }

                    if ($duringSamples.Count -lt $MaxSamples) {
                        $obsBudget = [Math]::Min($ObserverTimeoutMs, $remBeforeObs)
                        $obsStartedUtc = [datetime]::UtcNow
                        $sample = & $RunObsBlock 'during_probe' $trackUpdate.active_pids $obsBudget $PhaseTag
                        $obsFinishedUtc = [datetime]::UtcNow

                        $isPostExitOrBoundary = $false
                        $cliExitUtc = $null
                        if ($procObj.HasExited) {
                            try {
                                $cliExitUtc = $procObj.ExitTime.ToUniversalTime()
                                if ($obsFinishedUtc -ge $cliExitUtc) {
                                    $isPostExitOrBoundary = $true
                                }
                            } catch {
                                $isPostExitOrBoundary = $true
                            }
                        }

                        if ($isPostExitOrBoundary) {
                            if ($boundarySamples.Count -lt 20) {
                                [void]$boundarySamples.Add([ordered]@{
                                    excluded_reason       = 'FINISHED_AT_OR_AFTER_CLI_EXIT'
                                    started_utc           = $obsStartedUtc.ToString('o')
                                    finished_utc          = $obsFinishedUtc.ToString('o')
                                    cli_exit_utc          = if ($null -ne $cliExitUtc) { $cliExitUtc.ToString('o') } else { $null }
                                    started_before_exit   = if ($null -ne $cliExitUtc) { $obsStartedUtc -lt $cliExitUtc } else { $true }
                                    capture_time_verified = $false
                                    sample                = $sample
                                })
                            }
                            break
                        }

                        [void]$duringSamples.Add($sample)
                    } else {
                        $duringCapped = $true
                    }
                }

                if ((-not $timedOut) -and ($null -eq $stageCaseError)) {
                    $deadlineExceeded = $false
                    if (-not $procObj.HasExited) {
                        $deadlineExceeded = $true
                    } else {
                        try {
                            $finalCliExitUtc = $procObj.ExitTime.ToUniversalTime()
                            if ($finalCliExitUtc -gt $driverDeadline) {
                                $deadlineExceeded = $true
                            }
                        } catch {
                            $deadlineExceeded = $true
                        }
                    }
                    if ($deadlineExceeded) {
                        $timedOut = $true
                    }
                }

                if ($timedOut -or ($null -ne $stageCaseError)) {
                    if ($timedOut) {
                        $stageCaseError = 'RUN_CODE_TIMEOUT'
                    }
                    $doneProc = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $true
                    $CleanupTrack.RunCodeKillAttempted = $CleanupTrack.RunCodeKillAttempted -or $doneProc.KillAttempted
                    $CleanupTrack.RunCodeRootExitVerified = $doneProc.RootExitVerified
                    $runProcHandle = $null
                    if (-not $doneProc.CleanupOk) {
                        $stageCleanupOk = $false
                        $stageCleanupError = 'RUN_CODE_CHILD_EXIT_FAILED'
                    }
                    $driverRawOut = [string]$doneProc.Output
                    $abortedOutcome = if ($timedOut) { 'TIMEOUT' } else { 'ABORTED' }
                    $driverError = if ($timedOut) { 'DRIVER_TIMEOUT' } else { 'DRIVER_ABORTED' }
                    $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome $abortedOutcome
                    $logWrite = Write-GuardedNormalizedDriverLog `
                        -LogFilePath $DriverLogFullPath `
                        -RawOutput $driverRawOut `
                        -TimedOut $timedOut `
                        -Aborted (-not $timedOut) `
                        -ExitCode $runCodeExit `
                        -DriverOk $false `
                        -DriverError $driverError `
                        -DriverResult $driverResult
                    $driverLogSha256 = $logWrite.log_sha256
                    $driverRawSha256 = $logWrite.raw_output_sha256
                } else {
                    $doneProc = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $false
                    $runProcHandle = $null
                    $runCodeExit = $doneProc.ExitCode
                    $driverRawOut = [string]$doneProc.Output
                }
            } else {
                $cliRes = & $InjectedCliRunner 'run-code' $runCodeCmdArgs $RepoRoot ($DriverTimeoutSec * 1000) $SessionName $TrackLauncherBlock
                $runCodeExit = [int]$cliRes.ExitCode
                $driverRawOut = [string]$cliRes.Output
                if ($cliRes.TimedOut) {
                    $timedOut = $true
                    $stageCaseError = 'RUN_CODE_TIMEOUT'
                    $driverError = 'DRIVER_TIMEOUT'
                    $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome 'TIMEOUT'
                    $logWrite = Write-GuardedNormalizedDriverLog `
                        -LogFilePath $DriverLogFullPath `
                        -RawOutput $driverRawOut `
                        -TimedOut $true `
                        -Aborted $false `
                        -ExitCode $runCodeExit `
                        -DriverOk $false `
                        -DriverError $driverError `
                        -DriverResult $driverResult
                    $driverLogSha256 = $logWrite.log_sha256
                    $driverRawSha256 = $logWrite.raw_output_sha256
                }
            }

            if ($PhaseTag -ceq 'phase2' -and $null -eq $stageCaseError) {
                try {
                    Assert-WrittenFileSha256 -FilePath $DriverInfo.full_path -ExpectedSha256 $DriverInfo.sha256
                } catch {
                    $stageCaseError = 'DRIVER_TAMPERED_MID_RUN'
                }
            }

            if ((-not $timedOut) -and ($null -eq $stageCaseError)) {
                $outcome = Test-GuardedDriverOutcome -ExitCode $runCodeExit -RawOutput $driverRawOut
                $driverOk = [bool]$outcome.driver_ok
                $driverError = $outcome.driver_error
                $driverResult = $outcome.driver_result
                $conv = ConvertFrom-GuardedRunCodeOutput -RawOutput $driverRawOut
                if ($driverOk) {
                    $parsedObject = $conv.parsed_object
                } elseif ($conv.parse_ok -and ($conv.result_kind -ceq 'json_object')) {
                    $parsedFailObject = $conv.parsed_object
                }

                $logWrite = Write-GuardedNormalizedDriverLog `
                    -LogFilePath $DriverLogFullPath `
                    -RawOutput $driverRawOut `
                    -TimedOut $false `
                    -Aborted $false `
                    -ExitCode $runCodeExit `
                    -DriverOk $driverOk `
                    -DriverError $driverError `
                    -DriverResult $driverResult
                $driverLogSha256 = $logWrite.log_sha256
                $driverRawSha256 = $logWrite.raw_output_sha256

                if ($pidReused) {
                    $stageCaseError = 'FIREFOX_PID_REUSED_OR_LOST'
                }
            }

            $afterSnap = & $GetProcsBlock $false $ProcessQueryTimeoutMs
            if (-not $afterSnap.Ok) {
                $afterProbeSample = [ordered]@{ ok = $false; error = $afterSnap.Error; data_complete = $false; incomplete_reasons = @($afterSnap.Error); stage = 'after_probe' }
                if ($null -eq $stageCaseError) { $stageCaseError = $afterSnap.Error }
            } else {
                $afterUpdate = Update-TrackedFirefoxPids `
                    -TrackedPidMap $curTrackedMap `
                    -CurrentProcesses $afterSnap.Processes `
                    -OpenStartedUtc $OpenStartedUtc `
                    -ExpectedCacheRoot $ExpectedCacheRoot `
                    -BeforeProcesses $BeforeProcs `
                    -OwnedLauncherMap $OwnedLauncherMap `
                    -SessionName $SessionName `
                    -RunConfigRelPath $CfgRelForward
                $curTrackedMap = $afterUpdate.updated_pid_map
                $curActivePids = $afterUpdate.active_pids
                if ($afterUpdate.reused_detected) {
                    $pidReused = $true
                    if ($null -eq $stageCaseError) { $stageCaseError = 'FIREFOX_PID_REUSED_OR_LOST' }
                }
                if ($afterUpdate.ambiguous_detected) {
                    $pidAmbiguous = $true
                    if ($null -eq $stageCaseError) { $stageCaseError = 'AMBIGUOUS_FIREFOX_ROOT' }
                }
                if ($afterUpdate.pids_capped) {
                    $pidsCapped = $true
                    if ($null -eq $stageCaseError) { $stageCaseError = 'PID_TREE_CAPPED' }
                }
                $afterProbeSample = if ($afterUpdate.active_pids.Count -gt 0) {
                    & $RunObsBlock 'after_probe' $afterUpdate.active_pids $ObserverTimeoutMs $PhaseTag
                } else {
                    if ($null -eq $stageCaseError) { $stageCaseError = 'TARGET_PID_LOST' }
                    [ordered]@{ ok = $false; error = 'TARGET_PID_LOST'; data_complete = $false; incomplete_reasons = @('TARGET_PID_LOST'); stage = 'after_probe' }
                }
            }
        }
    } catch {
        if (-not $stageCaseError) {
            $stageCaseError = 'UNEXPECTED_RUNNER_ERROR'
        }
    } finally {
        if ($null -ne $runProcHandle) {
            try {
                $leftoverDone = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $true
                $CleanupTrack.RunCodeKillAttempted = $CleanupTrack.RunCodeKillAttempted -or $leftoverDone.KillAttempted
                $CleanupTrack.RunCodeRootExitVerified = $leftoverDone.RootExitVerified
                if ($null -eq $driverLogSha256) {
                    $leftoverRaw = [string]$leftoverDone.Output
                    if ($null -eq $driverResult) {
                        $driverError = 'DRIVER_ABORTED'
                        $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome 'ABORTED'
                    }
                    $logWrite = Write-GuardedNormalizedDriverLog `
                        -LogFilePath $DriverLogFullPath `
                        -RawOutput $leftoverRaw `
                        -TimedOut $false `
                        -Aborted $true `
                        -ExitCode $leftoverDone.ExitCode `
                        -DriverOk $false `
                        -DriverError $driverError `
                        -DriverResult $driverResult
                    $driverLogSha256 = $logWrite.log_sha256
                    $driverRawSha256 = $logWrite.raw_output_sha256
                }
                if (-not $leftoverDone.CleanupOk) {
                    $stageCleanupOk = $false
                    $stageCleanupError = 'RUN_CODE_CHILD_EXIT_FAILED'
                }
            } catch {
                $stageCleanupOk = $false
                $stageCleanupError = 'RUN_CODE_CLEANUP_EXCEPTION'
            }
        }
        if ($null -ne $driverReadLock) { $driverReadLock.Dispose() }
    }

    $obsRollup = Build-ObserverRollup `
        -AfterOpenSample $PreconditionSample `
        -DuringSamples $duringSamples.ToArray() `
        -AfterProbeSample $afterProbeSample `
        -IntervalMs $SampleIntervalMs `
        -MaxSamplesCap $MaxSamples `
        -MaxWindowsCap $MaxWindows `
        -Capped $duringCapped

    $invalidReasons = [System.Collections.Generic.List[string]]::new()
    $runInvalidOccluded = $false

    if (($null -ne $PreconditionSample) -and (-not (Test-GuardedCompleteObserverSample -Sample $PreconditionSample -ExpectedStage 'after_open'))) {
        $observerSchemaOk = $false
    }
    foreach ($ds in $duringSamples) {
        if (-not (Test-GuardedCompleteObserverSample -Sample $ds -ExpectedStage 'during_probe')) {
            $observerSchemaOk = $false
            break
        }
    }
    foreach ($bs in $boundarySamples) {
        if ($bs.capture_time_verified -ne $true) {
            $bSample = $bs.sample
            if (-not (Test-GuardedCompleteObserverSample -Sample $bSample -ExpectedStage 'during_probe')) {
                $observerSchemaOk = $false
                if ($null -eq $stageCaseError) { $stageCaseError = 'BOUNDARY_OBSERVER_DATA_INCOMPLETE' }
                continue
            }
            if ($Mode -ceq 'precondition') {
                $bts = $bSample['target_summary']
                if ($bts['any_occluder'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_OCCLUDED') }
                if ((-not $bts['foreground_in_target_tree']) -or ($bSample['foreground_is_null'] -eq $true)) { [void]$invalidReasons.Add('BOUNDARY_RUN_FOREGROUND_LOST') }
                if ($bts['any_dwm_cloaked'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_CLOAKED') }
                if ($bts['any_iconic'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_MINIMIZED') }
                if (($bts['any_zero_visible_hwnd'] -eq $true) -or ([int64]$bts['effectively_shown_hwnd_count'] -lt 1) -or ([int64]$bts['hwnd_count'] -lt 1)) { [void]$invalidReasons.Add('BOUNDARY_RUN_NO_VISIBLE_WINDOW') }
                if ($bSample['input_desktop_accessible'] -isnot [bool]) {
                    [void]$invalidReasons.Add('BOUNDARY_RUN_DESKTOP_LOCK_UNKNOWN')
                } elseif ($bSample['input_desktop_accessible'] -ne $true -or ($bSample['screen_locked_suspected'] -eq $true)) {
                    [void]$invalidReasons.Add('BOUNDARY_RUN_DESKTOP_LOCKED')
                }
            }
        }
    }
    if (($null -ne $afterProbeSample) -and (-not (Test-GuardedCompleteObserverSample -Sample $afterProbeSample -ExpectedStage 'after_probe'))) {
        $observerSchemaOk = $false
    }

    if ($Mode -ceq 'precondition') {
        if ($obsRollup.any_occluder_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_OCCLUDED')
        }
        if ($obsRollup.any_foreground_false_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_FOREGROUND_LOST')
        }
        if ($obsRollup.any_dwm_cloaked_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_CLOAKED')
        }
        if ($obsRollup.any_iconic_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_MINIMIZED')
        }
        if ($obsRollup.any_zero_visible_hwnd_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_NO_VISIBLE_WINDOW')
        }
        $duringLockSeen = $false
        $duringLockUnknownSeen = $false
        $duringFgNullSeen = $false
        foreach ($ds in $duringSamples) {
            if ($null -eq $ds -or ($ds -isnot [System.Collections.IDictionary])) { continue }
            if ($ds['foreground_is_null'] -eq $true) { $duringFgNullSeen = $true }
            if ($ds['input_desktop_accessible'] -isnot [bool]) {
                $duringLockUnknownSeen = $true
            } elseif ($ds['input_desktop_accessible'] -ne $true -or ($ds['screen_locked_suspected'] -eq $true)) {
                $duringLockSeen = $true
            }
        }
        if ($duringFgNullSeen) { [void]$invalidReasons.Add('DURING_RUN_FOREGROUND_LOST') }
        if ($duringLockSeen) { [void]$invalidReasons.Add('DURING_RUN_DESKTOP_LOCKED') }
        if ($duringLockUnknownSeen) { [void]$invalidReasons.Add('DURING_RUN_DESKTOP_LOCK_UNKNOWN') }

        if ($invalidReasons.Count -gt 0) {
            $runInvalidOccluded = $true
        }
    }

    $duringRequiredOk = if ($stageDriverAttempted) { ($duringSamples.Count -ge 1) -and (-not $duringCapped) } else { $true }
    if ($stageDriverAttempted -and (-not $duringRequiredOk) -and ($null -eq $stageCaseError)) {
        $stageCaseError = if ($duringCapped) { 'DURING_RUN_SAMPLES_CAPPED' } else { 'MISSING_DURING_RUN_SAMPLES' }
    }
    if ((-not $observerSchemaOk) -and ($null -eq $stageCaseError)) {
        $stageCaseError = 'OBSERVER_SCHEMA_INVALID'
    }

    $stageCollectionOk = ($null -eq $stageCaseError) -and
        $stageDriverAttempted -and
        ($null -ne $runCodeExit) -and
        $stageCleanupOk -and
        ($curActivePids.Count -gt 0) -and
        (-not $pidAmbiguous) -and
        (-not $pidReused) -and
        (-not $pidsCapped) -and
        $duringRequiredOk -and
        $observerSchemaOk -and
        ($obsRollup.observer_error_count -eq 0) -and
        ($obsRollup.incomplete_sample_count -eq 0)

    $stageVerdict = if ($stageCaseError -ceq 'PHASE2_PRECONDITION_FAILED') {
        'PRECONDITION_FAILED'
    } elseif ($runInvalidOccluded) {
        'RUN_INVALID_OCCLUDED'
    } elseif (-not $stageCollectionOk) {
        'ERROR'
    } elseif (-not $driverOk) {
        'FAIL'
    } else {
        'PASS'
    }

    $phaseReceipt = [ordered]@{
        phase                    = $PhaseName
        attempted                = $stageDriverAttempted
        verdict                  = $stageVerdict
        driver_path              = $DriverInfo.rel_forward
        driver_sha256            = $DriverInfo.sha256
        run_code_argv            = $RunCodeArgv
        run_code_exit            = $runCodeExit
        driver_ok                = $driverOk
        driver_error             = $driverError
        driver_result            = $driverResult
        driver_log_path          = if ($null -ne $driverLogSha256) { $DriverLogRelForward } else { $null }
        driver_log_sha256        = $driverLogSha256
        driver_raw_output_sha256 = $driverRawSha256
        collection_ok            = $stageCollectionOk
        run_invalid_occluded     = $runInvalidOccluded
        invalid_reasons          = [string[]]$invalidReasons.ToArray()
        case_error               = $stageCaseError
        precondition             = [ordered]@{
            enforced = ($Mode -ceq 'precondition')
            checked  = ($null -ne $PreconditionCheck)
            passed   = if ($null -ne $PreconditionCheck) { [bool]$PreconditionCheck.passed } else { $false }
            reasons  = if ($null -ne $PreconditionCheck) { [string[]]$PreconditionCheck.reasons } else { @() }
        }
        observer_summary         = $obsRollup
        observer_samples         = [ordered]@{
            precondition                  = $PreconditionSample
            during_run_count              = $duringSamples.Count
            during_run_capped             = $duringCapped
            during_run                    = [object[]]$duringSamples.ToArray()
            after_run                     = $afterProbeSample
            boundary_or_post_exit_samples = [object[]]$boundarySamples.ToArray()
        }
    }

    return [ordered]@{
        stage_verdict           = $stageVerdict
        collection_ok           = $stageCollectionOk
        run_invalid_occluded    = $runInvalidOccluded
        invalid_reasons         = [string[]]$invalidReasons.ToArray()
        case_error              = $stageCaseError
        cleanup_ok              = $stageCleanupOk
        cleanup_error           = $stageCleanupError
        pid_ambiguous           = $pidAmbiguous
        pid_reused              = $pidReused
        pids_capped             = $pidsCapped
        updated_tracked_pid_map = $curTrackedMap
        active_pids             = [int[]]$curActivePids
        parsed_object           = $parsedObject
        parsed_fail_object      = $parsedFailObject
        phase_receipt           = $phaseReceipt
    }
}

function New-UnrunPhaseReceipt {
    param(
        [string]$PhaseName,
        [string]$DriverRelForward,
        [string]$DriverSha256,
        [string[]]$RunCodeArgv,
        [string]$Mode,
        $PreconditionSample = $null,
        $PreconditionCheck = $null,
        [string]$Verdict = 'NOT_RUN',
        $CaseError = $null
    )
    return [ordered]@{
        phase                    = $PhaseName
        attempted                = $false
        verdict                  = $Verdict
        driver_path              = $DriverRelForward
        driver_sha256            = $DriverSha256
        run_code_argv            = $RunCodeArgv
        run_code_exit            = $null
        driver_ok                = $false
        driver_error             = $null
        driver_result            = $null
        driver_log_path          = $null
        driver_log_sha256        = $null
        driver_raw_output_sha256 = $null
        collection_ok            = $false
        run_invalid_occluded     = $false
        invalid_reasons          = @()
        case_error               = $CaseError
        precondition             = [ordered]@{
            enforced = ($Mode -ceq 'precondition')
            checked  = ($null -ne $PreconditionCheck)
            passed   = if ($null -ne $PreconditionCheck) { [bool]$PreconditionCheck.passed } else { $false }
            reasons  = if ($null -ne $PreconditionCheck) { [string[]]$PreconditionCheck.reasons } else { @() }
        }
        observer_summary         = $null
        observer_samples         = [ordered]@{
            precondition                  = $PreconditionSample
            during_run_count              = 0
            during_run_capped             = $false
            during_run                    = @()
            after_run                     = $null
            boundary_or_post_exit_samples = @()
        }
    }
}

function New-UnrunGateReceipt {
    param(
        [string]$Action,
        [string[]]$GateArgv
    )
    return [ordered]@{
        action            = $Action
        attempted         = $false
        gate_argv         = $GateArgv
        resolution_root  = 'repo_root'
        gate_work_dir     = $null
        exit_code         = $null
        timed_out         = $false
        cleanup_ok        = $true
        gate_ok           = $false
        gate_error        = $null
        raw_output_sha256 = $null
        gate_log_path     = $null
        gate_log_sha256   = $null
        stdout_normalized = $null
    }
}

function Invoke-GuardedTwoPhaseRun {
    param(
        [string]$RepoRoot,
        [string]$FixtureLabel,
        [string]$Mode,
        [string]$Label,
        [string]$OutDir,
        [int]$SampleIntervalMs,
        [int]$MaxSamples,
        [int]$MaxWindows,
        [int]$OpenTimeoutSec,
        [int]$DriverTimeoutSec,
        [int]$GateTimeoutSec,
        [int]$CloseTimeoutSec,
        [int]$ObserverTimeoutMs,
        [int]$ProcessQueryTimeoutMs = 5000,
        [bool]$DryRun = $false,
        [scriptblock]$InjectedCliRunner = $null,
        [scriptblock]$InjectedStartRunCodeProcess = $null,
        [scriptblock]$InjectedProcessSnapshot = $null,
        [object]$InjectedSnapshotState = $null,
        [scriptblock]$InjectedObserverRunner = $null,
        [scriptblock]$InjectedGateRunner = $null,
        [scriptblock]$InjectedStartGateProcess = $null
    )

    if (-not (Test-FixtureLabel -FixtureLabel $FixtureLabel)) {
        Fail-Guard 'GUARD_INVALID_FIXTURE_LABEL' '-FixtureLabel must match firefox(-r[123])?'
    }
    if (-not (Test-GuardedLabel -Label $Label)) {
        Fail-Guard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40}'
    }

    $modeSpec = Get-GuardedModeConfigSpec -Mode $Mode

    $invocationId = ([guid]::NewGuid().ToString('N')).Substring(0, 12)
    $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $DryRun
    $runSubDirRel = $outInfo.run_sub_dir_rel_forward
    $runSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($runSubDirRel.Replace('/', '\'))))

    $fixedObserverRel = 'scripts/bh07_browser/firefox_native_window_observer.ps1'
    $resolvedObserverPath = Resolve-GuardedNonReparseLeafFile -RepoRoot $RepoRoot -RelPath $fixedObserverRel -ErrorCode 'GUARD_MISSING_OBSERVER' -LabelForError 'fixed observer script'

    $fixedFixtureRel = 'docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py'
    $resolvedFixturePath = Resolve-GuardedNonReparseLeafFile -RepoRoot $RepoRoot -RelPath $fixedFixtureRel -ErrorCode 'GUARD_MISSING_FIXTURE_SCRIPT' -LabelForError 'fixed lifecycle_fixture.py'

    $fixedTemplateRel = 'scripts/bh07_browser/web_lifecycle_scenario.js'
    $resolvedTemplatePath = Resolve-GuardedNonReparseLeafFile -RepoRoot $RepoRoot -RelPath $fixedTemplateRel -ErrorCode 'GUARD_MISSING_SCENARIO_TEMPLATE' -LabelForError 'fixed web_lifecycle_scenario.js'
    $tplBytesPinned = [System.IO.File]::ReadAllBytes($resolvedTemplatePath)

    $lcDir = Test-BuildHandoffTargetSafe -RepoRoot $RepoRoot -FixtureLabel $FixtureLabel -RequireCleanPhaseOutputs

    $phase1DriverRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-prepare.js"
    $phase1DriverInfo = Resolve-GuardedDriverFile -RepoRoot $RepoRoot -DriverPath $phase1DriverRelForward
    $null = Assert-FileSafeSingleLink -FilePath $phase1DriverInfo.full_path -ExpectedDirFull $lcDir -ErrorCode 'GUARD_INVALID_DRIVER'

    $prepareLogRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-prepare.log"
    $offlineDbRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-offline-db.json"
    $phase2RetryRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-retry.js"
    $retryLogRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-retry.log"
    $completedDbRelForward = ".build/web-lifecycle-20261113/$FixtureLabel-completed-db.json"

    $prepareLogFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-prepare.log"))
    $offlineDbFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-offline-db.json"))
    $retryDriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-retry.js"))
    $retryLogFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-retry.log"))
    $completedDbFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-completed-db.json"))
    $ownershipFullPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir "$FixtureLabel-ownership.json"))

    $modeTag = if ($Mode -ceq 'pref_off') { 'poff' } else { 'prec' }
    $sessionName = "bh07-ff2p-$invocationId-$modeTag"
    $runId = "run-$Label-$invocationId"
    $cfgRelForward = "$runSubDirRel/$runId-config.json"
    $receiptRelForward = "$runSubDirRel/guarded-receipt.json"
    $openLogRelForward = "$runSubDirRel/$runId-open.log"
    $p1DriverLogRelForward = "$runSubDirRel/$runId-phase1-driver.log"
    $compositeDriverRelForward = "$runSubDirRel/$runId-phase2-composite.js"
    $p2DriverLogRelForward = "$runSubDirRel/$runId-phase2-driver.log"
    $offGateLogRelForward = "$runSubDirRel/$runId-gate-offline.log"
    $compGateLogRelForward = "$runSubDirRel/$runId-gate-completed.log"
    $closeLogRelForward = "$runSubDirRel/$runId-close.log"
    $gateWorkDirRelForward = "$runSubDirRel/$runId-gate-ws"

    $openArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'open', 'about:blank', '--browser=firefox', '--headed', "--config=$cfgRelForward")
    $p1RunCodeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$($phase1DriverInfo.rel_forward)")
    $p2RunCodeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$compositeDriverRelForward")
    $closeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'close')
    $offlineGateArgv = @('python', '-I', $fixedFixtureRel, 'offline', $FixtureLabel)
    $completedGateArgv = @('python', '-I', $fixedFixtureRel, 'completed', $FixtureLabel)

    if ($DryRun) {
        $dryPlan = [ordered]@{
            schema_version               = 1
            mode_type                    = 'two_phase'
            dry_run                      = $true
            ok                           = $true
            error                        = $null
            invocation_id                = $invocationId
            fixture_label                = $FixtureLabel
            label                        = $Label
            mode                         = $Mode
            declared_deviation           = $modeSpec.declared_deviation
            session                      = $sessionName
            planned_same_session         = $true
            out_dir                      = $outInfo.out_dir_rel_forward
            run_sub_dir                  = $runSubDirRel
            resolution_root              = 'repo_root'
            gate_work_dir                = $gateWorkDirRelForward
            receipt_path                 = $receiptRelForward
            phase1_driver_path           = $phase1DriverInfo.rel_forward
            phase1_driver_sha256         = $phase1DriverInfo.sha256
            phase2_composite_driver_path = $compositeDriverRelForward
            phase2_driver_path           = $phase2RetryRelForward
            prepare_log_path             = $prepareLogRelForward
            retry_log_path               = $retryLogRelForward
            config                       = $modeSpec.config_obj
            config_path                  = $cfgRelForward
            config_sha256                = $modeSpec.config_sha256
            observer_path                = $fixedObserverRel
            fixture_script_path          = $fixedFixtureRel
            scenario_template_path       = $fixedTemplateRel
            open_argv                    = $openArgv
            phase1_run_code_argv         = $p1RunCodeArgv
            offline_gate_argv            = $offlineGateArgv
            phase2_run_code_argv         = $p2RunCodeArgv
            completed_gate_argv          = $completedGateArgv
            close_argv                   = $closeArgv
            timeouts                     = [ordered]@{
                sample_interval_ms       = $SampleIntervalMs
                max_samples              = $MaxSamples
                max_windows              = $MaxWindows
                open_timeout_sec         = $OpenTimeoutSec
                driver_timeout_sec       = $DriverTimeoutSec
                gate_timeout_sec         = $GateTimeoutSec
                close_timeout_sec        = $CloseTimeoutSec
                observer_timeout_ms      = $ObserverTimeoutMs
                process_query_timeout_ms = $ProcessQueryTimeoutMs
            }
        }
        return [pscustomobject]@{
            ExitCode = 0
            Receipt  = $dryPlan
        }
    }

    $npxExe = 'npx.cmd'
    if ($null -eq $InjectedCliRunner) {
        $npxCmdInfo = Get-Command 'npx.cmd' -ErrorAction SilentlyContinue
        if ($null -eq $npxCmdInfo) {
            Fail-Guard 'GUARD_NPX_MISSING' 'npx.cmd not found on PATH'
        }
        $npxExe = $npxCmdInfo.Source
    }

    $pythonExe = 'python'
    if ($null -eq $InjectedGateRunner -and $null -eq $InjectedStartGateProcess) {
        $pyCmdInfo = Get-Command 'python' -ErrorAction SilentlyContinue
        if ($null -eq $pyCmdInfo) {
            Fail-Guard 'GUARD_PYTHON_MISSING' 'python not found on PATH'
        }
        $pythonExe = $pyCmdInfo.Source
    }

    $lockPath = [System.IO.Path]::GetFullPath((Join-Path $lcDir ".$FixtureLabel.twophase.lock"))
    if (Test-Path -LiteralPath $lockPath) {
        Fail-Guard 'GUARD_CONCURRENT_FIXTURE_LOCK' "fixture lock already active for $FixtureLabel"
    }
    $lockStream = $null
    try {
        $lockStream = [System.IO.FileStream]::new(
            $lockPath,
            [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None,
            4096,
            [System.IO.FileOptions]::DeleteOnClose
        )
    } catch {
        Fail-Guard 'GUARD_CONCURRENT_FIXTURE_LOCK' "unable to acquire exclusive lock for $FixtureLabel"
    }

    $cfgFullPath = Join-Path $RepoRoot ($cfgRelForward.Replace('/', '\'))
    Write-Utf8NoBomSafe -FilePath $cfgFullPath -Content $modeSpec.config_json
    Assert-WrittenFileSha256 -FilePath $cfgFullPath -ExpectedSha256 $modeSpec.config_sha256
    if (-not (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgFullPath)) -Mode $Mode)) {
        if ($null -ne $lockStream) { $lockStream.Dispose(); $lockStream = $null }
        Fail-Guard 'GUARD_INVALID_CONFIG' 'written guarded config failed strict schema validation'
    }

    $openLogFullPath = Join-Path $RepoRoot ($openLogRelForward.Replace('/', '\'))
    $p1DriverLogFullPath = Join-Path $RepoRoot ($p1DriverLogRelForward.Replace('/', '\'))
    $compositeDriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($compositeDriverRelForward.Replace('/', '\'))))
    $p2DriverLogFullPath = Join-Path $RepoRoot ($p2DriverLogRelForward.Replace('/', '\'))
    $offGateLogFullPath = Join-Path $RepoRoot ($offGateLogRelForward.Replace('/', '\'))
    $compGateLogFullPath = Join-Path $RepoRoot ($compGateLogRelForward.Replace('/', '\'))
    $closeLogFullPath = Join-Path $RepoRoot ($closeLogRelForward.Replace('/', '\'))
    $receiptFullPath = Join-Path $RepoRoot ($receiptRelForward.Replace('/', '\'))
    $gateWorkDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($gateWorkDirRelForward.Replace('/', '\'))))

    $expectedCacheRoot = Get-ExpectedPlaywrightCacheRoot
    $startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $openExit = $null
    $closeExit = $null
    $caseError = $null
    $cleanupOk = $true
    $cleanupError = $null
    $sessionAttempted = $false
    $targetRootPids = @()
    $targetPids = @()
    $pidAmbiguous = $false
    $pidReused = $false
    $pidsCapped = $false

    $phase1PreconditionFailed = $false
    $phase2PreconditionFailed = $false
    $phase1FailedVerdict = $null
    $phase2FailedVerdict = $null
    $gateFailedVerdict = $null

    $prepareLogWritten = $false
    $prepareLogSha256 = $null
    $retryLogWritten = $false
    $retryLogSha256 = $null
    $phase2TemplateVerified = $false
    $phase2DriverShaAfterGate = $null
    $phase2DriverShaPreRun = $null
    $phase2CompositeDriverSha256 = $null
    $phase1SessionIdSha12 = $null
    $phase1RequestIdSha12 = $null
    $phase1PayloadSha12 = $null
    $documentTimeOriginSame = $false

    $phase1ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'prepare_offline' -DriverRelForward $phase1DriverInfo.rel_forward -DriverSha256 $phase1DriverInfo.sha256 -RunCodeArgv $p1RunCodeArgv -Mode $Mode
    $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $compositeDriverRelForward -DriverSha256 $null -RunCodeArgv $p2RunCodeArgv -Mode $Mode
    $offlineGateBlock = New-UnrunGateReceipt -Action 'offline' -GateArgv $offlineGateArgv
    $completedGateBlock = New-UnrunGateReceipt -Action 'completed' -GateArgv $completedGateArgv

    $cleanupTrack = @{
        CimTimeoutCount         = 0
        CimUnverifiedStopCount  = 0
        RunCodeKillAttempted    = $false
        RunCodeRootExitVerified = $null
    }

    $getProcs = {
        param([bool]$DuringOpen = $false, [int]$BudgetMs = $ProcessQueryTimeoutMs)
        $snapOut = Invoke-ProcessSnapshotBounded -SnapshotBlock $InjectedProcessSnapshot -SnapshotState $InjectedSnapshotState -TimeoutMs $BudgetMs -DuringOpen $DuringOpen
        if ($snapOut.TimedOut) {
            $cleanupTrack.CimTimeoutCount++
            if (-not $snapOut.StopSignalCompleted) {
                $cleanupTrack.CimUnverifiedStopCount++
            }
        }
        return $snapOut
    }
    $runObs = {
        param($StageName, $Pids, $TimeoutMs, $PhaseTag = 'phase1')
        if ($null -ne $InjectedObserverRunner) {
            return (& $InjectedObserverRunner $StageName $Pids $MaxWindows $TimeoutMs $PhaseTag)
        }
        return (Invoke-ObserverSampleBounded -ObsScriptPath $resolvedObserverPath -StageName $StageName -TargetPidInts $Pids -MaxWinInt $MaxWindows -TimeoutMs $TimeoutMs -WorkDir $RepoRoot)
    }

    try {
        $beforeSnap = & $getProcs $false $ProcessQueryTimeoutMs
        if (-not $beforeSnap.Ok) {
            $caseError = $beforeSnap.Error
            throw "GUARDED_ABORT:$caseError"
        }
        $beforeProcs = $beforeSnap.Processes
        $openStartedUtc = [datetime]::UtcNow
        $ownedLauncherMap = @{}
        $trackLauncher = {
            param([int]$RootProcPid, [Nullable[datetime]]$RootCreatedUtc = $null)
            if ($RootProcPid -gt 0 -and (-not $ownedLauncherMap.ContainsKey($RootProcPid))) {
                $ownedLauncherMap[$RootProcPid] = if ($null -ne $RootCreatedUtc) { ([datetime]$RootCreatedUtc).ToUniversalTime() } else { $openStartedUtc }
            }
            if ($null -eq $InjectedCliRunner) {
                try {
                    $snapDuring = & $getProcs $true ([Math]::Min(1000, $ProcessQueryTimeoutMs))
                    if ($snapDuring.Ok) {
                        Expand-OwnedLauncherMap -LauncherMap $ownedLauncherMap -Processes $snapDuring.Processes
                    }
                } catch {}
            }
        }

        $sessionAttempted = $true
        $openCmdArgs = $openArgv[1..($openArgv.Count - 1)]
        $openRes = if ($null -ne $InjectedCliRunner) {
            & $InjectedCliRunner 'open' $openCmdArgs $RepoRoot ($OpenTimeoutSec * 1000) $sessionName $trackLauncher
        } else {
            Invoke-BoundedProcess -ExePath $npxExe -ArgList $openCmdArgs -WorkDir $RepoRoot -TimeoutMs ($OpenTimeoutSec * 1000) -OnPoll $trackLauncher
        }
        $openExit = [int]$openRes.ExitCode
        $openStageOk = (($openExit -eq 0) -and (-not $openRes.TimedOut))
        $openErrTag = if ($openRes.TimedOut) { 'OPEN_TIMEOUT' } elseif ($openExit -ne 0) { 'OPEN_FAILED' } else { $null }
        $null = Write-GuardedNormalizedDriverLog -LogFilePath $openLogFullPath -RawOutput ([string]$openRes.Output) -TimedOut ([bool]$openRes.TimedOut) -Aborted $false -ExitCode $openExit -DriverOk $openStageOk -DriverError $openErrTag -DriverResult $null -Stage 'open' -Contract 'guarded_cli_stage_log_v1'
        if (-not $openRes.CleanupOk) {
            $cleanupOk = $false
            $cleanupError = 'OPEN_TIMEOUT_CLEANUP_INCOMPLETE'
        }

        if ($openRes.TimedOut) {
            $caseError = 'OPEN_TIMEOUT'
        } elseif ($openExit -ne 0) {
            $caseError = 'OPEN_FAILED'
        } else {
            $selected = $null
            $pollDeadline = [datetime]::UtcNow.AddSeconds($OpenTimeoutSec)
            for ($poll = 0; $poll -lt 10; $poll++) {
                $remPoll = [int]([Math]::Max(200, ($pollDeadline - [datetime]::UtcNow).TotalMilliseconds))
                $snapAfter = & $getProcs $false ([Math]::Min($ProcessQueryTimeoutMs, $remPoll))
                if (-not $snapAfter.Ok) {
                    $caseError = $snapAfter.Error
                    break
                }
                $afterProcs = $snapAfter.Processes
                Expand-OwnedLauncherMap -LauncherMap $ownedLauncherMap -Processes $afterProcs
                $selected = Select-PlaywrightFirefoxPids `
                    -BeforeProcesses $beforeProcs `
                    -AfterProcesses $afterProcs `
                    -OpenStartedUtc $openStartedUtc `
                    -ExpectedCacheRoot $expectedCacheRoot `
                    -OwnedLauncherMap $ownedLauncherMap `
                    -SessionName $sessionName `
                    -RunConfigRelPath $cfgRelForward
                if ($selected.ambiguous) {
                    $pidAmbiguous = $true
                    break
                }
                if ($selected.pids_capped) {
                    $pidsCapped = $true
                    break
                }
                if ($selected.pids.Count -gt 0) {
                    $targetRootPids = $selected.root_pids
                    $targetPids = $selected.pids
                    break
                }
                Start-Sleep -Milliseconds 200
            }

            if ($null -ne $caseError) {
                # Preserve PROCESS_QUERY_TIMEOUT / PROCESS_QUERY_FAILED
            } elseif ($pidAmbiguous) {
                $caseError = 'AMBIGUOUS_FIREFOX_ROOT'
            } elseif ($pidsCapped) {
                $caseError = 'PID_TREE_CAPPED'
            } elseif ($targetPids.Count -eq 0) {
                $caseError = 'FIREFOX_PID_NOT_FOUND'
            } else {
                $trackedPidMap = $selected.pid_created_map

                # Phase 1 precondition observer
                $p1AfterOpenSample = & $runObs 'after_open' $targetPids $ObserverTimeoutMs 'phase1'
                $p1AfterOpenComplete = Test-GuardedCompleteObserverSample -Sample $p1AfterOpenSample -ExpectedStage 'after_open'
                $p1PreconditionCheck = Test-GuardedPreconditionSample -Sample $p1AfterOpenSample

                $canRunPhase1 = $true
                if (-not $p1AfterOpenComplete) {
                    $canRunPhase1 = $false
                    if ($Mode -ceq 'precondition') {
                        $phase1PreconditionFailed = $true
                        $caseError = 'PRECONDITION_FAILED'
                        $phase1ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'prepare_offline' -DriverRelForward $phase1DriverInfo.rel_forward -DriverSha256 $phase1DriverInfo.sha256 -RunCodeArgv $p1RunCodeArgv -Mode $Mode -PreconditionSample $p1AfterOpenSample -PreconditionCheck $p1PreconditionCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                    } else {
                        $caseError = 'OBSERVER_SCHEMA_INVALID'
                        $phase1ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'prepare_offline' -DriverRelForward $phase1DriverInfo.rel_forward -DriverSha256 $phase1DriverInfo.sha256 -RunCodeArgv $p1RunCodeArgv -Mode $Mode -PreconditionSample $p1AfterOpenSample -PreconditionCheck $p1PreconditionCheck -Verdict 'ERROR' -CaseError $caseError
                    }
                } elseif ($Mode -ceq 'precondition' -and (-not $p1PreconditionCheck.passed)) {
                    $canRunPhase1 = $false
                    $phase1PreconditionFailed = $true
                    $caseError = 'PRECONDITION_FAILED'
                    $phase1ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'prepare_offline' -DriverRelForward $phase1DriverInfo.rel_forward -DriverSha256 $phase1DriverInfo.sha256 -RunCodeArgv $p1RunCodeArgv -Mode $Mode -PreconditionSample $p1AfterOpenSample -PreconditionCheck $p1PreconditionCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                }

                if ($canRunPhase1) {
                    $phase1Res = Invoke-GuardedRunCodeStage `
                        -PhaseTag 'phase1' `
                        -PhaseName 'prepare_offline' `
                        -RepoRoot $RepoRoot `
                        -Mode $Mode `
                        -SessionName $sessionName `
                        -CfgRelForward $cfgRelForward `
                        -DriverInfo $phase1DriverInfo `
                        -RunCodeArgv $p1RunCodeArgv `
                        -DriverLogFullPath $p1DriverLogFullPath `
                        -DriverLogRelForward $p1DriverLogRelForward `
                        -PreconditionSample $p1AfterOpenSample `
                        -PreconditionCheck $p1PreconditionCheck `
                        -SampleIntervalMs $SampleIntervalMs `
                        -MaxSamples $MaxSamples `
                        -MaxWindows $MaxWindows `
                        -DriverTimeoutSec $DriverTimeoutSec `
                        -ObserverTimeoutMs $ObserverTimeoutMs `
                        -ProcessQueryTimeoutMs $ProcessQueryTimeoutMs `
                        -OpenStartedUtc $openStartedUtc `
                        -BeforeProcs $beforeProcs `
                        -ExpectedCacheRoot $expectedCacheRoot `
                        -OwnedLauncherMap $ownedLauncherMap `
                        -TrackedPidMap $trackedPidMap `
                        -ActivePids $targetPids `
                        -GetProcsBlock $getProcs `
                        -RunObsBlock $runObs `
                        -TrackLauncherBlock $trackLauncher `
                        -CleanupTrack $cleanupTrack `
                        -InjectedCliRunner $InjectedCliRunner `
                        -InjectedStartRunCodeProcess $InjectedStartRunCodeProcess `
                        -NpxExe $npxExe

                    $phase1ReceiptBlock = $phase1Res.phase_receipt
                    $trackedPidMap = $phase1Res.updated_tracked_pid_map
                    if ($phase1Res.active_pids.Count -gt 0) { $targetPids = $phase1Res.active_pids }
                    if ($phase1Res.pid_ambiguous) { $pidAmbiguous = $true }
                    if ($phase1Res.pid_reused) { $pidReused = $true }
                    if ($phase1Res.pids_capped) { $pidsCapped = $true }
                    if (-not $phase1Res.cleanup_ok) {
                        $cleanupOk = $false
                        $cleanupError = $phase1Res.cleanup_error
                    }

                    $canProceedOfflineGate = $true
                    if ($phase1Res.stage_verdict -cne 'PASS') {
                        $canProceedOfflineGate = $false
                        $phase1FailedVerdict = $phase1Res.stage_verdict
                        if ($null -ne $phase1Res.case_error) { $caseError = $phase1Res.case_error }
                    }

                    $phase1PayloadRes = $null
                    if ($canProceedOfflineGate) {
                        $phase1PayloadRes = Test-Phase1PreparePayload -ParsedObject $phase1Res.parsed_object
                        if (-not $phase1PayloadRes.valid) {
                            $canProceedOfflineGate = $false
                            $phase1FailedVerdict = 'FAIL'
                            $phase1ReceiptBlock['verdict'] = 'FAIL'
                            $phase1ReceiptBlock['driver_error'] = $phase1PayloadRes.error
                            $caseError = $phase1PayloadRes.error
                        }
                    }

                    if ($canProceedOfflineGate) {
                        $null = Test-BuildHandoffTargetSafe -RepoRoot $RepoRoot -FixtureLabel $FixtureLabel -RequireCleanPhaseOutputs
                        $prepLogBytesPinned = [System.Text.UTF8Encoding]::new($false).GetBytes($phase1PayloadRes.handoff_json + "`n")
                        $prepareLogSha256 = Write-HandoffFileExclusiveNoAlias `
                            -TargetPath $prepareLogFullPath `
                            -ExpectedDirFull $lcDir `
                            -Bytes $prepLogBytesPinned `
                            -FixtureLabel $FixtureLabel `
                            -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                        $prepareLogWritten = $true
                        $phase1SessionIdSha12 = $phase1PayloadRes.session_id_sha256_12
                        $phase1RequestIdSha12 = $phase1PayloadRes.request_id_sha256_12
                        $phase1PayloadSha12 = $phase1PayloadRes.payload_sha256_12
                        $phase1DocTimeOrigin = $phase1PayloadRes.document_time_origin

                        # Build isolated per-invocation gate workspace so lifecycle_fixture.py NEVER writes directly into shared .build/web-lifecycle-20261113 aliases
                        $gateLcDir = [System.IO.Path]::GetFullPath((Join-Path $gateWorkDirFull '.build\web-lifecycle-20261113'))
                        $gateScriptsDir = [System.IO.Path]::GetFullPath((Join-Path $gateWorkDirFull 'scripts\bh07_browser'))
                        New-Item -ItemType Directory -Force -Path $gateLcDir, $gateScriptsDir | Out-Null

                        $null = Write-HandoffFileExclusiveNoAlias `
                            -TargetPath (Join-Path $gateScriptsDir 'web_lifecycle_scenario.js') `
                            -ExpectedDirFull $gateScriptsDir `
                            -Bytes $tplBytesPinned `
                            -FixtureLabel $FixtureLabel `
                            -ErrorCode 'GATE_WORKSPACE_PREP_FAILED'

                        $gatePrepareLogFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-prepare.log"))
                        $gateOwnershipFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-ownership.json"))
                        $gateOfflineDbFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-offline-db.json"))
                        $gateRetryJsFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-retry.js"))
                        $gateRetryLogFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-retry.log"))
                        $gateCompletedDbFullPath = [System.IO.Path]::GetFullPath((Join-Path $gateLcDir "$FixtureLabel-completed-db.json"))

                        $null = Write-HandoffFileExclusiveNoAlias `
                            -TargetPath $gatePrepareLogFullPath `
                            -ExpectedDirFull $gateLcDir `
                            -Bytes $prepLogBytesPinned `
                            -FixtureLabel $FixtureLabel `
                            -ErrorCode 'GATE_WORKSPACE_PREP_FAILED'

                        $sharedOwnershipBeforeOfflineSha = $null
                        if (Test-Path -LiteralPath $ownershipFullPath) {
                            $null = Assert-FileSafeSingleLink -FilePath $ownershipFullPath -ExpectedDirFull $lcDir -ErrorCode 'HANDOFF_PATH_ALIAS_DETECTED'
                            $ownBeforeBytes = [System.IO.File]::ReadAllBytes($ownershipFullPath)
                            $sharedOwnershipBeforeOfflineSha = Get-BytesSha256Hex -Bytes $ownBeforeBytes
                            $null = Write-HandoffFileExclusiveNoAlias `
                                -TargetPath $gateOwnershipFullPath `
                                -ExpectedDirFull $gateLcDir `
                                -Bytes $ownBeforeBytes `
                                -FixtureLabel $FixtureLabel `
                                -ErrorCode 'GATE_WORKSPACE_PREP_FAILED'
                        }

                        # Hold kernel FileShare.Read pin on isolated prepare.log during offline gate + re-verify SHA after gate
                        $prepReadPin = [System.IO.FileStream]::new($gatePrepareLogFullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                        try {
                            $offlineGate = Invoke-GuardedDbGate `
                                -Action 'offline' `
                                -RepoRoot $RepoRoot `
                                -GateWorkDir $gateWorkDirFull `
                                -GateWorkDirRelForward $gateWorkDirRelForward `
                                -FixtureFullPath $resolvedFixturePath `
                                -FixtureLabel $FixtureLabel `
                                -GateArgv $offlineGateArgv `
                                -PythonExe $pythonExe `
                                -GateTimeoutSec $GateTimeoutSec `
                                -GateLogFullPath $offGateLogFullPath `
                                -GateLogRelForward $offGateLogRelForward `
                                -InjectedGateRunner $InjectedGateRunner `
                                -InjectedStartGateProcess $InjectedStartGateProcess
                        } finally {
                            $prepReadPin.Dispose()
                        }

                        $offlineGateBlock = $offlineGate.gate_receipt
                        if (-not $offlineGate.cleanup_ok) {
                            $cleanupOk = $false
                            $cleanupError = 'OFFLINE_GATE_CLEANUP_INCOMPLETE'
                        }

                        $canProceedPhase2 = $true
                        if (-not $offlineGate.gate_ok) {
                            $canProceedPhase2 = $false
                            $caseError = $offlineGate.gate_error
                            $gateFailedVerdict = if ($offlineGate.timed_out -or ($offlineGate.gate_error -ceq 'GATE_CLEANUP_INCOMPLETE')) { 'ERROR' } else { 'FAIL' }
                        }

                        # Re-verify BOTH isolated and shared prepare.log single-link & unchanged SHA-256 after offline gate
                        if ($canProceedPhase2) {
                            try {
                                $null = Assert-FileSafeSingleLink -FilePath $gatePrepareLogFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'PHASE1_PREPARE_LOG_TAMPERED'
                                Assert-WrittenFileSha256 -FilePath $gatePrepareLogFullPath -ExpectedSha256 $prepareLogSha256
                                $null = Assert-FileSafeSingleLink -FilePath $prepareLogFullPath -ExpectedDirFull $lcDir -ErrorCode 'PHASE1_PREPARE_LOG_TAMPERED'
                                Assert-WrittenFileSha256 -FilePath $prepareLogFullPath -ExpectedSha256 $prepareLogSha256
                            } catch {
                                $canProceedPhase2 = $false
                                $caseError = 'PHASE1_PREPARE_LOG_TAMPERED'
                                $gateFailedVerdict = 'ERROR'
                            }
                        }

                        # TP2: Read gate-generated retry.js ONCE into memory buffer, verify against template, compute SHA on SAME buffer
                        $verifiedRetry = $null
                        if ($canProceedPhase2) {
                            $verifiedRetry = Read-VerifiedRetryDriverBuffer `
                                -TemplateBytes $tplBytesPinned `
                                -PrepareLogBytes $prepLogBytesPinned `
                                -RetryDriverPath $gateRetryJsFullPath `
                                -ExpectedDirFull $gateLcDir `
                                -OwnershipJsonPath $gateOwnershipFullPath
                            if (-not $verifiedRetry.valid) {
                                $canProceedPhase2 = $false
                                $caseError = 'PHASE2_RETRY_TEMPLATE_MISMATCH'
                                $gateFailedVerdict = 'ERROR'
                            } else {
                                $phase2TemplateVerified = $true
                                $phase2DriverShaAfterGate = $verifiedRetry.sha256
                            }
                        }

                        # TP4: Safely publish isolated offline outputs back to shared .build/web-lifecycle-20261113 (fail closed on any alias!)
                        if ($canProceedPhase2) {
                            try {
                                $null = Test-BuildHandoffTargetSafe -RepoRoot $RepoRoot -FixtureLabel $FixtureLabel
                                if (Test-Path -LiteralPath $gateOfflineDbFullPath) {
                                    $null = Assert-FileSafeSingleLink -FilePath $gateOfflineDbFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                    $offDbBytes = [System.IO.File]::ReadAllBytes($gateOfflineDbFullPath)
                                    $null = Write-HandoffFileExclusiveNoAlias -TargetPath $offlineDbFullPath -ExpectedDirFull $lcDir -Bytes $offDbBytes -FixtureLabel $FixtureLabel -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                }
                                if ((Test-Path -LiteralPath $gateOwnershipFullPath) -and ($null -ne $sharedOwnershipBeforeOfflineSha)) {
                                    $null = Assert-FileSafeSingleLink -FilePath $gateOwnershipFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                    $ownUpdatedBytes = [System.IO.File]::ReadAllBytes($gateOwnershipFullPath)
                                    $sharedOwnershipAfterOfflineSha = Replace-SafeExistingHandoffFile `
                                        -TargetPath $ownershipFullPath `
                                        -ExpectedDirFull $lcDir `
                                        -Bytes $ownUpdatedBytes `
                                        -ExpectedBeforeSha256 $sharedOwnershipBeforeOfflineSha `
                                        -FixtureLabel $FixtureLabel `
                                        -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                    $sharedOwnershipBeforeCompletedSha = $sharedOwnershipAfterOfflineSha
                                }
                                $null = Write-HandoffFileExclusiveNoAlias `
                                    -TargetPath $retryDriverFullPath `
                                    -ExpectedDirFull $lcDir `
                                    -Bytes $verifiedRetry.bytes `
                                    -FixtureLabel $FixtureLabel `
                                    -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                            } catch {
                                $canProceedPhase2 = $false
                                $caseError = $script:GuardErrorCode
                                $gateFailedVerdict = 'ERROR'
                            }
                        }

                        # TP1 + TP2: Build composite Phase 2 driver in invocation-scoped $runSubDirFull using exact verified retry buffer
                        $phase2DriverInfo = $null
                        if ($canProceedPhase2) {
                            try {
                                $compositeText = New-CompositePhase2DriverText -RetryDriverText $verifiedRetry.text -ExpectedDocumentTimeOrigin $phase1DocTimeOrigin
                                $compositeBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($compositeText)
                                $phase2CompositeDriverSha256 = Write-HandoffFileExclusiveNoAlias `
                                    -TargetPath $compositeDriverFullPath `
                                    -ExpectedDirFull $runSubDirFull `
                                    -Bytes $compositeBytes `
                                    -FixtureLabel $FixtureLabel `
                                    -ErrorCode 'PHASE2_DRIVER_INVALID'
                                $phase2DriverInfo = [ordered]@{
                                    rel_forward = $compositeDriverRelForward
                                    full_path   = $compositeDriverFullPath
                                    sha256      = $phase2CompositeDriverSha256
                                }
                                $phase2ReceiptBlock['driver_sha256'] = $phase2CompositeDriverSha256
                            } catch {
                                $canProceedPhase2 = $false
                                $caseError = 'PHASE2_DRIVER_INVALID'
                                $gateFailedVerdict = 'ERROR'
                            }
                        }

                        if ($canProceedPhase2) {
                            $preP2Snap = & $getProcs $false $ProcessQueryTimeoutMs
                            if (-not $preP2Snap.Ok) {
                                $canProceedPhase2 = $false
                                $caseError = $preP2Snap.Error
                                $phase2ReceiptBlock['case_error'] = $caseError
                                $phase2ReceiptBlock['verdict'] = 'ERROR'
                            } else {
                                $preP2Update = Update-TrackedFirefoxPids `
                                    -TrackedPidMap $trackedPidMap `
                                    -CurrentProcesses $preP2Snap.Processes `
                                    -OpenStartedUtc $openStartedUtc `
                                    -ExpectedCacheRoot $expectedCacheRoot `
                                    -BeforeProcesses $beforeProcs `
                                    -OwnedLauncherMap $ownedLauncherMap `
                                    -SessionName $sessionName `
                                    -RunConfigRelPath $cfgRelForward
                                $trackedPidMap = $preP2Update.updated_pid_map
                                if ($preP2Update.reused_detected) {
                                    $pidReused = $true
                                    $canProceedPhase2 = $false
                                    $caseError = 'FIREFOX_PID_REUSED_OR_LOST'
                                } elseif ($preP2Update.ambiguous_detected) {
                                    $pidAmbiguous = $true
                                    $canProceedPhase2 = $false
                                    $caseError = 'AMBIGUOUS_FIREFOX_ROOT'
                                } elseif ($preP2Update.pids_capped) {
                                    $pidsCapped = $true
                                    $canProceedPhase2 = $false
                                    $caseError = 'PID_TREE_CAPPED'
                                } elseif ($preP2Update.active_pids.Count -eq 0) {
                                    $canProceedPhase2 = $false
                                    $caseError = 'TARGET_PID_LOST'
                                } else {
                                    $targetPids = $preP2Update.active_pids
                                }
                                if (-not $canProceedPhase2) {
                                    $phase2ReceiptBlock['case_error'] = $caseError
                                    $phase2ReceiptBlock['verdict'] = 'ERROR'
                                }
                            }
                        }

                        if ($canProceedPhase2) {
                            # Early phase 2 check; the stage resamples after the final file checks.
                            $phase2AfterOpenSample = & $runObs 'after_open' $targetPids $ObserverTimeoutMs 'phase2'
                            $phase2AfterOpenComplete = Test-GuardedCompleteObserverSample -Sample $phase2AfterOpenSample -ExpectedStage 'after_open'
                            $phase2PreconditionCheck = Test-GuardedPreconditionSample -Sample $phase2AfterOpenSample

                            $canRunPhase2Driver = $true
                            if (-not $phase2AfterOpenComplete) {
                                $canRunPhase2Driver = $false
                                if ($Mode -ceq 'precondition') {
                                    $phase2PreconditionFailed = $true
                                    $caseError = 'PHASE2_PRECONDITION_FAILED'
                                    $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $phase2DriverInfo.rel_forward -DriverSha256 $phase2CompositeDriverSha256 -RunCodeArgv $p2RunCodeArgv -Mode $Mode -PreconditionSample $phase2AfterOpenSample -PreconditionCheck $phase2PreconditionCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                                } else {
                                    $caseError = 'PHASE2_OBSERVER_SCHEMA_INVALID'
                                    $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $phase2DriverInfo.rel_forward -DriverSha256 $phase2CompositeDriverSha256 -RunCodeArgv $p2RunCodeArgv -Mode $Mode -PreconditionSample $phase2AfterOpenSample -PreconditionCheck $phase2PreconditionCheck -Verdict 'ERROR' -CaseError $caseError
                                }
                            } elseif ($Mode -ceq 'precondition' -and (-not $phase2PreconditionCheck.passed)) {
                                $canRunPhase2Driver = $false
                                $phase2PreconditionFailed = $true
                                $caseError = 'PHASE2_PRECONDITION_FAILED'
                                $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $phase2DriverInfo.rel_forward -DriverSha256 $phase2CompositeDriverSha256 -RunCodeArgv $p2RunCodeArgv -Mode $Mode -PreconditionSample $phase2AfterOpenSample -PreconditionCheck $phase2PreconditionCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                            }

                            if ($canRunPhase2Driver) {
                                # TP2: Re-verify embedded retry SHA & composite file SHA immediately before Phase 2 run-code
                                $preRunVerify = Assert-CompositePhase2DriverBeforeRun `
                                    -CompositeDriverFullPath $compositeDriverFullPath `
                                    -RunSubDirFull $runSubDirFull `
                                    -ExpectedCompositeSha256 $phase2CompositeDriverSha256 `
                                    -ExpectedRetrySha256 $phase2DriverShaAfterGate
                                $phase2DriverShaPreRun = $preRunVerify.embedded_retry_sha256

                                if (-not $preRunVerify.valid) {
                                    $canRunPhase2Driver = $false
                                    $caseError = 'DRIVER_TAMPERED_MID_RUN'
                                    $phase2FailedVerdict = 'ERROR'
                                    $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $phase2DriverInfo.rel_forward -DriverSha256 $phase2CompositeDriverSha256 -RunCodeArgv $p2RunCodeArgv -Mode $Mode -PreconditionSample $phase2AfterOpenSample -PreconditionCheck $phase2PreconditionCheck -Verdict 'ERROR' -CaseError $caseError
                                } else {
                                    # Also verify shared -retry.js wasn't swapped
                                    try {
                                        $null = Assert-FileSafeSingleLink -FilePath $retryDriverFullPath -ExpectedDirFull $lcDir -ErrorCode 'DRIVER_TAMPERED_MID_RUN'
                                        Assert-WrittenFileSha256 -FilePath $retryDriverFullPath -ExpectedSha256 $phase2DriverShaAfterGate
                                    } catch {
                                        $canRunPhase2Driver = $false
                                        $caseError = 'DRIVER_TAMPERED_MID_RUN'
                                        $phase2FailedVerdict = 'ERROR'
                                        $phase2ReceiptBlock = New-UnrunPhaseReceipt -PhaseName 'retry_online' -DriverRelForward $phase2DriverInfo.rel_forward -DriverSha256 $phase2CompositeDriverSha256 -RunCodeArgv $p2RunCodeArgv -Mode $Mode -PreconditionSample $phase2AfterOpenSample -PreconditionCheck $phase2PreconditionCheck -Verdict 'ERROR' -CaseError $caseError
                                    }
                                }
                            }

                            if ($canRunPhase2Driver) {
                                $phase2Res = Invoke-GuardedRunCodeStage `
                                    -PhaseTag 'phase2' `
                                    -PhaseName 'retry_online' `
                                    -RepoRoot $RepoRoot `
                                    -Mode $Mode `
                                    -SessionName $sessionName `
                                    -CfgRelForward $cfgRelForward `
                                    -DriverInfo $phase2DriverInfo `
                                    -RunCodeArgv $p2RunCodeArgv `
                                    -DriverLogFullPath $p2DriverLogFullPath `
                                    -DriverLogRelForward $p2DriverLogRelForward `
                                    -PreconditionSample $phase2AfterOpenSample `
                                    -PreconditionCheck $phase2PreconditionCheck `
                                    -SampleIntervalMs $SampleIntervalMs `
                                    -MaxSamples $MaxSamples `
                                    -MaxWindows $MaxWindows `
                                    -DriverTimeoutSec $DriverTimeoutSec `
                                    -ObserverTimeoutMs $ObserverTimeoutMs `
                                    -ProcessQueryTimeoutMs $ProcessQueryTimeoutMs `
                                    -OpenStartedUtc $openStartedUtc `
                                    -BeforeProcs $beforeProcs `
                                    -ExpectedCacheRoot $expectedCacheRoot `
                                    -OwnedLauncherMap $ownedLauncherMap `
                                    -TrackedPidMap $trackedPidMap `
                                    -ActivePids $targetPids `
                                    -GetProcsBlock $getProcs `
                                    -RunObsBlock $runObs `
                                    -TrackLauncherBlock $trackLauncher `
                                    -CleanupTrack $cleanupTrack `
                                    -InjectedCliRunner $InjectedCliRunner `
                                    -InjectedStartRunCodeProcess $InjectedStartRunCodeProcess `
                                    -NpxExe $npxExe

                                $phase2ReceiptBlock = $phase2Res.phase_receipt
                                $trackedPidMap = $phase2Res.updated_tracked_pid_map
                                if ($phase2Res.active_pids.Count -gt 0) { $targetPids = $phase2Res.active_pids }
                                if ($phase2Res.pid_ambiguous) { $pidAmbiguous = $true }
                                if ($phase2Res.pid_reused) { $pidReused = $true }
                                if ($phase2Res.pids_capped) { $pidsCapped = $true }
                                if (-not $phase2Res.cleanup_ok) {
                                    $cleanupOk = $false
                                    $cleanupError = $phase2Res.cleanup_error
                                }

                                $canProceedCompletedGate = $true
                                if ($phase2Res.stage_verdict -cne 'PASS') {
                                    $canProceedCompletedGate = $false
                                    $phase2FailedVerdict = $phase2Res.stage_verdict
                                    $phase2PreconditionFailed = ($phase2FailedVerdict -ceq 'PRECONDITION_FAILED')
                                    if ($null -ne $phase2Res.case_error) {
                                        $caseError = $phase2Res.case_error
                                    } elseif (($null -ne $phase2Res.parsed_fail_object) -and ($phase2Res.parsed_fail_object -is [System.Collections.IDictionary]) -and $phase2Res.parsed_fail_object.Contains('error_code') -and ($phase2Res.parsed_fail_object['error_code'] -ceq 'DOCUMENT_CHANGED')) {
                                        $caseError = 'PHASE2_DOCUMENT_CHANGED'
                                        $phase2ReceiptBlock['driver_error'] = 'PHASE2_DOCUMENT_CHANGED'
                                    }
                                }

                                $phase2PayloadRes = $null
                                if ($canProceedCompletedGate) {
                                    $phase2PayloadRes = Test-Phase2RetryPayload `
                                        -ParsedObject $phase2Res.parsed_object `
                                        -ExpectedDocumentTimeOrigin $phase1DocTimeOrigin `
                                        -ExpectedSessionIdSha256_12 $phase1SessionIdSha12
                                    if (-not $phase2PayloadRes.valid) {
                                        $canProceedCompletedGate = $false
                                        $phase2FailedVerdict = 'FAIL'
                                        $phase2ReceiptBlock['verdict'] = 'FAIL'
                                        $phase2ReceiptBlock['driver_error'] = $phase2PayloadRes.error
                                        $caseError = $phase2PayloadRes.error
                                    } else {
                                        $documentTimeOriginSame = [bool]$phase2PayloadRes.document_time_origin_same
                                    }
                                }

                                if ($canProceedCompletedGate) {
                                    $null = Test-BuildHandoffTargetSafe -RepoRoot $RepoRoot -FixtureLabel $FixtureLabel
                                    $retryLogBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($phase2PayloadRes.handoff_json + "`n")
                                    $retryLogSha256 = Write-HandoffFileExclusiveNoAlias `
                                        -TargetPath $retryLogFullPath `
                                        -ExpectedDirFull $lcDir `
                                        -Bytes $retryLogBytes `
                                        -FixtureLabel $FixtureLabel `
                                        -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                    $retryLogWritten = $true

                                    $null = Write-HandoffFileExclusiveNoAlias `
                                        -TargetPath $gateRetryLogFullPath `
                                        -ExpectedDirFull $gateLcDir `
                                        -Bytes $retryLogBytes `
                                        -FixtureLabel $FixtureLabel `
                                        -ErrorCode 'GATE_WORKSPACE_PREP_FAILED'

                                    $prepCompPin = [System.IO.FileStream]::new($gatePrepareLogFullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                                    $retCompPin = [System.IO.FileStream]::new($gateRetryLogFullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                                    try {
                                        $completedGate = Invoke-GuardedDbGate `
                                            -Action 'completed' `
                                            -RepoRoot $RepoRoot `
                                            -GateWorkDir $gateWorkDirFull `
                                            -GateWorkDirRelForward $gateWorkDirRelForward `
                                            -FixtureFullPath $resolvedFixturePath `
                                            -FixtureLabel $FixtureLabel `
                                            -GateArgv $completedGateArgv `
                                            -PythonExe $pythonExe `
                                            -GateTimeoutSec $GateTimeoutSec `
                                            -GateLogFullPath $compGateLogFullPath `
                                            -GateLogRelForward $compGateLogRelForward `
                                            -InjectedGateRunner $InjectedGateRunner `
                                            -InjectedStartGateProcess $InjectedStartGateProcess
                                    } finally {
                                        $retCompPin.Dispose()
                                        $prepCompPin.Dispose()
                                    }

                                    $completedGateBlock = $completedGate.gate_receipt
                                    if (-not $completedGate.cleanup_ok) {
                                        $cleanupOk = $false
                                        $cleanupError = 'COMPLETED_GATE_CLEANUP_INCOMPLETE'
                                    }
                                    if (-not $completedGate.gate_ok) {
                                        $caseError = $completedGate.gate_error
                                        $gateFailedVerdict = if ($completedGate.timed_out -or ($completedGate.gate_error -ceq 'GATE_CLEANUP_INCOMPLETE')) { 'ERROR' } else { 'FAIL' }
                                    } else {
                                        try {
                                            $null = Assert-FileSafeSingleLink -FilePath $gatePrepareLogFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'GATE_INPUT_TAMPERED'
                                            Assert-WrittenFileSha256 -FilePath $gatePrepareLogFullPath -ExpectedSha256 $prepareLogSha256
                                            $null = Assert-FileSafeSingleLink -FilePath $gateRetryLogFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'GATE_INPUT_TAMPERED'
                                            Assert-WrittenFileSha256 -FilePath $gateRetryLogFullPath -ExpectedSha256 $retryLogSha256

                                            $null = Test-BuildHandoffTargetSafe -RepoRoot $RepoRoot -FixtureLabel $FixtureLabel
                                            if (Test-Path -LiteralPath $gateCompletedDbFullPath) {
                                                $null = Assert-FileSafeSingleLink -FilePath $gateCompletedDbFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                                $compDbBytes = [System.IO.File]::ReadAllBytes($gateCompletedDbFullPath)
                                                $null = Write-HandoffFileExclusiveNoAlias -TargetPath $completedDbFullPath -ExpectedDirFull $lcDir -Bytes $compDbBytes -FixtureLabel $FixtureLabel -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                            }
                                            if ((Test-Path -LiteralPath $gateOwnershipFullPath) -and ($null -ne $sharedOwnershipBeforeCompletedSha)) {
                                                $null = Assert-FileSafeSingleLink -FilePath $gateOwnershipFullPath -ExpectedDirFull $gateLcDir -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                                $ownCompBytes = [System.IO.File]::ReadAllBytes($gateOwnershipFullPath)
                                                $ownCompSha = Get-BytesSha256Hex -Bytes $ownCompBytes
                                                if ($ownCompSha -cne $sharedOwnershipBeforeCompletedSha) {
                                                    $null = Replace-SafeExistingHandoffFile -TargetPath $ownershipFullPath -ExpectedDirFull $lcDir -Bytes $ownCompBytes -ExpectedBeforeSha256 $sharedOwnershipBeforeCompletedSha -FixtureLabel $FixtureLabel -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                                } else {
                                                    $null = Assert-FileSafeSingleLink -FilePath $ownershipFullPath -ExpectedDirFull $lcDir -ErrorCode 'HANDOFF_TARGET_WRITE_FAILED'
                                                }
                                            }
                                        } catch {
                                            $caseError = $script:GuardErrorCode
                                            $gateFailedVerdict = 'ERROR'
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    } catch {
        if (-not $caseError) {
            $caseError = 'UNEXPECTED_RUNNER_ERROR'
        }
    } finally {
        if ($sessionAttempted) {
            try {
                $closeCmdArgs = $closeArgv[1..($closeArgv.Count - 1)]
                $closeRes = if ($null -ne $InjectedCliRunner) {
                    & $InjectedCliRunner 'close' $closeCmdArgs $RepoRoot ($CloseTimeoutSec * 1000) $sessionName $null
                } else {
                    Invoke-BoundedProcess -ExePath $npxExe -ArgList $closeCmdArgs -WorkDir $RepoRoot -TimeoutMs ($CloseTimeoutSec * 1000)
                }
                $closeExit = [int]$closeRes.ExitCode
                $closeStageOk = (($closeExit -eq 0) -and (-not $closeRes.TimedOut) -and ([bool]$closeRes.CleanupOk))
                $closeErrTag = if ($closeRes.TimedOut) { 'CLOSE_TIMEOUT' } elseif ($closeExit -ne 0 -or (-not $closeRes.CleanupOk)) { 'CLOSE_NONZERO_EXIT' } else { $null }
                $null = Write-GuardedNormalizedDriverLog -LogFilePath $closeLogFullPath -RawOutput ([string]$closeRes.Output) -TimedOut ([bool]$closeRes.TimedOut) -Aborted $false -ExitCode $closeExit -DriverOk $closeStageOk -DriverError $closeErrTag -DriverResult $null -Stage 'close' -Contract 'guarded_cli_stage_log_v1'
                if ($closeRes.TimedOut) {
                    $cleanupOk = $false
                    $cleanupError = 'CLOSE_TIMEOUT'
                } elseif ($closeExit -ne 0 -or (-not $closeRes.CleanupOk)) {
                    $cleanupOk = $false
                    $cleanupError = 'CLOSE_NONZERO_EXIT'
                }
            } catch {
                $cleanupOk = $false
                $cleanupError = 'CLOSE_EXCEPTION'
            }
        }
        if ($null -ne $lockStream) {
            try { $lockStream.Dispose() } catch {}
            $lockStream = $null
        }
    }

    $finishedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $closeConditionOk = if ($sessionAttempted) { ($closeExit -eq 0) -and $cleanupOk } else { $true }
    $anyPreconditionFailed = $phase1PreconditionFailed -or $phase2PreconditionFailed
    $overallRunInvalidOccluded = ($phase1ReceiptBlock['run_invalid_occluded'] -eq $true) -or ($phase2ReceiptBlock['run_invalid_occluded'] -eq $true)
    $overallInvalidReasons = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($phase1ReceiptBlock['invalid_reasons'])) { if ($r) { [void]$overallInvalidReasons.Add("phase1:$r") } }
    foreach ($r in @($phase2ReceiptBlock['invalid_reasons'])) { if ($r) { [void]$overallInvalidReasons.Add("phase2:$r") } }

    $anyCollectionError = ($openExit -ne 0) -or
        (-not $closeConditionOk) -or
        ($targetPids.Count -eq 0) -or
        $pidAmbiguous -or
        $pidReused -or
        $pidsCapped -or
        (($phase1ReceiptBlock['attempted'] -eq $true) -and ($phase1ReceiptBlock['collection_ok'] -ne $true)) -or
        (($phase2ReceiptBlock['attempted'] -eq $true) -and ($phase2ReceiptBlock['collection_ok'] -ne $true)) -or
        (($phase1FailedVerdict -ceq 'ERROR') -or ($phase2FailedVerdict -ceq 'ERROR') -or ($gateFailedVerdict -ceq 'ERROR')) -or
        ($offlineGateBlock['attempted'] -eq $true -and ($offlineGateBlock['timed_out'] -or ($offlineGateBlock['cleanup_ok'] -ne $true))) -or
        ($completedGateBlock['attempted'] -eq $true -and ($completedGateBlock['timed_out'] -or ($completedGateBlock['cleanup_ok'] -ne $true))) -or
        ($null -ne $caseError -and ($caseError -notin @('PRECONDITION_FAILED', 'PHASE2_PRECONDITION_FAILED', 'INVALID_PHASE1_HANDOFF_PAYLOAD', 'INVALID_PHASE2_HANDOFF_PAYLOAD', 'PHASE2_DOCUMENT_CHANGED', 'DRIVER_REPORTED_FAIL', 'GATE_NONZERO_EXIT', 'GATE_OUTPUT_EMPTY', 'GATE_OUTPUT_INVALID', 'GATE_RESULT_MISMATCH')))

    $anyFail = ($phase1FailedVerdict -ceq 'FAIL') -or
        ($phase2FailedVerdict -ceq 'FAIL') -or
        ($gateFailedVerdict -ceq 'FAIL')

    $overallCollectionOk = (-not $anyPreconditionFailed) -and (-not $anyCollectionError)
    $bothPhasesAttempted = [bool](($phase1ReceiptBlock['attempted'] -eq $true) -and ($phase2ReceiptBlock['attempted'] -eq $true))

    $allSucceeded = ($phase1ReceiptBlock['verdict'] -ceq 'PASS') -and
        $prepareLogWritten -and
        ($offlineGateBlock['gate_ok'] -eq $true) -and
        $phase2TemplateVerified -and
        ($null -ne $phase2DriverShaAfterGate) -and
        ($phase2DriverShaPreRun -ceq $phase2DriverShaAfterGate) -and
        ($null -ne $phase2CompositeDriverSha256) -and
        ($phase2ReceiptBlock['verdict'] -ceq 'PASS') -and
        $retryLogWritten -and
        ($completedGateBlock['gate_ok'] -eq $true) -and
        (-not $anyCollectionError) -and
        $closeConditionOk

    $verdict = if ($anyPreconditionFailed) {
        'PRECONDITION_FAILED'
    } elseif ($overallRunInvalidOccluded) {
        'RUN_INVALID_OCCLUDED'
    } elseif ($anyCollectionError) {
        'ERROR'
    } elseif ($anyFail) {
        'FAIL'
    } elseif ($allSucceeded) {
        'PASS'
    } else {
        'ERROR'
    }

    $exitCode = switch ($verdict) {
        'PASS'                 { 0 }
        'FAIL'                 { 2 }
        'PRECONDITION_FAILED'  { 3 }
        'RUN_INVALID_OCCLUDED' { 4 }
        default                { 1 }
    }

    $receiptObj = [ordered]@{
        schema_version          = 1
        mode_type               = 'two_phase'
        dry_run                 = $false
        invocation_id           = $invocationId
        fixture_label           = $FixtureLabel
        label                   = $Label
        mode                    = $Mode
        ok                      = ($verdict -ceq 'PASS')
        verdict                 = $verdict
        exit_code               = $exitCode
        exit_code_convention    = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=DRIVER_OR_GATE_FAILED, 3=PRECONDITION_FAILED, 4=RUN_INVALID_OCCLUDED'
        collection_ok           = $overallCollectionOk
        run_invalid_occluded    = $overallRunInvalidOccluded
        invalid_reasons         = [string[]]$overallInvalidReasons.ToArray()
        declared_deviation      = $modeSpec.declared_deviation
        session                 = $sessionName
        planned_same_session    = $true
        both_phases_attempted   = $bothPhasesAttempted
        same_session_for_phases = if ($bothPhasesAttempted) { [bool](($phase1ReceiptBlock['run_code_argv'][3] -ceq "-s=$sessionName") -and ($phase2ReceiptBlock['run_code_argv'][3] -ceq "-s=$sessionName")) } else { 'not_measured' }
        started_at_utc          = $startedAtUtc
        finished_at_utc         = $finishedAtUtc
        out_dir                 = $outInfo.out_dir_rel_forward
        run_sub_dir             = $runSubDirRel
        gate_work_dir           = $gateWorkDirRelForward
        receipt_path            = $receiptRelForward
        config                  = $modeSpec.config_obj
        config_path             = $cfgRelForward
        config_sha256           = $modeSpec.config_sha256
        open_argv               = $openArgv
        close_argv              = $closeArgv
        session_attempted       = $sessionAttempted
        open_exit               = $openExit
        close_exit              = $closeExit
        case_error              = $caseError
        cleanup_ok              = $cleanupOk
        cleanup_error           = $cleanupError
        cleanup_scope           = [ordered]@{
            cim_timeout_count                  = $cleanupTrack.CimTimeoutCount
            cim_timeout_unverified_stop_count  = $cleanupTrack.CimUnverifiedStopCount
            run_code_kill_attempted            = $cleanupTrack.RunCodeKillAttempted
            run_code_root_exit_verified        = $cleanupTrack.RunCodeRootExitVerified
            run_code_descendants_exit_verified = $false
        }
        pid_ambiguous           = $pidAmbiguous
        pid_reused_or_lost      = $pidReused
        pids_capped             = $pidsCapped
        target_root_pids        = [int[]]$targetRootPids
        target_firefox_pids     = [int[]]$targetPids
        handoff                 = [ordered]@{
            prepare_log_path                = $prepareLogRelForward
            prepare_log_written             = $prepareLogWritten
            prepare_log_sha256              = $prepareLogSha256
            retry_driver_path               = $phase2RetryRelForward
            retry_log_path                  = $retryLogRelForward
            retry_log_written               = $retryLogWritten
            retry_log_sha256                = $retryLogSha256
            offline_db_path                 = $offlineDbRelForward
            completed_db_path               = $completedDbRelForward
            phase2_template_verified        = $phase2TemplateVerified
            phase2_composite_driver_path    = $compositeDriverRelForward
            phase2_composite_driver_sha256  = $phase2CompositeDriverSha256
            phase2_driver_sha256_after_gate = $phase2DriverShaAfterGate
            phase2_driver_sha256_pre_run    = $phase2DriverShaPreRun
            phase2_click_limit              = 'A document change during click can be detected after an owned fixture POST; FAIL does not establish zero writes.'
            session_id_sha256_12            = $phase1SessionIdSha12
            request_id_sha256_12            = $phase1RequestIdSha12
            first_payload_sha256_12         = $phase1PayloadSha12
            document_time_origin_same       = $documentTimeOriginSame
        }
        phases                  = [ordered]@{
            phase1 = $phase1ReceiptBlock
            phase2 = $phase2ReceiptBlock
        }
        gates                   = [ordered]@{
            offline   = $offlineGateBlock
            completed = $completedGateBlock
        }
        timeouts                = [ordered]@{
            sample_interval_ms       = $SampleIntervalMs
            max_samples              = $MaxSamples
            max_windows              = $MaxWindows
            open_timeout_sec         = $OpenTimeoutSec
            driver_timeout_sec       = $DriverTimeoutSec
            gate_timeout_sec         = $GateTimeoutSec
            close_timeout_sec        = $CloseTimeoutSec
            observer_timeout_ms      = $ObserverTimeoutMs
            process_query_timeout_ms = $ProcessQueryTimeoutMs
        }
    }

    Write-Utf8NoBomSafe -FilePath $receiptFullPath -Content ($receiptObj | ConvertTo-Json -Depth 12)

    return [pscustomobject]@{
        ExitCode = $exitCode
        Receipt  = $receiptObj
    }
}

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))

try {
    Import-GuardedRunHelpers -GuardedRunPath (Join-Path $PSScriptRoot 'firefox_headed_guarded_run.ps1')

    if ($PSBoundParameters.ContainsKey('Driver') -or ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0)) {
        Fail-Guard 'GUARD_UNEXPECTED_ARGS' 'unexpected command-line arguments'
    }

    if ([string]::IsNullOrWhiteSpace($FixtureLabel)) {
        Fail-Guard 'GUARD_MISSING_FIXTURE_LABEL' '-FixtureLabel is required (firefox or firefox-r1..r3)'
    }
    if (-not (Test-FixtureLabel -FixtureLabel $FixtureLabel)) {
        Fail-Guard 'GUARD_INVALID_FIXTURE_LABEL' '-FixtureLabel must match firefox(-r[123])?'
    }

    if ([string]::IsNullOrWhiteSpace($Mode)) {
        Fail-Guard 'GUARD_MISSING_MODE' '-Mode is required (precondition or pref_off)'
    }
    if ($Mode -cne 'precondition' -and $Mode -cne 'pref_off') {
        Fail-Guard 'GUARD_INVALID_MODE' '-Mode must be strictly precondition or pref_off'
    }

    if (-not (Test-GuardedLabel -Label $Label)) {
        Fail-Guard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40}'
    }

    [int]$sampleIntervalInt = 0
    if (-not [int]::TryParse($SampleIntervalMs, [ref]$sampleIntervalInt) -or $sampleIntervalInt -lt 200 -or $sampleIntervalInt -gt 5000) {
        Fail-Guard 'GUARD_INVALID_SAMPLE_INTERVAL' '-SampleIntervalMs must be 200..5000'
    }

    [int]$maxSamplesInt = 0
    if (-not [int]::TryParse($MaxSamples, [ref]$maxSamplesInt) -or $maxSamplesInt -lt 1 -or $maxSamplesInt -gt 1200) {
        Fail-Guard 'GUARD_INVALID_MAX_SAMPLES' '-MaxSamples must be 1..1200'
    }

    [int]$maxWindowsInt = 0
    if (-not [int]::TryParse($MaxWindows, [ref]$maxWindowsInt) -or $maxWindowsInt -lt 1 -or $maxWindowsInt -gt 64) {
        Fail-Guard 'GUARD_INVALID_MAX_WINDOWS' '-MaxWindows must be 1..64'
    }

    [int]$openTimeoutInt = 0
    if (-not [int]::TryParse($OpenTimeoutSeconds, [ref]$openTimeoutInt) -or $openTimeoutInt -lt 10 -or $openTimeoutInt -gt 300) {
        Fail-Guard 'GUARD_INVALID_OPEN_TIMEOUT' '-OpenTimeoutSeconds must be 10..300'
    }

    [int]$driverTimeoutInt = 0
    if (-not [int]::TryParse($DriverTimeoutSeconds, [ref]$driverTimeoutInt) -or $driverTimeoutInt -lt 10 -or $driverTimeoutInt -gt 600) {
        Fail-Guard 'GUARD_INVALID_DRIVER_TIMEOUT' '-DriverTimeoutSeconds must be 10..600'
    }

    [int]$gateTimeoutInt = 0
    if (-not [int]::TryParse($GateTimeoutSeconds, [ref]$gateTimeoutInt) -or $gateTimeoutInt -lt 5 -or $gateTimeoutInt -gt 120) {
        Fail-Guard 'GUARD_INVALID_GATE_TIMEOUT' '-GateTimeoutSeconds must be 5..120'
    }

    [int]$closeTimeoutInt = 0
    if (-not [int]::TryParse($CloseTimeoutSeconds, [ref]$closeTimeoutInt) -or $closeTimeoutInt -lt 5 -or $closeTimeoutInt -gt 120) {
        Fail-Guard 'GUARD_INVALID_CLOSE_TIMEOUT' '-CloseTimeoutSeconds must be 5..120'
    }

    [int]$obsTimeoutInt = 0
    if (-not [int]::TryParse($ObserverTimeoutMs, [ref]$obsTimeoutInt) -or $obsTimeoutInt -lt 200 -or $obsTimeoutInt -gt 10000) {
        Fail-Guard 'GUARD_INVALID_OBSERVER_TIMEOUT' '-ObserverTimeoutMs must be 200..10000'
    }

    [int]$procQueryTimeoutInt = 0
    if (-not [int]::TryParse($ProcessQueryTimeoutMs, [ref]$procQueryTimeoutInt) -or $procQueryTimeoutInt -lt 200 -or $procQueryTimeoutInt -gt 15000) {
        Fail-Guard 'GUARD_INVALID_PROCESS_QUERY_TIMEOUT' '-ProcessQueryTimeoutMs must be 200..15000'
    }

    $runResult = Invoke-GuardedTwoPhaseRun `
        -RepoRoot $repoRoot `
        -FixtureLabel $FixtureLabel `
        -Mode $Mode `
        -Label $Label `
        -OutDir $OutDir `
        -SampleIntervalMs $sampleIntervalInt `
        -MaxSamples $maxSamplesInt `
        -MaxWindows $maxWindowsInt `
        -OpenTimeoutSec $openTimeoutInt `
        -DriverTimeoutSec $driverTimeoutInt `
        -GateTimeoutSec $gateTimeoutInt `
        -CloseTimeoutSec $closeTimeoutInt `
        -ObserverTimeoutMs $obsTimeoutInt `
        -ProcessQueryTimeoutMs $procQueryTimeoutInt `
        -DryRun ([bool]$DryRun)

    Write-Output ($runResult.Receipt | ConvertTo-Json -Depth 12)
    exit ([int]$runResult.ExitCode)
} catch {
    $failOut = [ordered]@{
        dry_run = [bool]$DryRun
        ok      = $false
        verdict = 'ERROR'
        error   = $script:GuardErrorCode
        message = $script:GuardErrorMsg
    }
    Write-Output ($failOut | ConvertTo-Json -Compress)
    exit 1
}
