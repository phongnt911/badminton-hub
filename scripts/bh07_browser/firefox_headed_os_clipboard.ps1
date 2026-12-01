param(
    [string]$Mode = '',
    [string]$Label = 'os-clipboard',
    [string]$OutDir = '.build/bh07-firefox-headed-os-clipboard',
    [string]$SampleIntervalMs = '500',
    [string]$MaxSamples = '360',
    [string]$MaxWindows = '32',
    [string]$OpenTimeoutSeconds = '60',
    [string]$DriverTimeoutSeconds = '180',
    [string]$CloseTimeoutSeconds = '30',
    [string]$ObserverTimeoutMs = '2000',
    [string]$ProcessQueryTimeoutMs = '5000',
    [string]$ClipboardTimeoutMs = '5000',
    [string]$ClipboardPollIntervalMs = '100',
    [string]$Driver = '',
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$UnexpectedArgs = @()
)

$ErrorActionPreference = 'Stop'
$script:GuardErrorCode = 'GUARD_UNEXPECTED_ERROR'
$script:GuardErrorMsg = 'Guard failed: unexpected error'

. (Join-Path $PSScriptRoot 'firefox_headed_common.ps1')

function Import-OsClipboardHarnessHelpers {
    param(
        [string]$GuardedRunPath,
        [string]$TwophasePath
    )
    $specs = @(
        @{
            Path = $GuardedRunPath
            MissingCode = 'GUARD_MISSING_GUARDED_RUN'
            InvalidCode = 'GUARD_INVALID_GUARDED_RUN'
            Label = 'firefox_headed_guarded_run.ps1'
            Functions = @(
                'Test-GuardedLabel', 'Test-StrictGuardedConfig', 'Get-GuardedModeConfigSpec',
                'Test-GuardedObserverSampleSchema', 'Test-GuardedCompleteObserverSample',
                'Test-GuardedPreconditionSample', 'ConvertFrom-GuardedRunCodeOutput',
                'New-GuardedNormalizedDriverResult', 'New-GuardedAbortedDriverOutcome',
                'Write-GuardedNormalizedDriverLog', 'Test-GuardedDriverOutcome'
            )
        },
        @{
            Path = $TwophasePath
            MissingCode = 'GUARD_MISSING_TWOPHASE'
            InvalidCode = 'GUARD_INVALID_TWOPHASE'
            Label = 'firefox_headed_guarded_twophase.ps1'
            Functions = @(
                'Initialize-SingleLinkCheckType', 'Get-WindowsFileLinkCount',
                'Assert-FileSafeSingleLink', 'Write-HandoffFileExclusiveNoAlias',
                'Resolve-GuardedNonReparseLeafFile', 'Test-PositiveFiniteNumber',
                'Invoke-GuardedRunCodeStage', 'New-UnrunPhaseReceipt'
            )
        }
    )

    foreach ($spec in $specs) {
        if (-not (Test-Path -LiteralPath $spec.Path -PathType Leaf)) {
            Fail-Guard $spec.MissingCode "$($spec.Label) not found"
        }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($spec.Path, [ref]$tokens, [ref]$errors)
        if ($errors -and $errors.Count -gt 0) {
            Fail-Guard $spec.InvalidCode "$($spec.Label) failed AST parse"
        }
        $defs = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and ($spec.Functions -contains $node.Name)
        }, $true)
        $found = @($defs | ForEach-Object { $_.Name })
        foreach ($fn in $spec.Functions) {
            if ($found -notcontains $fn) {
                Fail-Guard 'GUARD_MISSING_HELPER' "missing helper '$fn' in $($spec.Label)"
            }
        }
        foreach ($def in $defs) {
            $fnText = $def.Extent.Text -replace '^\s*function\s+', 'function script:'
            . ([scriptblock]::Create($fnText))
        }
    }
}

function Initialize-OsClipboardWin32Type {
    if (-not ('Bh07OsClipboard.Win32Clipboard' -as [type])) {
        $src = @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace Bh07OsClipboard {
    public static class Win32Clipboard {
        private const uint CF_UNICODETEXT = 13;
        private const uint GMEM_MOVEABLE = 0x0002;

        [DllImport("user32.dll")]
        public static extern uint GetClipboardSequenceNumber();

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool OpenClipboard(IntPtr hWndNewOwner);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CloseClipboard();

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool EmptyClipboard();

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsClipboardFormatAvailable(uint format);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr GetClipboardData(uint uFormat);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GlobalLock(IntPtr hMem);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GlobalUnlock(IntPtr hMem);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GlobalFree(IntPtr hMem);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern UIntPtr GlobalSize(IntPtr hMem);

        private static void OpenWithRetry(int maxWaitMs) {
            int waited = 0;
            while (!OpenClipboard(IntPtr.Zero)) {
                int err = Marshal.GetLastWin32Error();
                if (waited >= maxWaitMs) {
                    throw new Win32Exception(err, "OpenClipboard failed");
                }
                Thread.Sleep(15);
                waited += 15;
            }
        }

        public static string GetText() {
            OpenWithRetry(300);
            try {
                if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
                    return null;
                }
                IntPtr hData = GetClipboardData(CF_UNICODETEXT);
                if (hData == IntPtr.Zero) {
                    int err = Marshal.GetLastWin32Error();
                    if (err != 0) {
                        throw new Win32Exception(err, "GetClipboardData failed");
                    }
                    return null;
                }
                ulong byteSize = GlobalSize(hData).ToUInt64();
                int charCap = (int)Math.Min(byteSize / 2UL, (ulong)int.MaxValue);
                if (charCap <= 0) {
                    return string.Empty;
                }
                IntPtr ptr = GlobalLock(hData);
                if (ptr == IntPtr.Zero) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalLock failed");
                }
                try {
                    string raw = Marshal.PtrToStringUni(ptr, charCap);
                    int nulIdx = raw.IndexOf('\0');
                    return nulIdx >= 0 ? raw.Substring(0, nulIdx) : raw;
                } finally {
                    GlobalUnlock(hData);
                }
            } finally {
                CloseClipboard();
            }
        }

        public static void SetText(string text) {
            if (text == null) {
                throw new ArgumentNullException("text");
            }
            byte[] utf16 = Encoding.Unicode.GetBytes(text + "\0");
            OpenWithRetry(300);
            try {
                if (!EmptyClipboard()) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "EmptyClipboard failed");
                }
                IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)utf16.Length);
                if (hMem == IntPtr.Zero) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalAlloc failed");
                }
                bool ownershipTransferred = false;
                try {
                    IntPtr ptr = GlobalLock(hMem);
                    if (ptr == IntPtr.Zero) {
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalLock failed");
                    }
                    try {
                        Marshal.Copy(utf16, 0, ptr, utf16.Length);
                    } finally {
                        GlobalUnlock(hMem);
                    }
                    if (SetClipboardData(CF_UNICODETEXT, hMem) == IntPtr.Zero) {
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "SetClipboardData failed");
                    }
                    ownershipTransferred = true;
                } finally {
                    if (!ownershipTransferred) {
                        GlobalFree(hMem);
                    }
                }
            } finally {
                CloseClipboard();
            }
        }

        public static void Clear() {
            OpenWithRetry(400);
            try {
                if (!EmptyClipboard()) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "EmptyClipboard failed");
                }
            } finally {
                CloseClipboard();
            }
        }
    }
}
'@
        Add-Type -TypeDefinition $src -Language CSharp | Out-Null
    }
}

function Get-DefaultOsClipboardOps {
    Initialize-OsClipboardWin32Type
    return [ordered]@{
        GetText = { [Bh07OsClipboard.Win32Clipboard]::GetText() }
        SetText = { param([string]$Value) [Bh07OsClipboard.Win32Clipboard]::SetText($Value) }
        Clear   = { [Bh07OsClipboard.Win32Clipboard]::Clear() }
        GetSeq  = { [uint64]([Bh07OsClipboard.Win32Clipboard]::GetClipboardSequenceNumber()) }
    }
}

function Read-ExpectedReceiverConfig {
    param(
        [string]$RepoRoot,
        [bool]$AllowMissing = $false
    )
    $relPath = '.build/web-lifecycle-20261113/copy-qr-private-expected.json'
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $buildDir = [System.IO.Path]::GetFullPath((Join-Path $canonRepo '.build'))
    $lcDir = [System.IO.Path]::GetFullPath((Join-Path $buildDir 'web-lifecycle-20261113'))
    $targetFull = [System.IO.Path]::GetFullPath((Join-Path $lcDir 'copy-qr-private-expected.json'))

    if (Test-Path -LiteralPath $buildDir) {
        $bItem = Get-Item -LiteralPath $buildDir -Force
        if (($bItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $bItem.LinkTarget) -or (-not $bItem.PSIsContainer)) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' '.build must be a real non-reparse directory'
        }
    } elseif ($AllowMissing) {
        return [ordered]@{ present = $false; rel_forward = $relPath; sha256 = $null; data = $null }
    } else {
        Fail-Guard 'GUARD_MISSING_EXPECTED_RECEIVER' '.build directory missing for copy-qr-private-expected.json'
    }

    if (Test-Path -LiteralPath $lcDir) {
        $lcItem = Get-Item -LiteralPath $lcDir -Force
        if (($lcItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $lcItem.LinkTarget) -or (-not $lcItem.PSIsContainer)) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' '.build/web-lifecycle-20261113 must be a real non-reparse directory'
        }
    } elseif ($AllowMissing) {
        return [ordered]@{ present = $false; rel_forward = $relPath; sha256 = $null; data = $null }
    } else {
        Fail-Guard 'GUARD_MISSING_EXPECTED_RECEIVER' '.build/web-lifecycle-20261113 missing for copy-qr-private-expected.json'
    }

    if (-not (Test-Path -LiteralPath $targetFull)) {
        if ($AllowMissing) {
            return [ordered]@{ present = $false; rel_forward = $relPath; sha256 = $null; data = $null }
        }
        Fail-Guard 'GUARD_MISSING_EXPECTED_RECEIVER' 'copy-qr-private-expected.json not found'
    }

    $canonFile = Assert-FileSafeSingleLink -FilePath $targetFull -ExpectedDirFull $lcDir -ErrorCode 'GUARD_INVALID_EXPECTED_RECEIVER'
    $bytes = $null
    $rawText = $null
    try {
        $bytes = [System.IO.File]::ReadAllBytes($canonFile)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json cannot contain UTF-8 BOM'
        }
        $rawText = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    } catch {
        Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json unreadable or invalid UTF-8'
    }

    $parsed = $null
    try {
        $jsonOpts = [System.Text.Json.JsonDocumentOptions]::new()
        $jsonOpts.MaxDepth = 16
        $doc = [System.Text.Json.JsonDocument]::Parse($rawText, $jsonOpts)
        try {
            if ($doc.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
                Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json must be a JSON object'
            }
            $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($prop in $doc.RootElement.EnumerateObject()) {
                if (-not $names.Add($prop.Name)) {
                    Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json contains duplicate keys'
                }
            }
        } finally {
            $doc.Dispose()
        }
        $parsed = $rawText | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    } catch {
        if ($_.Exception.Message -like 'REPRO_GUARD:*') { throw }
        Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json failed strict JSON validation'
    }

    $reqKeys = @('bank_code', 'account_number', 'account_name', 'reference')
    if ($null -eq $parsed -or ($parsed -isnot [System.Collections.IDictionary]) -or $parsed.Count -ne $reqKeys.Count) {
        Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'copy-qr-private-expected.json keys mismatch'
    }
    $cleanData = [ordered]@{}
    foreach ($k in $reqKeys) {
        if (-not $parsed.Contains($k)) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' "copy-qr-private-expected.json missing key $k"
        }
        $v = $parsed[$k]
        if (($v -isnot [string]) -or [string]::IsNullOrWhiteSpace($v) -or $v.Contains([char]0)) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' "copy-qr-private-expected.json invalid value for $k"
        }
        $cleanData[$k] = [string]$v
    }

    return [ordered]@{
        present     = $true
        rel_forward = $relPath
        sha256      = (Get-BytesSha256Hex -Bytes $bytes)
        data        = $cleanData
    }
}

function New-OsClipboardStepDriverBytes {
    param(
        [byte[]]$TemplateBytes,
        [string]$Step,
        [System.Collections.IDictionary]$ExpectedReceiver = $null,
        $ExpectedDocTimeOrigin = $null
    )
    if ($null -eq $TemplateBytes -or $TemplateBytes.Length -eq 0) {
        Fail-Guard 'GUARD_INVALID_SCENARIO_TEMPLATE' 'scenario template cannot be empty'
    }
    if ($TemplateBytes.Length -ge 3 -and $TemplateBytes[0] -eq 0xEF -and $TemplateBytes[1] -eq 0xBB -and $TemplateBytes[2] -eq 0xBF) {
        Fail-Guard 'GUARD_INVALID_SCENARIO_TEMPLATE' 'scenario template cannot have UTF-8 BOM'
    }

    $utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
    $tplText = $utf8Strict.GetString($TemplateBytes)
    $tplNorm = $tplText.Replace("`r`n", "`n")

    $stepAnchor = "const STEP = 'cohost_copy';"
    $recvAnchor = 'const EXPECTED_RECEIVER = null;'
    $docAnchor = 'const EXPECTED_DOC_TIME_ORIGIN = null;'

    foreach ($anchor in @($stepAnchor, $recvAnchor, $docAnchor)) {
        $idx1 = $tplNorm.IndexOf($anchor, [System.StringComparison]::Ordinal)
        if ($idx1 -lt 0) {
            Fail-Guard 'GUARD_INVALID_SCENARIO_TEMPLATE' "scenario template missing required constant anchor"
        }
        $idx2 = $tplNorm.IndexOf($anchor, $idx1 + $anchor.Length, [System.StringComparison]::Ordinal)
        if ($idx2 -ge 0) {
            Fail-Guard 'GUARD_INVALID_SCENARIO_TEMPLATE' "scenario template contains duplicate constant anchor"
        }
    }

    $outText = $tplNorm
    if ($Step -ceq 'cohost_copy') {
        # Keep exact anchors for cohost_copy
    } elseif ($Step -ceq 'guest_copy_account') {
        if ($null -eq $ExpectedReceiver) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'ExpectedReceiver required for guest_copy_account'
        }
        $orderedRecv = [ordered]@{
            bank_code      = [string]$ExpectedReceiver['bank_code']
            account_number = [string]$ExpectedReceiver['account_number']
            account_name   = [string]$ExpectedReceiver['account_name']
            reference      = [string]$ExpectedReceiver['reference']
        }
        $recvJson = $orderedRecv | ConvertTo-Json -Depth 2 -Compress
        if ([string]::IsNullOrWhiteSpace($recvJson) -or (-not $recvJson.StartsWith('{')) -or (-not $recvJson.EndsWith('}')) -or ($recvJson -match '[\r\n]') -or $recvJson.Contains('###')) {
            Fail-Guard 'GUARD_INVALID_EXPECTED_RECEIVER' 'serialized expected receiver JSON invalid'
        }
        $outText = $outText.Replace($stepAnchor, "const STEP = 'guest_copy_account';")
        $outText = $outText.Replace($recvAnchor, "const EXPECTED_RECEIVER = $recvJson;")
    } elseif ($Step -ceq 'guest_copy_reference') {
        if (-not (Test-PositiveFiniteNumber -Val $ExpectedDocTimeOrigin)) {
            Fail-Guard 'STEP2_DOCUMENT_ORIGIN_INVALID' 'ExpectedDocTimeOrigin must be positive finite number'
        }
        $docLiteral = ([double]$ExpectedDocTimeOrigin).ToString('G17', [System.Globalization.CultureInfo]::InvariantCulture)
        $outText = $outText.Replace($stepAnchor, "const STEP = 'guest_copy_reference';")
        $outText = $outText.Replace($docAnchor, "const EXPECTED_DOC_TIME_ORIGIN = $docLiteral;")
    } else {
        Fail-Guard 'GUARD_INVALID_STEP' "unsupported step '$Step'"
    }

    $outBytes = $utf8Strict.GetBytes($outText)
    return [ordered]@{
        bytes  = $outBytes
        text   = $outText
        sha256 = (Get-BytesSha256Hex -Bytes $outBytes)
    }
}

function Test-CohostClipboardOracle {
    param([string]$Text)
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $rawBytes = if ($null -eq $Text) { [byte[]]@() } else { $utf8.GetBytes($Text) }
    $sha12 = (Get-BytesSha256Hex -Bytes $rawBytes).Substring(0, 12)
    $charLen = if ($null -eq $Text) { 0 } else { $Text.Length }

    if ([string]::IsNullOrEmpty($Text)) {
        return [ordered]@{
            oracle_ok              = $false
            oracle_error           = 'CLIPBOARD_EMPTY'
            title_matched          = $false
            counts_matched         = $false
            private_finance_absent = $false
            forbidden_match_count  = 0
            clipboard_length       = $charLen
            clipboard_sha256_12    = $sha12
        }
    }

    $titleMatched = $Text.Contains('UI Flow Session published to complete', [System.StringComparison]::Ordinal)

    $peopleEmoji = [char]::ConvertFromUtf32(0x1F465)
    $countsCore = 'C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't: 2 ' + [char]0x00B7 + ' V' + [char]0x1EAF + 'ng: 0 ' + [char]0x00B7 + ' ' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2'
    $countsPattern = "(?m)^(?:$peopleEmoji )?$countsCore[ \t]*\r?$"
    $countsMatched = [regex]::IsMatch($Text, $countsPattern)

    $ci = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $cs = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $forbiddenSpecs = @(
        @{ Pat = 'vn[d\u0111]'; Opt = $ci },
        @{ Pat = '200,?000'; Opt = $cs },
        @{ Pat = '100,?000'; Opt = $cs },
        @{ Pat = 'T\u00e0i ch\u00ednh t\u1ed5ng h\u1ee3p'; Opt = $ci },
        @{ Pat = 'T\u1ed5ng chi ph\u00ed'; Opt = $ci },
        @{ Pat = 'T\u1ed5ng ph\u1ea3i thu'; Opt = $ci },
        @{ Pat = '\u0110\u00e3 thu'; Opt = $ci },
        @{ Pat = 'C\u00f2n ph\u1ea3i thu'; Opt = $ci },
        @{ Pat = 'Ph\u1ea3i tr\u1ea3'; Opt = $ci },
        @{ Pat = 'C\u00f2n l\u1ea1i'; Opt = $ci },
        @{ Pat = 'S\u1ed1 ti\u1ec1n'; Opt = $ci },
        @{ Pat = 'Ng\u00e2n h\u00e0ng'; Opt = $ci },
        @{ Pat = 'S\u1ed1 t\u00e0i kho\u1ea3n'; Opt = $ci },
        @{ Pat = 'Ch\u1ee7 t\u00e0i kho\u1ea3n'; Opt = $ci },
        @{ Pat = 'N\u1ed9i dung'; Opt = $ci },
        @{ Pat = 'Chuy\u1ec3n kho\u1ea3n'; Opt = $ci },
        @{ Pat = 'vietqr'; Opt = $ci },
        @{ Pat = 'S\u1ed1 \u0111i\u1ec7n tho\u1ea1i'; Opt = $ci },
        @{ Pat = 'S\u0110T'; Opt = $ci },
        @{ Pat = '@'; Opt = $cs },
        @{ Pat = '\b0[0-9]{8,10}\b'; Opt = $cs },
        @{ Pat = '\+[0-9]{8,15}\b'; Opt = $cs },
        @{ Pat = 'Member A'; Opt = $ci },
        @{ Pat = 'Guest A'; Opt = $ci },
        @{ Pat = 'membera|guesta|cohosta|ownera'; Opt = $ci }
    )

    $forbiddenMatches = 0
    foreach ($spec in $forbiddenSpecs) {
        if ([regex]::IsMatch($Text, $spec.Pat, $spec.Opt)) {
            $forbiddenMatches++
        }
    }
    $privateAbsent = ($forbiddenMatches -eq 0)

    $oracleOk = $titleMatched -and $countsMatched -and $privateAbsent
    $oracleError = if (-not $titleMatched) {
        'COHOST_TITLE_MISSING'
    } elseif (-not $countsMatched) {
        'COHOST_COUNTS_MISMATCH'
    } elseif (-not $privateAbsent) {
        'COHOST_FORBIDDEN_CONTENT'
    } else {
        $null
    }

    return [ordered]@{
        oracle_ok              = $oracleOk
        oracle_error           = $oracleError
        title_matched          = $titleMatched
        counts_matched         = $countsMatched
        private_finance_absent = $privateAbsent
        forbidden_match_count  = $forbiddenMatches
        clipboard_length       = $charLen
        clipboard_sha256_12    = $sha12
    }
}

function Test-GuestClipboardOracle {
    param(
        [string]$ActualText,
        [string]$ExpectedText
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $actualBytes = if ($null -eq $ActualText) { [byte[]]@() } else { $utf8.GetBytes($ActualText) }
    $expectedBytes = $utf8.GetBytes($ExpectedText)

    # Exact ordinal comparison: NO trim and NO CRLF normalization
    $exactEqual = [string]::Equals($ActualText, $ExpectedText, [System.StringComparison]::Ordinal)
    $actualSha12 = (Get-BytesSha256Hex -Bytes $actualBytes).Substring(0, 12)
    $expectedSha12 = (Get-BytesSha256Hex -Bytes $expectedBytes).Substring(0, 12)

    return [ordered]@{
        oracle_ok           = $exactEqual
        oracle_error        = if ($exactEqual) { $null } else { 'CLIPBOARD_VALUE_MISMATCH' }
        exact_equal         = $exactEqual
        comparison_rule     = 'exact_ordinal_no_trim_no_crlf_normalization'
        clipboard_length    = if ($null -eq $ActualText) { 0 } else { $ActualText.Length }
        clipboard_sha256_12 = $actualSha12
        expected_length     = $ExpectedText.Length
        expected_sha256_12  = $expectedSha12
    }
}

function Test-OsClipboardDriverPayload {
    param(
        $ParsedObject,
        [string]$ExpectedStep,
        $ExpectedDocTimeOrigin = $null
    )
    if ($null -eq $ParsedObject -or ($ParsedObject -isnot [System.Collections.IDictionary])) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
    }
    if ((-not $ParsedObject.Contains('ok')) -or ($ParsedObject['ok'] -isnot [bool]) -or ($ParsedObject['ok'] -ne $true)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
    }
    if ((-not $ParsedObject.Contains('step')) -or ($ParsedObject['step'] -isnot [string]) -or ($ParsedObject['step'] -cne $ExpectedStep)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
    }
    if ((-not $ParsedObject.Contains('copy_clicked')) -or ($ParsedObject['copy_clicked'] -isnot [bool]) -or ($ParsedObject['copy_clicked'] -ne $true)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
    }
    if ((-not $ParsedObject.Contains('document_time_origin')) -or (-not (Test-PositiveFiniteNumber -Val $ParsedObject['document_time_origin']))) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
    }
    $docOrigin = [double]$ParsedObject['document_time_origin']
    if ($ExpectedStep -ceq 'guest_copy_reference') {
        if (-not (Test-PositiveFiniteNumber -Val $ExpectedDocTimeOrigin)) {
            return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null }
        }
        if ($docOrigin -ne [double]$ExpectedDocTimeOrigin) {
            return [ordered]@{ valid = $false; error = 'DOCUMENT_CHANGED'; document_time_origin = $docOrigin }
        }
    }
    return [ordered]@{
        valid                = $true
        error                = $null
        document_time_origin = $docOrigin
    }
}

function New-UnrunClipboardBlock {
    return [ordered]@{
        attempted                     = $false
        sentinel_armed                = $false
        sentinel_sha256_12            = $null
        sequence_before               = $null
        sequence_after                = $null
        sequence_delta                = $null
        sequence_delta_is_one         = $null
        poll_timed_out                = $false
        clipboard_changed_from_sentinel = $false
        oracle_ok                     = $false
        oracle_error                  = $null
        clipboard_length              = $null
        clipboard_sha256_12           = $null
    }
}

function New-UnrunOsClipboardStepReceipt {
    param(
        [string]$StepName,
        [string]$DriverRelForward,
        $DriverSha256,
        [string[]]$RunCodeArgv,
        $PreconditionSample = $null,
        $PreconditionCheck = $null,
        [string]$Verdict = 'NOT_RUN',
        $CaseError = $null
    )
    $phaseRec = New-UnrunPhaseReceipt `
        -PhaseName $StepName `
        -DriverRelForward $DriverRelForward `
        -DriverSha256 $DriverSha256 `
        -RunCodeArgv $RunCodeArgv `
        -Mode 'precondition' `
        -PreconditionSample $PreconditionSample `
        -PreconditionCheck $PreconditionCheck `
        -Verdict $Verdict `
        -CaseError $CaseError
    $phaseRec['step'] = $StepName
    $phaseRec['clipboard'] = New-UnrunClipboardBlock
    return $phaseRec
}

function Invoke-OsClipboardStep {
    param(
        [string]$StepName,
        [string]$RepoRoot,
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
        [int]$ClipboardTimeoutMs,
        [int]$ClipboardPollIntervalMs,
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
        [string]$NpxExe,
        [hashtable]$ClipOps,
        [string]$ExpectedGuestValue = $null,
        $ExpectedDocTimeOrigin = $null,
        [hashtable]$TouchState = $null
    )

    $clipBlock = New-UnrunClipboardBlock
    $sentinel = 'bh07-clip-sentinel-' + ([guid]::NewGuid().ToString('N').Substring(0, 16))
    $clipBlock['sentinel_sha256_12'] = (Get-TextSha256Hex -Text $sentinel).Substring(0, 12)

    try {
        if ($null -ne $TouchState) { $TouchState['Touched'] = $true }
        & $ClipOps.SetText $sentinel
        $readBack = & $ClipOps.GetText
        if (-not [string]::Equals($readBack, $sentinel, [System.StringComparison]::Ordinal)) {
            $stepRec = New-UnrunOsClipboardStepReceipt -StepName $StepName -DriverRelForward $DriverInfo.rel_forward -DriverSha256 $DriverInfo.sha256 -RunCodeArgv $RunCodeArgv -PreconditionSample $PreconditionSample -PreconditionCheck $PreconditionCheck -Verdict 'ERROR' -CaseError 'CLIPBOARD_SENTINEL_VERIFY_FAILED'
            $stepRec['clipboard'] = $clipBlock
            return [ordered]@{
                step_verdict            = 'ERROR'
                case_error              = 'CLIPBOARD_SENTINEL_VERIFY_FAILED'
                collection_ok           = $false
                run_invalid_occluded    = $false
                cleanup_ok              = $true
                cleanup_error           = $null
                pid_ambiguous           = $false
                pid_reused              = $false
                pids_capped             = $false
                updated_tracked_pid_map = $TrackedPidMap
                active_pids             = $ActivePids
                document_time_origin    = $null
                step_receipt            = $stepRec
            }
        }
        $seqBefore = [uint64](& $ClipOps.GetSeq)
        $clipBlock['sentinel_armed'] = $true
        $clipBlock['sequence_before'] = $seqBefore
    } catch {
        $stepRec = New-UnrunOsClipboardStepReceipt -StepName $StepName -DriverRelForward $DriverInfo.rel_forward -DriverSha256 $DriverInfo.sha256 -RunCodeArgv $RunCodeArgv -PreconditionSample $PreconditionSample -PreconditionCheck $PreconditionCheck -Verdict 'ERROR' -CaseError 'CLIPBOARD_PRE_STEP_FAILED'
        $stepRec['clipboard'] = $clipBlock
        return [ordered]@{
            step_verdict            = 'ERROR'
            case_error              = 'CLIPBOARD_PRE_STEP_FAILED'
            collection_ok           = $false
            run_invalid_occluded    = $false
            cleanup_ok              = $true
            cleanup_error           = $null
            pid_ambiguous           = $false
            pid_reused              = $false
            pids_capped             = $false
            updated_tracked_pid_map = $TrackedPidMap
            active_pids             = $ActivePids
            document_time_origin    = $null
            step_receipt            = $stepRec
        }
    }

    $stageRes = Invoke-GuardedRunCodeStage `
        -PhaseTag 'phase2' `
        -PhaseName $StepName `
        -RepoRoot $RepoRoot `
        -Mode 'precondition' `
        -SessionName $SessionName `
        -CfgRelForward $CfgRelForward `
        -DriverInfo $DriverInfo `
        -RunCodeArgv $RunCodeArgv `
        -DriverLogFullPath $DriverLogFullPath `
        -DriverLogRelForward $DriverLogRelForward `
        -PreconditionSample $PreconditionSample `
        -PreconditionCheck $PreconditionCheck `
        -SampleIntervalMs $SampleIntervalMs `
        -MaxSamples $MaxSamples `
        -MaxWindows $MaxWindows `
        -DriverTimeoutSec $DriverTimeoutSec `
        -ObserverTimeoutMs $ObserverTimeoutMs `
        -ProcessQueryTimeoutMs $ProcessQueryTimeoutMs `
        -OpenStartedUtc $OpenStartedUtc `
        -BeforeProcs $BeforeProcs `
        -ExpectedCacheRoot $ExpectedCacheRoot `
        -OwnedLauncherMap $OwnedLauncherMap `
        -TrackedPidMap $TrackedPidMap `
        -ActivePids $ActivePids `
        -GetProcsBlock $GetProcsBlock `
        -RunObsBlock $RunObsBlock `
        -TrackLauncherBlock $TrackLauncherBlock `
        -CleanupTrack $CleanupTrack `
        -InjectedCliRunner $InjectedCliRunner `
        -InjectedStartRunCodeProcess $InjectedStartRunCodeProcess `
        -NpxExe $NpxExe

    $stepReceipt = $stageRes.phase_receipt
    $stepReceipt['step'] = $StepName
    $stepReceipt['clipboard'] = $clipBlock

    $stepVerdict = $stageRes.stage_verdict
    $stepCaseError = $stageRes.case_error
    if ($stepCaseError -ceq 'PHASE2_PRECONDITION_FAILED') {
        $stepCaseError = 'PRECONDITION_FAILED'
        $stepReceipt['case_error'] = 'PRECONDITION_FAILED'
    }

    if ($stepVerdict -cne 'PASS') {
        if ($null -ne $stageRes.parsed_fail_object -and ($stageRes.parsed_fail_object -is [System.Collections.IDictionary]) -and $stageRes.parsed_fail_object.Contains('error_code')) {
            $failCode = $stageRes.parsed_fail_object['error_code']
            if ($failCode -ceq 'DOCUMENT_CHANGED' -or $failCode -ceq 'UNEXPECTED_URL') {
                $stepCaseError = [string]$failCode
                $stepReceipt['driver_error'] = [string]$failCode
                $stepReceipt['case_error'] = [string]$failCode
            }
        }
        return [ordered]@{
            step_verdict            = $stepVerdict
            case_error              = $stepCaseError
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $stageRes.pid_ambiguous
            pid_reused              = $stageRes.pid_reused
            pids_capped             = $stageRes.pids_capped
            updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
            active_pids             = $stageRes.active_pids
            document_time_origin    = $null
            step_receipt            = $stepReceipt
        }
    }

    $payloadCheck = Test-OsClipboardDriverPayload -ParsedObject $stageRes.parsed_object -ExpectedStep $StepName -ExpectedDocTimeOrigin $ExpectedDocTimeOrigin
    if (-not $payloadCheck.valid) {
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['driver_error'] = $payloadCheck.error
        $stepReceipt['case_error'] = $payloadCheck.error
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = $payloadCheck.error
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $stageRes.pid_ambiguous
            pid_reused              = $stageRes.pid_reused
            pids_capped             = $stageRes.pids_capped
            updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
            active_pids             = $stageRes.active_pids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    # Poll OS clipboard until different from sentinel or deadline expires
    $clipBlock['attempted'] = $true
    $clipDeadline = [datetime]::UtcNow.AddMilliseconds($ClipboardTimeoutMs)
    $clipReadErr = $false
    $clipText = $null
    $changedFromSentinel = $false
    $pollTimedOut = $false

    while ($true) {
        try {
            $curVal = & $ClipOps.GetText
            $clipReadErr = $false
            $clipText = $curVal
            if ($null -ne $curVal -and ($curVal -is [string]) -and $curVal.Length -gt 0 -and (-not [string]::Equals($curVal, $sentinel, [System.StringComparison]::Ordinal))) {
                $changedFromSentinel = $true
                break
            }
        } catch {
            $clipReadErr = $true
        }
        if ([datetime]::UtcNow -ge $clipDeadline) {
            $pollTimedOut = $true
            break
        }
        $remMs = [int]([Math]::Max(1, ($clipDeadline - [datetime]::UtcNow).TotalMilliseconds))
        Start-Sleep -Milliseconds ([Math]::Min($ClipboardPollIntervalMs, $remMs))
    }

    $seqAfter = $null
    try {
        $seqAfter = [uint64](& $ClipOps.GetSeq)
    } catch {
        $clipReadErr = $true
    }
    $seqDelta = if ($null -ne $seqAfter) {
        [uint64](([uint64]$seqAfter - [uint64]$clipBlock['sequence_before']) -band 0xFFFFFFFFUL)
    } else {
        $null
    }

    $clipBlock['sequence_after'] = $seqAfter
    $clipBlock['sequence_delta'] = $seqDelta
    $clipBlock['sequence_delta_is_one'] = if ($null -ne $seqDelta) { ($seqDelta -eq 1UL) } else { $null }
    $clipBlock['poll_timed_out'] = $pollTimedOut
    $clipBlock['clipboard_changed_from_sentinel'] = $changedFromSentinel

    if ($clipReadErr) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_READ_FAILED'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_READ_FAILED'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_READ_FAILED'
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $stageRes.pid_ambiguous
            pid_reused              = $stageRes.pid_reused
            pids_capped             = $stageRes.pids_capped
            updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
            active_pids             = $stageRes.active_pids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    if (-not $changedFromSentinel) {
        $notWrittenErr = if ([string]::Equals($clipText, $sentinel, [System.StringComparison]::Ordinal)) {
            'CLIPBOARD_NOT_WRITTEN'
        } else {
            'CLIPBOARD_EMPTY'
        }
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = $notWrittenErr
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = $notWrittenErr
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = $notWrittenErr
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $stageRes.pid_ambiguous
            pid_reused              = $stageRes.pid_reused
            pids_capped             = $stageRes.pids_capped
            updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
            active_pids             = $stageRes.active_pids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    $oracleRes = if ($StepName -ceq 'cohost_copy') {
        Test-CohostClipboardOracle -Text $clipText
    } else {
        Test-GuestClipboardOracle -ActualText $clipText -ExpectedText $ExpectedGuestValue
    }

    foreach ($okKey in $oracleRes.Keys) {
        $clipBlock[$okKey] = $oracleRes[$okKey]
    }

    if (-not $oracleRes['oracle_ok']) {
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = $oracleRes['oracle_error']
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = $oracleRes['oracle_error']
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $stageRes.pid_ambiguous
            pid_reused              = $stageRes.pid_reused
            pids_capped             = $stageRes.pids_capped
            updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
            active_pids             = $stageRes.active_pids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    return [ordered]@{
        step_verdict            = 'PASS'
        case_error              = $null
        collection_ok           = $stageRes.collection_ok
        run_invalid_occluded    = $stageRes.run_invalid_occluded
        cleanup_ok              = $stageRes.cleanup_ok
        cleanup_error           = $stageRes.cleanup_error
        pid_ambiguous           = $stageRes.pid_ambiguous
        pid_reused              = $stageRes.pid_reused
        pids_capped             = $stageRes.pids_capped
        updated_tracked_pid_map = $stageRes.updated_tracked_pid_map
        active_pids             = $stageRes.active_pids
        document_time_origin    = $payloadCheck.document_time_origin
        step_receipt            = $stepReceipt
    }
}

function Invoke-OsClipboardRun {
    param(
        [string]$RepoRoot,
        [string]$Mode,
        [string]$Label,
        [string]$OutDir,
        [int]$SampleIntervalMs,
        [int]$MaxSamples,
        [int]$MaxWindows,
        [int]$OpenTimeoutSec,
        [int]$DriverTimeoutSec,
        [int]$CloseTimeoutSec,
        [int]$ObserverTimeoutMs,
        [int]$ProcessQueryTimeoutMs = 5000,
        [int]$ClipboardTimeoutMs = 5000,
        [int]$ClipboardPollIntervalMs = 100,
        [bool]$DryRun = $false,
        [scriptblock]$InjectedCliRunner = $null,
        [scriptblock]$InjectedStartRunCodeProcess = $null,
        [scriptblock]$InjectedProcessSnapshot = $null,
        [object]$InjectedSnapshotState = $null,
        [scriptblock]$InjectedObserverRunner = $null,
        [hashtable]$InjectedClipboardOps = $null
    )

    if ([string]::IsNullOrWhiteSpace($Mode)) {
        Fail-Guard 'GUARD_MISSING_MODE' '-Mode is required (cohost_copy or guest_qr)'
    }
    if ($Mode -cne 'cohost_copy' -and $Mode -cne 'guest_qr') {
        Fail-Guard 'GUARD_INVALID_MODE' '-Mode must be strictly cohost_copy or guest_qr'
    }
    if (-not (Test-GuardedLabel -Label $Label)) {
        Fail-Guard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40}'
    }

    $invocationId = ([guid]::NewGuid().ToString('N')).Substring(0, 12)
    $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $true

    $fixedObserverRel = 'scripts/bh07_browser/firefox_native_window_observer.ps1'
    $resolvedObserverPath = Resolve-GuardedNonReparseLeafFile -RepoRoot $RepoRoot -RelPath $fixedObserverRel -ErrorCode 'GUARD_MISSING_OBSERVER' -LabelForError 'fixed observer script'

    $fixedTemplateRel = 'scripts/bh07_browser/web_copy_os_clipboard_scenario.js'
    $resolvedTemplatePath = Resolve-GuardedNonReparseLeafFile -RepoRoot $RepoRoot -RelPath $fixedTemplateRel -ErrorCode 'GUARD_MISSING_SCENARIO_TEMPLATE' -LabelForError 'fixed web_copy_os_clipboard_scenario.js'
    $tplBytesPinned = [System.IO.File]::ReadAllBytes($resolvedTemplatePath)
    $tplSha256 = Get-BytesSha256Hex -Bytes $tplBytesPinned

    # Validate template anchors early even in DryRun
    $null = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'cohost_copy'

    $expectedReceiverInfo = $null
    if ($Mode -ceq 'guest_qr') {
        $expectedReceiverInfo = Read-ExpectedReceiverConfig -RepoRoot $RepoRoot -AllowMissing:$DryRun
    }

    if (-not $DryRun) {
        $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $false
    }
    $runSubDirRel = $outInfo.run_sub_dir_rel_forward
    $runSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($runSubDirRel.Replace('/', '\'))))

    $modeSpec = Get-GuardedModeConfigSpec -Mode 'precondition'
    $modeTag = if ($Mode -ceq 'guest_qr') { 'gqr' } else { 'chc' }
    $sessionName = "bh07-ffclip-$invocationId-$modeTag"
    $runId = "run-$Label-$invocationId"
    $cfgRelForward = "$runSubDirRel/$runId-config.json"
    $receiptRelForward = "$runSubDirRel/guarded-receipt.json"
    $openLogRelForward = "$runSubDirRel/$runId-open.log"
    $closeLogRelForward = "$runSubDirRel/$runId-close.log"

    $step1Name = if ($Mode -ceq 'cohost_copy') { 'cohost_copy' } else { 'guest_copy_account' }
    $step1DriverLeaf = if ($Mode -ceq 'cohost_copy') { "$runId-step1-cohost-copy.js" } else { "$runId-step1-guest-account.js" }
    $step1DriverRelForward = "$runSubDirRel/$step1DriverLeaf"
    $step1DriverLogRelForward = "$runSubDirRel/$runId-step1-driver.log"

    $step2Name = if ($Mode -ceq 'guest_qr') { 'guest_copy_reference' } else { $null }
    $step2DriverLeaf = if ($Mode -ceq 'guest_qr') { "$runId-step2-guest-reference.js" } else { $null }
    $step2DriverRelForward = if ($Mode -ceq 'guest_qr') { "$runSubDirRel/$step2DriverLeaf" } else { $null }
    $step2DriverLogRelForward = if ($Mode -ceq 'guest_qr') { "$runSubDirRel/$runId-step2-driver.log" } else { $null }

    $openArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'open', 'about:blank', '--browser=firefox', '--headed', "--config=$cfgRelForward")
    $step1RunCodeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$step1DriverRelForward")
    $step2RunCodeArgv = if ($Mode -ceq 'guest_qr') {
        @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$step2DriverRelForward")
    } else {
        $null
    }
    $closeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'close')

    $measurementContract = [ordered]@{
        clipboard_level                       = 'windows_os_clipboard'
        browser_permission_grant_used         = $false
        navigator_clipboard_used              = $false
        comparison_rule_guest                 = 'exact_ordinal_no_trim_no_crlf_normalization'
        comparison_rule_cohost                = 'exact_session_title_plus_exact_counts_2_0_2_and_zero_forbidden_patterns'
        sequence_number_api                   = 'user32.dll!GetClipboardSequenceNumber'
        sequence_delta_not_one_interpretation = 'recorded_only_not_auto_concluded'
        operator_host_clipboard_constraint    = 'Host desktop operator must not copy or modify OS clipboard while run is in progress.'
    }

    if ($DryRun) {
        $dryPlan = [ordered]@{
            schema_version               = 1
            mode_type                    = 'os_clipboard'
            dry_run                      = $true
            ok                           = $true
            error                        = $null
            invocation_id                = $invocationId
            label                        = $Label
            mode                         = $Mode
            browser_guard_mode           = 'precondition'
            session                      = $sessionName
            same_session_planned         = ($Mode -ceq 'guest_qr')
            out_dir                      = $outInfo.out_dir_rel_forward
            run_sub_dir                  = $runSubDirRel
            receipt_path                 = $receiptRelForward
            scenario_template_path       = $fixedTemplateRel
            scenario_template_sha256     = $tplSha256
            expected_receiver_path       = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.rel_forward } else { $null }
            expected_receiver_file_present = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.present } else { $null }
            config                       = $modeSpec.config_obj
            config_path                  = $cfgRelForward
            config_sha256                = $modeSpec.config_sha256
            observer_path                = $fixedObserverRel
            open_argv                    = $openArgv
            step1_name                   = $step1Name
            step1_driver_path            = $step1DriverRelForward
            step1_run_code_argv          = $step1RunCodeArgv
            step2_name                   = $step2Name
            step2_driver_path            = $step2DriverRelForward
            step2_run_code_argv          = $step2RunCodeArgv
            close_argv                   = $closeArgv
            measurement_contract         = $measurementContract
            timeouts                     = [ordered]@{
                sample_interval_ms         = $SampleIntervalMs
                max_samples                = $MaxSamples
                max_windows                = $MaxWindows
                open_timeout_sec           = $OpenTimeoutSec
                driver_timeout_sec         = $DriverTimeoutSec
                close_timeout_sec          = $CloseTimeoutSec
                observer_timeout_ms        = $ObserverTimeoutMs
                process_query_timeout_ms   = $ProcessQueryTimeoutMs
                clipboard_timeout_ms       = $ClipboardTimeoutMs
                clipboard_poll_interval_ms = $ClipboardPollIntervalMs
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

    $clipOps = if ($null -ne $InjectedClipboardOps) { $InjectedClipboardOps } else { Get-DefaultOsClipboardOps }

    $cfgFullPath = Join-Path $RepoRoot ($cfgRelForward.Replace('/', '\'))
    Write-Utf8NoBomSafe -FilePath $cfgFullPath -Content $modeSpec.config_json
    Assert-WrittenFileSha256 -FilePath $cfgFullPath -ExpectedSha256 $modeSpec.config_sha256
    if (-not (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgFullPath)) -Mode 'precondition')) {
        Fail-Guard 'GUARD_INVALID_CONFIG' 'written guarded config failed strict schema validation'
    }

    $step1Spec = if ($Mode -ceq 'cohost_copy') {
        New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'cohost_copy'
    } else {
        New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'guest_copy_account' -ExpectedReceiver $expectedReceiverInfo.data
    }
    $step1DriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $runSubDirFull $step1DriverLeaf))
    $step1DriverSha256 = Write-HandoffFileExclusiveNoAlias `
        -TargetPath $step1DriverFullPath `
        -ExpectedDirFull $runSubDirFull `
        -Bytes $step1Spec.bytes `
        -FixtureLabel $Label `
        -ErrorCode 'STEP1_DRIVER_WRITE_FAILED'
    $step1DriverInfo = [ordered]@{
        full_path   = $step1DriverFullPath
        rel_forward = $step1DriverRelForward
        sha256      = $step1DriverSha256
    }

    $openLogFullPath = Join-Path $RepoRoot ($openLogRelForward.Replace('/', '\'))
    $step1DriverLogFullPath = Join-Path $RepoRoot ($step1DriverLogRelForward.Replace('/', '\'))
    $step2DriverLogFullPath = if ($null -ne $step2DriverLogRelForward) { Join-Path $RepoRoot ($step2DriverLogRelForward.Replace('/', '\')) } else { $null }
    $closeLogFullPath = Join-Path $RepoRoot ($closeLogRelForward.Replace('/', '\'))
    $receiptFullPath = Join-Path $RepoRoot ($receiptRelForward.Replace('/', '\'))

    $expectedCacheRoot = Get-ExpectedPlaywrightCacheRoot
    $startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $openExit = $null
    $closeExit = $null
    $caseError = $null
    $cleanupOk = $true
    $cleanupError = $null
    $sessionAttempted = $false
    $clipboardTouchState = @{ Touched = $false }
    $clipboardClearedVerified = $false
    $targetRootPids = @()
    $targetPids = @()
    $pidAmbiguous = $false
    $pidReused = $false
    $pidsCapped = $false

    $anyPreconditionFailed = $false
    $step1ReceiptBlock = New-UnrunOsClipboardStepReceipt -StepName $step1Name -DriverRelForward $step1DriverRelForward -DriverSha256 $step1DriverSha256 -RunCodeArgv $step1RunCodeArgv
    $step2ReceiptBlock = if ($Mode -ceq 'guest_qr') {
        New-UnrunOsClipboardStepReceipt -StepName $step2Name -DriverRelForward $step2DriverRelForward -DriverSha256 $null -RunCodeArgv $step2RunCodeArgv
    } else {
        $null
    }
    $step1Res = $null
    $step2Res = $null
    $documentTimeOriginSame = if ($Mode -ceq 'guest_qr') { 'not_measured' } else { $null }

    $cleanupTrack = @{
        CimTimeoutCount         = 0
        CimUnverifiedStopCount  = 0
        RunCodeKillAttempted    = $false
        RunCodeRootExitVerified = $null
    }

    $currentStepTag = $step1Name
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
        param($StageName, $Pids, $TimeoutMs, $PhaseTagIgnored = '')
        if ($null -ne $InjectedObserverRunner) {
            return (& $InjectedObserverRunner $StageName $Pids $MaxWindows $TimeoutMs $currentStepTag)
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
                $currentStepTag = $step1Name
                $s1AfterOpenSample = & $runObs 'after_open' $targetPids $ObserverTimeoutMs
                $s1AfterOpenComplete = Test-GuardedCompleteObserverSample -Sample $s1AfterOpenSample -ExpectedStage 'after_open'
                $s1PreCheck = Test-GuardedPreconditionSample -Sample $s1AfterOpenSample

                $canRunStep1 = $true
                if ((-not $s1AfterOpenComplete) -or (-not $s1PreCheck.passed)) {
                    $canRunStep1 = $false
                    $anyPreconditionFailed = $true
                    $caseError = 'PRECONDITION_FAILED'
                    $step1ReceiptBlock = New-UnrunOsClipboardStepReceipt -StepName $step1Name -DriverRelForward $step1DriverRelForward -DriverSha256 $step1DriverSha256 -RunCodeArgv $step1RunCodeArgv -PreconditionSample $s1AfterOpenSample -PreconditionCheck $s1PreCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                }

                if ($canRunStep1) {
                    $step1ExpectedVal = if ($Mode -ceq 'guest_qr') { [string]$expectedReceiverInfo.data['account_number'] } else { $null }
                    $step1Res = Invoke-OsClipboardStep `
                        -StepName $step1Name `
                        -RepoRoot $RepoRoot `
                        -SessionName $sessionName `
                        -CfgRelForward $cfgRelForward `
                        -DriverInfo $step1DriverInfo `
                        -RunCodeArgv $step1RunCodeArgv `
                        -DriverLogFullPath $step1DriverLogFullPath `
                        -DriverLogRelForward $step1DriverLogRelForward `
                        -PreconditionSample $s1AfterOpenSample `
                        -PreconditionCheck $s1PreCheck `
                        -SampleIntervalMs $SampleIntervalMs `
                        -MaxSamples $MaxSamples `
                        -MaxWindows $MaxWindows `
                        -DriverTimeoutSec $DriverTimeoutSec `
                        -ObserverTimeoutMs $ObserverTimeoutMs `
                        -ProcessQueryTimeoutMs $ProcessQueryTimeoutMs `
                        -ClipboardTimeoutMs $ClipboardTimeoutMs `
                        -ClipboardPollIntervalMs $ClipboardPollIntervalMs `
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
                        -NpxExe $npxExe `
                        -ClipOps $clipOps `
                        -ExpectedGuestValue $step1ExpectedVal `
                        -TouchState $clipboardTouchState

                    $step1ReceiptBlock = $step1Res.step_receipt
                    $trackedPidMap = $step1Res.updated_tracked_pid_map
                    if ($step1Res.active_pids.Count -gt 0) { $targetPids = $step1Res.active_pids }
                    if ($step1Res.pid_ambiguous) { $pidAmbiguous = $true }
                    if ($step1Res.pid_reused) { $pidReused = $true }
                    if ($step1Res.pids_capped) { $pidsCapped = $true }
                    if (-not $step1Res.cleanup_ok) {
                        $cleanupOk = $false
                        $cleanupError = $step1Res.cleanup_error
                    }
                    if ($step1Res.step_verdict -ceq 'PRECONDITION_FAILED') {
                        $anyPreconditionFailed = $true
                    }
                    if ($null -ne $step1Res.case_error) {
                        $caseError = $step1Res.case_error
                    }

                    if ($Mode -ceq 'guest_qr' -and $step1Res.step_verdict -ceq 'PASS') {
                        $step1DocOrigin = $step1Res.document_time_origin
                        $step2Spec = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'guest_copy_reference' -ExpectedDocTimeOrigin $step1DocOrigin
                        $step2DriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $runSubDirFull $step2DriverLeaf))
                        $step2DriverSha256 = Write-HandoffFileExclusiveNoAlias `
                            -TargetPath $step2DriverFullPath `
                            -ExpectedDirFull $runSubDirFull `
                            -Bytes $step2Spec.bytes `
                            -FixtureLabel $Label `
                            -ErrorCode 'STEP2_DRIVER_WRITE_FAILED'
                        $step2DriverInfo = [ordered]@{
                            full_path   = $step2DriverFullPath
                            rel_forward = $step2DriverRelForward
                            sha256      = $step2DriverSha256
                        }
                        $step2ReceiptBlock['driver_sha256'] = $step2DriverSha256

                        $preS2Snap = & $getProcs $false $ProcessQueryTimeoutMs
                        $canRunStep2 = $true
                        if (-not $preS2Snap.Ok) {
                            $canRunStep2 = $false
                            $caseError = $preS2Snap.Error
                            $step2ReceiptBlock['case_error'] = $caseError
                            $step2ReceiptBlock['verdict'] = 'ERROR'
                        } else {
                            $preS2Update = Update-TrackedFirefoxPids `
                                -TrackedPidMap $trackedPidMap `
                                -CurrentProcesses $preS2Snap.Processes `
                                -OpenStartedUtc $openStartedUtc `
                                -ExpectedCacheRoot $expectedCacheRoot `
                                -BeforeProcesses $beforeProcs `
                                -OwnedLauncherMap $ownedLauncherMap `
                                -SessionName $sessionName `
                                -RunConfigRelPath $cfgRelForward
                            $trackedPidMap = $preS2Update.updated_pid_map
                            if ($preS2Update.reused_detected) {
                                $pidReused = $true
                                $canRunStep2 = $false
                                $caseError = 'FIREFOX_PID_REUSED_OR_LOST'
                            } elseif ($preS2Update.ambiguous_detected) {
                                $pidAmbiguous = $true
                                $canRunStep2 = $false
                                $caseError = 'AMBIGUOUS_FIREFOX_ROOT'
                            } elseif ($preS2Update.pids_capped) {
                                $pidsCapped = $true
                                $canRunStep2 = $false
                                $caseError = 'PID_TREE_CAPPED'
                            } elseif ($preS2Update.active_pids.Count -eq 0) {
                                $canRunStep2 = $false
                                $caseError = 'TARGET_PID_LOST'
                            } else {
                                $targetPids = $preS2Update.active_pids
                            }
                            if (-not $canRunStep2) {
                                $step2ReceiptBlock['case_error'] = $caseError
                                $step2ReceiptBlock['verdict'] = 'ERROR'
                            }
                        }

                        if ($canRunStep2) {
                            $currentStepTag = $step2Name
                            $s2AfterOpenSample = & $runObs 'after_open' $targetPids $ObserverTimeoutMs
                            $s2AfterOpenComplete = Test-GuardedCompleteObserverSample -Sample $s2AfterOpenSample -ExpectedStage 'after_open'
                            $s2PreCheck = Test-GuardedPreconditionSample -Sample $s2AfterOpenSample

                            if ((-not $s2AfterOpenComplete) -or (-not $s2PreCheck.passed)) {
                                $canRunStep2 = $false
                                $anyPreconditionFailed = $true
                                $caseError = 'PRECONDITION_FAILED'
                                $step2ReceiptBlock = New-UnrunOsClipboardStepReceipt -StepName $step2Name -DriverRelForward $step2DriverRelForward -DriverSha256 $step2DriverSha256 -RunCodeArgv $step2RunCodeArgv -PreconditionSample $s2AfterOpenSample -PreconditionCheck $s2PreCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
                            }
                        }

                        if ($canRunStep2) {
                            $step2Res = Invoke-OsClipboardStep `
                                -StepName $step2Name `
                                -RepoRoot $RepoRoot `
                                -SessionName $sessionName `
                                -CfgRelForward $cfgRelForward `
                                -DriverInfo $step2DriverInfo `
                                -RunCodeArgv $step2RunCodeArgv `
                                -DriverLogFullPath $step2DriverLogFullPath `
                                -DriverLogRelForward $step2DriverLogRelForward `
                                -PreconditionSample $s2AfterOpenSample `
                                -PreconditionCheck $s2PreCheck `
                                -SampleIntervalMs $SampleIntervalMs `
                                -MaxSamples $MaxSamples `
                                -MaxWindows $MaxWindows `
                                -DriverTimeoutSec $DriverTimeoutSec `
                                -ObserverTimeoutMs $ObserverTimeoutMs `
                                -ProcessQueryTimeoutMs $ProcessQueryTimeoutMs `
                                -ClipboardTimeoutMs $ClipboardTimeoutMs `
                                -ClipboardPollIntervalMs $ClipboardPollIntervalMs `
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
                                -NpxExe $npxExe `
                                -ClipOps $clipOps `
                                -ExpectedGuestValue ([string]$expectedReceiverInfo.data['reference']) `
                                -ExpectedDocTimeOrigin $step1DocOrigin `
                                -TouchState $clipboardTouchState

                            $step2ReceiptBlock = $step2Res.step_receipt
                            $trackedPidMap = $step2Res.updated_tracked_pid_map
                            if ($step2Res.active_pids.Count -gt 0) { $targetPids = $step2Res.active_pids }
                            if ($step2Res.pid_ambiguous) { $pidAmbiguous = $true }
                            if ($step2Res.pid_reused) { $pidReused = $true }
                            if ($step2Res.pids_capped) { $pidsCapped = $true }
                            if (-not $step2Res.cleanup_ok) {
                                $cleanupOk = $false
                                $cleanupError = $step2Res.cleanup_error
                            }
                            if ($step2Res.step_verdict -ceq 'PRECONDITION_FAILED') {
                                $anyPreconditionFailed = $true
                            }
                            if ($null -ne $step2Res.case_error) {
                                $caseError = $step2Res.case_error
                            }
                            if ($step2Res.step_verdict -ceq 'PASS') {
                                $documentTimeOriginSame = ([double]$step2Res.document_time_origin -eq [double]$step1DocOrigin)
                            } elseif ($step2Res.case_error -ceq 'DOCUMENT_CHANGED') {
                                $documentTimeOriginSame = $false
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
        if ($sessionAttempted -or $clipboardTouchState['Touched']) {
            try {
                if ($null -eq $clipOps) {
                    $clipOps = if ($null -ne $InjectedClipboardOps) { $InjectedClipboardOps } else { Get-DefaultOsClipboardOps }
                }
                & $clipOps.Clear
                $afterClearVal = & $clipOps.GetText
                if ([string]::IsNullOrEmpty($afterClearVal)) {
                    $clipboardClearedVerified = $true
                } else {
                    $clipboardClearedVerified = $false
                    $cleanupOk = $false
                    if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_CLEAR_NOT_EMPTY' }
                }
            } catch {
                $clipboardClearedVerified = $false
                $cleanupOk = $false
                if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_CLEAR_FAILED' }
            }
        }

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
                    if ($null -eq $cleanupError) { $cleanupError = 'CLOSE_TIMEOUT' }
                } elseif ($closeExit -ne 0 -or (-not $closeRes.CleanupOk)) {
                    $cleanupOk = $false
                    if ($null -eq $cleanupError) { $cleanupError = 'CLOSE_NONZERO_EXIT' }
                }
            } catch {
                $cleanupOk = $false
                if ($null -eq $cleanupError) { $cleanupError = 'CLOSE_EXCEPTION' }
            }
        }
    }

    $finishedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $closeConditionOk = if ($sessionAttempted) { ($closeExit -eq 0) -and $cleanupOk -and $clipboardClearedVerified } else { $true }

    $overallRunInvalidOccluded = ($step1ReceiptBlock['run_invalid_occluded'] -eq $true) -or
        ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['run_invalid_occluded'] -eq $true))
    $overallInvalidReasons = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($step1ReceiptBlock['invalid_reasons'])) { if ($r) { [void]$overallInvalidReasons.Add("step1:$r") } }
    if ($null -ne $step2ReceiptBlock) {
        foreach ($r in @($step2ReceiptBlock['invalid_reasons'])) { if ($r) { [void]$overallInvalidReasons.Add("step2:$r") } }
    }

    $failCaseErrors = @(
        'PRECONDITION_FAILED', 'PHASE2_PRECONDITION_FAILED', 'DRIVER_REPORTED_FAIL',
        'DRIVER_NONZERO_EXIT', 'DRIVER_OUTPUT_ERROR_HEADER', 'DRIVER_RESULT_MISSING_OR_INVALID',
        'DRIVER_RESULT_AMBIGUOUS', 'DRIVER_RESULT_NON_OBJECT', 'DRIVER_RESULT_UNCLASSIFIED',
        'INVALID_STEP_DRIVER_PAYLOAD', 'DOCUMENT_CHANGED', 'UNEXPECTED_URL',
        'CLIPBOARD_READ_FAILED', 'CLIPBOARD_NOT_WRITTEN', 'CLIPBOARD_EMPTY',
        'CLIPBOARD_VALUE_MISMATCH', 'COHOST_TITLE_MISSING', 'COHOST_COUNTS_MISMATCH',
        'COHOST_FORBIDDEN_CONTENT'
    )

    $anyCollectionError = ($openExit -ne 0) -or
        (-not $closeConditionOk) -or
        ($targetPids.Count -eq 0) -or
        $pidAmbiguous -or
        $pidReused -or
        $pidsCapped -or
        (($step1ReceiptBlock['attempted'] -eq $true) -and ($step1ReceiptBlock['collection_ok'] -ne $true)) -or
        (($step1ReceiptBlock['verdict'] -ceq 'ERROR')) -or
        ($null -ne $step2ReceiptBlock -and (($step2ReceiptBlock['attempted'] -eq $true) -and ($step2ReceiptBlock['collection_ok'] -ne $true))) -or
        ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['verdict'] -ceq 'ERROR')) -or
        ($null -ne $caseError -and ($caseError -notin $failCaseErrors))

    $anyFail = ($step1ReceiptBlock['verdict'] -ceq 'FAIL') -or
        ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['verdict'] -ceq 'FAIL'))

    $overallCollectionOk = (-not $anyPreconditionFailed) -and (-not $anyCollectionError)
    $bothStepsAttempted = if ($Mode -ceq 'guest_qr') {
        [bool](($step1ReceiptBlock['attempted'] -eq $true) -and ($step2ReceiptBlock['attempted'] -eq $true))
    } else {
        $null
    }
    $sameSessionForSteps = if ($Mode -ceq 'guest_qr') {
        if ($bothStepsAttempted) {
            [bool](($step1ReceiptBlock['run_code_argv'][3] -ceq "-s=$sessionName") -and ($step2ReceiptBlock['run_code_argv'][3] -ceq "-s=$sessionName"))
        } else {
            'not_measured'
        }
    } else {
        $null
    }

    $allSucceeded = if ($Mode -ceq 'cohost_copy') {
        ($step1ReceiptBlock['verdict'] -ceq 'PASS') -and
        ($step1ReceiptBlock['clipboard']['oracle_ok'] -eq $true) -and
        (-not $anyCollectionError) -and
        $closeConditionOk
    } else {
        ($step1ReceiptBlock['verdict'] -ceq 'PASS') -and
        ($step1ReceiptBlock['clipboard']['oracle_ok'] -eq $true) -and
        ($null -ne $step2ReceiptBlock) -and
        ($step2ReceiptBlock['verdict'] -ceq 'PASS') -and
        ($step2ReceiptBlock['clipboard']['oracle_ok'] -eq $true) -and
        ($documentTimeOriginSame -eq $true) -and
        ($sameSessionForSteps -eq $true) -and
        (-not $anyCollectionError) -and
        $closeConditionOk
    }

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

    $stepsBlock = [ordered]@{
        step1 = $step1ReceiptBlock
    }
    if ($Mode -ceq 'guest_qr') {
        $stepsBlock['step2'] = $step2ReceiptBlock
    }

    $receiptObj = [ordered]@{
        schema_version              = 1
        mode_type                   = 'os_clipboard'
        dry_run                     = $false
        invocation_id               = $invocationId
        label                       = $Label
        mode                        = $Mode
        browser_guard_mode          = 'precondition'
        ok                          = ($verdict -ceq 'PASS')
        verdict                     = $verdict
        exit_code                   = $exitCode
        exit_code_convention        = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=DRIVER_OR_ORACLE_FAILED, 3=PRECONDITION_FAILED, 4=RUN_INVALID_OCCLUDED'
        collection_ok               = $overallCollectionOk
        run_invalid_occluded        = $overallRunInvalidOccluded
        invalid_reasons             = [string[]]$overallInvalidReasons.ToArray()
        session                     = $sessionName
        same_session_for_steps      = $sameSessionForSteps
        both_steps_attempted        = $bothStepsAttempted
        document_time_origin_same   = $documentTimeOriginSame
        started_at_utc              = $startedAtUtc
        finished_at_utc             = $finishedAtUtc
        out_dir                     = $outInfo.out_dir_rel_forward
        run_sub_dir                 = $runSubDirRel
        receipt_path                = $receiptRelForward
        scenario_template_path      = $fixedTemplateRel
        scenario_template_sha256    = $tplSha256
        expected_receiver_path      = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.rel_forward } else { $null }
        expected_receiver_sha256    = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.sha256 } else { $null }
        config                      = $modeSpec.config_obj
        config_path                 = $cfgRelForward
        config_sha256               = $modeSpec.config_sha256
        open_argv                   = $openArgv
        close_argv                  = $closeArgv
        session_attempted           = $sessionAttempted
        open_exit                   = $openExit
        close_exit                  = $closeExit
        case_error                  = $caseError
        cleanup_ok                  = $cleanupOk
        cleanup_error               = $cleanupError
        clipboard_cleared_verified  = $clipboardClearedVerified
        cleanup_scope               = [ordered]@{
            cim_timeout_count                  = $cleanupTrack.CimTimeoutCount
            cim_timeout_unverified_stop_count  = $cleanupTrack.CimUnverifiedStopCount
            run_code_kill_attempted            = $cleanupTrack.RunCodeKillAttempted
            run_code_root_exit_verified        = $cleanupTrack.RunCodeRootExitVerified
            run_code_descendants_exit_verified = $false
        }
        pid_ambiguous               = $pidAmbiguous
        pid_reused_or_lost          = $pidReused
        pids_capped                 = $pidsCapped
        target_root_pids            = [int[]]$targetRootPids
        target_firefox_pids         = [int[]]$targetPids
        steps                       = $stepsBlock
        measurement_contract        = $measurementContract
        timeouts                    = [ordered]@{
            sample_interval_ms         = $SampleIntervalMs
            max_samples                = $MaxSamples
            max_windows                = $MaxWindows
            open_timeout_sec           = $OpenTimeoutSec
            driver_timeout_sec         = $DriverTimeoutSec
            close_timeout_sec          = $CloseTimeoutSec
            observer_timeout_ms        = $ObserverTimeoutMs
            process_query_timeout_ms   = $ProcessQueryTimeoutMs
            clipboard_timeout_ms       = $ClipboardTimeoutMs
            clipboard_poll_interval_ms = $ClipboardPollIntervalMs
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
    Import-OsClipboardHarnessHelpers `
        -GuardedRunPath (Join-Path $PSScriptRoot 'firefox_headed_guarded_run.ps1') `
        -TwophasePath (Join-Path $PSScriptRoot 'firefox_headed_guarded_twophase.ps1')

    if ($PSBoundParameters.ContainsKey('Driver') -or ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0)) {
        Fail-Guard 'GUARD_UNEXPECTED_ARGS' 'unexpected command-line arguments'
    }

    if ([string]::IsNullOrWhiteSpace($Mode)) {
        Fail-Guard 'GUARD_MISSING_MODE' '-Mode is required (cohost_copy or guest_qr)'
    }
    if ($Mode -cne 'cohost_copy' -and $Mode -cne 'guest_qr') {
        Fail-Guard 'GUARD_INVALID_MODE' '-Mode must be strictly cohost_copy or guest_qr'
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

    [int]$clipTimeoutInt = 0
    if (-not [int]::TryParse($ClipboardTimeoutMs, [ref]$clipTimeoutInt) -or $clipTimeoutInt -lt 500 -or $clipTimeoutInt -gt 15000) {
        Fail-Guard 'GUARD_INVALID_CLIPBOARD_TIMEOUT' '-ClipboardTimeoutMs must be 500..15000'
    }

    [int]$clipPollInt = 0
    if (-not [int]::TryParse($ClipboardPollIntervalMs, [ref]$clipPollInt) -or $clipPollInt -lt 50 -or $clipPollInt -gt 1000) {
        Fail-Guard 'GUARD_INVALID_CLIPBOARD_POLL_INTERVAL' '-ClipboardPollIntervalMs must be 50..1000'
    }

    $runResult = Invoke-OsClipboardRun `
        -RepoRoot $repoRoot `
        -Mode $Mode `
        -Label $Label `
        -OutDir $OutDir `
        -SampleIntervalMs $sampleIntervalInt `
        -MaxSamples $maxSamplesInt `
        -MaxWindows $maxWindowsInt `
        -OpenTimeoutSec $openTimeoutInt `
        -DriverTimeoutSec $driverTimeoutInt `
        -CloseTimeoutSec $closeTimeoutInt `
        -ObserverTimeoutMs $obsTimeoutInt `
        -ProcessQueryTimeoutMs $procQueryTimeoutInt `
        -ClipboardTimeoutMs $clipTimeoutInt `
        -ClipboardPollIntervalMs $clipPollInt `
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
