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
$script:OsClipPrivateLogPolicy = $null

. (Join-Path $PSScriptRoot 'firefox_headed_common.ps1')

function Test-ClipboardModifiedException {
    param([Exception]$Exception)
    $cur = $Exception
    while ($null -ne $cur) {
        if ($null -ne $cur.Data -and $cur.Data.Contains('ClipboardModified') -and ($cur.Data['ClipboardModified'] -eq $true)) {
            return $true
        }
        $cur = $cur.InnerException
    }
    return $false
}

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
                'Assert-FileSafeSingleLink',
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
            if ($def.Name -ceq 'Write-GuardedNormalizedDriverLog') {
                $fnText = $def.Extent.Text -replace '^\s*function\s+Write-GuardedNormalizedDriverLog', 'function script:Write-GuardedNormalizedDriverLogBase'
            } elseif ($def.Name -ceq 'Test-GuardedDriverOutcome') {
                $fnText = $def.Extent.Text -replace '^\s*function\s+Test-GuardedDriverOutcome', 'function script:Test-GuardedDriverOutcomeBase'
            } else {
                $fnText = $def.Extent.Text -replace '^\s*function\s+', 'function script:'
            }
            . ([scriptblock]::Create($fnText))
        }
    }
}

function Test-GuardedDriverOutcome {
    param([int]$ExitCode, [string]$RawOutput)

    $outcome = Test-GuardedDriverOutcomeBase -ExitCode $ExitCode -RawOutput $RawOutput
    if ($ExitCode -ne 0) {
        # Accept only the CLI's single-line error envelope and a literal template code.
        $message = [regex]::Match($RawOutput, '\A### Error(?:\r\n|\n|\r)(?:Error: )?([A-Z][A-Z0-9_]*)(?:\r\n|\n|\r)*\z').Groups[1].Value
        $outcome.driver_result['driver_error_code'] = if ($message -cin @(
            'ACCOUNT_TAB_NOT_VISIBLE', 'AUTHENTICATED_ACTOR_STATE_MISSING',
            'COHOST_COPY_DOCUMENT_CHANGED', 'COHOST_COPY_SNACKBAR_MISSING',
            'COHOST_SESSION_DETAIL_MISSING', 'COHOST_SUMMARY_COUNTS_MISMATCH',
            'COHOST_SUMMARY_FORBIDDEN_FINANCE', 'COHOST_SUMMARY_MISSING',
            'DOCUMENT_CHANGED', 'UNEXPECTED_URL',
            'DRIVER_LISTENER_CLEANUP_FAILED', 'FRESH_GUEST_STATE_MISSING',
            'GUEST_ACCOUNT_COPY_DOCUMENT_CHANGED', 'GUEST_ACCOUNT_COPY_SNACKBAR_MISSING',
            'GUEST_ACCOUNT_COPY_URL_CHANGED', 'GUEST_DETAIL_FORBIDDEN_MANAGEMENT',
            'GUEST_FEE_AMOUNTS_MISMATCH', 'GUEST_FEE_DOCUMENT_NOT_RETIRED',
            'GUEST_FEE_FORBIDDEN_FINANCE', 'GUEST_QR_FALLBACK_OR_FEE_UI_MISSING',
            'GUEST_RECEIVER_DETAILS_MISMATCH', 'GUEST_RECEIVER_INVALID',
            'GUEST_RECEIVER_KEYS_MISMATCH', 'GUEST_RECEIVER_VALUE_INVALID',
            'GUEST_REF_COPY_BUTTON_NOT_VISIBLE', 'GUEST_REF_COPY_SNACKBAR_MISSING',
            'GUEST_REF_QR_FALLBACK_OR_FEE_UI_MISSING', 'GUEST_SESSION_DETAIL_MISSING',
            'INVALID_COHOST_DRIVER_CONFIG', 'INVALID_DOCUMENT_TIME_ORIGIN',
            'INVALID_DRIVER_BASE_ORIGIN', 'INVALID_DRIVER_STEP',
            'INVALID_GUEST_ACCOUNT_TIME_ORIGIN', 'INVALID_GUEST_REFERENCE_RECEIVER',
            'INVALID_GUEST_REFERENCE_TIME_ORIGIN', 'INVALID_INITIAL_PAGE_URL',
            'INVALID_PAGE_URL_AFTER_NAVIGATION', 'LOGIN_FORM_VALUES_NOT_RETAINED',
            'LOGIN_INPUT_FRAME_TIMEOUT', 'LOGIN_INPUT_VALUE_NOT_RETAINED',
            'PAGE_LEFT_LOOPBACK_ORIGIN', 'UNEXPECTED_INITIAL_PAGE_ORIGIN',
            'VIETQR_CONTEXT_ROUTE_UNAVAILABLE', 'VIETQR_ROUTE_COUNTERS_INCOMPLETE',
            'VIETQR_ROUTE_FAILED', 'VIETQR_ROUTE_NOT_TRIGGERED'
        )) { $message } else { 'UNLISTED_DRIVER_ERROR' }
    }
    return $outcome
}

function Write-GuardedNormalizedDriverLog {
    param(
        [string]$LogFilePath,
        [string]$RawOutput,
        [bool]$TimedOut,
        [bool]$Aborted,
        $ExitCode,
        [bool]$DriverOk,
        $DriverError,
        $DriverResult,
        [string]$Stage = 'run_code',
        [string]$Contract = 'guarded_driver_log_v1'
    )
    $policy = $script:OsClipPrivateLogPolicy
    if ($null -ne $policy -and (-not [string]::IsNullOrWhiteSpace($LogFilePath))) {
        $canonTarget = [System.IO.Path]::GetFullPath([string]$policy.TargetLogFullPath)
        $canonWrite = [System.IO.Path]::GetFullPath($LogFilePath)
        if ($canonWrite -ceq $canonTarget) {
            $rawStr = if ($null -eq $RawOutput) { '' } else { [string]$RawOutput }
            $rawBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($rawStr)
            $rawHmac12 = Get-BytesHmac12Hex -Bytes $rawBytes -HmacKey $policy.HmacKey
            if ([string]::IsNullOrWhiteSpace($rawHmac12)) {
                throw 'EPHEMERAL_HMAC_KEY_MISSING_FOR_PRIVATE_LOG'
            }
            $normStr = $rawStr -replace "`r`n", "`n"
            $rawLineCount = if ($rawStr.Length -eq 0) { 0 } else { (@($normStr -split "`n")).Count }
            $logObj = [ordered]@{
                contract               = $Contract
                stage                  = $Stage
                timed_out              = $TimedOut
                aborted                = $Aborted
                exit_code              = $ExitCode
                raw_byte_length        = $rawBytes.Length
                raw_line_count         = $rawLineCount
                raw_output_sha256      = $null
                raw_output_hmac_12     = $rawHmac12
                raw_output_hash_policy = 'ephemeral_hmac_sha256_unkeyed_omitted'
                driver_ok              = $DriverOk
                driver_error           = $DriverError
                driver_result          = $DriverResult
            }
            $logJson = $logObj | ConvertTo-Json -Depth 8
            Write-Utf8NoBomSafe -FilePath $LogFilePath -Content $logJson
            $writtenSha = Get-BytesSha256Hex -Bytes ([System.IO.File]::ReadAllBytes($LogFilePath))
            return [ordered]@{
                log_sha256        = $writtenSha
                raw_output_sha256 = $null
            }
        }
    }
    return (Write-GuardedNormalizedDriverLogBase `
        -LogFilePath $LogFilePath `
        -RawOutput $RawOutput `
        -TimedOut $TimedOut `
        -Aborted $Aborted `
        -ExitCode $ExitCode `
        -DriverOk $DriverOk `
        -DriverError $DriverError `
        -DriverResult $DriverResult `
        -Stage $Stage `
        -Contract $Contract)
}

function Initialize-OsClipboardWin32Type {
    if (-not ('Bh07OsClipboard.Win32Clipboard' -as [type])) {
        $src = @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace Bh07OsClipboard {
    public interface IClipboardWin32Api {
        int LastError();
        uint GetClipboardSequenceNumber();
        IntPtr CreateMessageOwnerWindow();
        bool DestroyMessageOwnerWindow(IntPtr hwnd);
        bool OpenClipboard(IntPtr hwndNewOwner);
        bool CloseClipboard();
        bool EmptyClipboard();
        IntPtr GetClipboardOwner();
        uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        int CountClipboardFormats();
        bool IsClipboardFormatAvailable(uint format);
        byte[] ReadUnicodeRawBytes();
        bool CheckUnlockResult(out int err);
        bool SetUnicodeTextBytes(byte[] utf16WithNul, out int win32Error);
    }

    public sealed class ClipboardSnapshot {
        public string Text { get; set; }
        public bool HasUnicodeText { get; set; }
        public int FormatCount { get; set; }
        public ulong Sequence { get; set; }
        public string OwnerHwndHex { get; set; }
        public int OwnerPid { get; set; }
    }

    public sealed class SetTextResult {
        public bool ClipboardModified { get; set; }
        public string HarnessOwnerHwndHex { get; set; }
        public string OwnerHwndHex { get; set; }
        public int OwnerPid { get; set; }
        public ulong SequenceAfter { get; set; }
    }

    public sealed class ConditionalClearResult {
        public string Action { get; set; }
        public bool ClearedVerified { get; set; }
        public int ObservedOwnerPid { get; set; }
        public string ObservedOwnerHwndHex { get; set; }
        public int FormatCountAfter { get; set; }
        public bool HasUnicodeAfter { get; set; }
        public ulong SequenceAfter { get; set; }
    }

    internal sealed class RealClipboardWin32Api : IClipboardWin32Api {
        private const uint CF_UNICODETEXT = 13;
        private const uint GMEM_MOVEABLE = 0x0002;
        private static readonly IntPtr HWND_MESSAGE = new IntPtr(-3);

        private int _lastUnlockErr = 0;
        private bool _lastUnlockOk = true;

        private static class NativeMethods {
            [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
            internal static extern IntPtr GetModuleHandleW(string lpModuleName);

            [DllImport("kernel32.dll")]
            internal static extern void SetLastError(uint dwErrCode);

            [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
            internal static extern IntPtr CreateWindowExW(
                uint dwExStyle,
                string lpClassName,
                string lpWindowName,
                uint dwStyle,
                int x,
                int y,
                int nWidth,
                int nHeight,
                IntPtr hWndParent,
                IntPtr hMenu,
                IntPtr hInstance,
                IntPtr lpParam
            );

            [DllImport("user32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool DestroyWindow(IntPtr hWnd);

            [DllImport("user32.dll")]
            internal static extern uint GetClipboardSequenceNumber();

            [DllImport("user32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool OpenClipboard(IntPtr hWndNewOwner);

            [DllImport("user32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool CloseClipboard();

            [DllImport("user32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool EmptyClipboard();

            [DllImport("user32.dll", SetLastError = true)]
            internal static extern IntPtr GetClipboardOwner();

            [DllImport("user32.dll", SetLastError = true)]
            internal static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

            [DllImport("user32.dll", SetLastError = true)]
            internal static extern int CountClipboardFormats();

            [DllImport("user32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool IsClipboardFormatAvailable(uint format);

            [DllImport("user32.dll", SetLastError = true)]
            internal static extern IntPtr GetClipboardData(uint uFormat);

            [DllImport("user32.dll", SetLastError = true)]
            internal static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);

            [DllImport("kernel32.dll", SetLastError = true)]
            internal static extern IntPtr GlobalLock(IntPtr hMem);

            [DllImport("kernel32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool GlobalUnlock(IntPtr hMem);

            [DllImport("kernel32.dll", SetLastError = true)]
            internal static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);

            [DllImport("kernel32.dll", SetLastError = true)]
            internal static extern IntPtr GlobalFree(IntPtr hMem);

            [DllImport("kernel32.dll", SetLastError = true)]
            internal static extern UIntPtr GlobalSize(IntPtr hMem);
        }

        public int LastError() {
            return Marshal.GetLastWin32Error();
        }

        public uint GetClipboardSequenceNumber() {
            return NativeMethods.GetClipboardSequenceNumber();
        }

        public IntPtr CreateMessageOwnerWindow() {
            IntPtr hInst = NativeMethods.GetModuleHandleW(null);
            return NativeMethods.CreateWindowExW(
                0,
                "STATIC",
                "bh07_os_clipboard_owner",
                0,
                0, 0, 0, 0,
                HWND_MESSAGE,
                IntPtr.Zero,
                hInst,
                IntPtr.Zero
            );
        }

        public bool DestroyMessageOwnerWindow(IntPtr hwnd) {
            if (hwnd == IntPtr.Zero) return true;
            return NativeMethods.DestroyWindow(hwnd);
        }

        public bool OpenClipboard(IntPtr hwndNewOwner) {
            return NativeMethods.OpenClipboard(hwndNewOwner);
        }

        public bool CloseClipboard() {
            return NativeMethods.CloseClipboard();
        }

        public bool EmptyClipboard() {
            return NativeMethods.EmptyClipboard();
        }

        public IntPtr GetClipboardOwner() {
            return NativeMethods.GetClipboardOwner();
        }

        public uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid) {
            return NativeMethods.GetWindowThreadProcessId(hwnd, out pid);
        }

        public int CountClipboardFormats() {
            NativeMethods.SetLastError(0);
            return NativeMethods.CountClipboardFormats();
        }

        public bool IsClipboardFormatAvailable(uint format) {
            return NativeMethods.IsClipboardFormatAvailable(format);
        }

        public byte[] ReadUnicodeRawBytes() {
            _lastUnlockOk = true;
            _lastUnlockErr = 0;
            IntPtr hData = NativeMethods.GetClipboardData(CF_UNICODETEXT);
            if (hData == IntPtr.Zero) {
                int err = Marshal.GetLastWin32Error();
                throw new Win32Exception(err != 0 ? err : 13, "GetClipboardData returned null while CF_UNICODETEXT available");
            }
            NativeMethods.SetLastError(0);
            ulong byteSize = NativeMethods.GlobalSize(hData).ToUInt64();
            int sizeErr = Marshal.GetLastWin32Error();
            if (byteSize == 0) {
                if (sizeErr != 0) {
                    throw new Win32Exception(sizeErr, "GlobalSize failed");
                }
                return new byte[0];
            }
            if (byteSize > (ulong)int.MaxValue) {
                throw new InvalidDataException("CF_UNICODETEXT buffer exceeds Int32 range");
            }
            IntPtr ptr = NativeMethods.GlobalLock(hData);
            if (ptr == IntPtr.Zero) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalLock failed");
            }
            try {
                byte[] buf = new byte[(int)byteSize];
                Marshal.Copy(ptr, buf, 0, (int)byteSize);
                return buf;
            } finally {
                NativeMethods.SetLastError(0);
                bool ul = NativeMethods.GlobalUnlock(hData);
                int ulErr = Marshal.GetLastWin32Error();
                if (!ul && ulErr != 0) {
                    _lastUnlockOk = false;
                    _lastUnlockErr = ulErr;
                }
            }
        }

        public bool CheckUnlockResult(out int err) {
            err = _lastUnlockErr;
            return _lastUnlockOk;
        }

        public bool SetUnicodeTextBytes(byte[] utf16WithNul, out int win32Error) {
            win32Error = 0;
            IntPtr hMem = NativeMethods.GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)utf16WithNul.Length);
            if (hMem == IntPtr.Zero) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalAlloc failed");
            }
            bool ownershipTransferred = false;
            try {
                IntPtr ptr = NativeMethods.GlobalLock(hMem);
                if (ptr == IntPtr.Zero) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GlobalLock failed");
                }
                bool lockPrimaryEx = false;
                try {
                    Marshal.Copy(utf16WithNul, 0, ptr, utf16WithNul.Length);
                } catch {
                    lockPrimaryEx = true;
                    throw;
                } finally {
                    NativeMethods.SetLastError(0);
                    bool ul = NativeMethods.GlobalUnlock(hMem);
                    int ulErr = Marshal.GetLastWin32Error();
                    if (!ul && ulErr != 0 && !lockPrimaryEx) {
                        throw new Win32Exception(ulErr, "GlobalUnlock failed after GlobalLock write");
                    }
                }
                NativeMethods.SetLastError(0);
                if (NativeMethods.SetClipboardData(CF_UNICODETEXT, hMem) == IntPtr.Zero) {
                    win32Error = Marshal.GetLastWin32Error();
                    return false;
                }
                ownershipTransferred = true;
                return true;
            } finally {
                if (!ownershipTransferred) {
                    NativeMethods.GlobalFree(hMem);
                }
            }
        }
    }

    public static class Win32Clipboard {
        private const uint CF_UNICODETEXT = 13;
        private static readonly RealClipboardWin32Api RealApi = new RealClipboardWin32Api();

        public static uint GetClipboardSequenceNumber() {
            return RealApi.GetClipboardSequenceNumber();
        }

        public static IntPtr CreateOwnerWindow() {
            IntPtr hwnd = RealApi.CreateMessageOwnerWindow();
            if (hwnd == IntPtr.Zero) {
                throw new Win32Exception(RealApi.LastError(), "CreateWindowExW failed for clipboard owner window");
            }
            return hwnd;
        }

        public static void DestroyOwnerWindow(IntPtr hwnd) {
            if (hwnd == IntPtr.Zero) {
                return;
            }
            if (!RealApi.DestroyMessageOwnerWindow(hwnd)) {
                throw new Win32Exception(RealApi.LastError(), "DestroyWindow failed for clipboard owner window");
            }
        }

        private static void OpenWithOwnerRetry(IClipboardWin32Api api, IntPtr ownerHwnd, int maxWaitMs) {
            if (ownerHwnd == IntPtr.Zero) {
                throw new InvalidOperationException("CLIPBOARD_OWNER_HWND_NULL");
            }
            int waited = 0;
            while (!api.OpenClipboard(ownerHwnd)) {
                int err = api.LastError();
                if (waited >= maxWaitMs) {
                    throw new Win32Exception(err, "OpenClipboard failed");
                }
                Thread.Sleep(15);
                waited += 15;
            }
        }

        public static ClipboardSnapshot GetSnapshotWithApi(IClipboardWin32Api api, IntPtr ownerHwnd) {
            if (api == null) throw new ArgumentNullException("api");
            OpenWithOwnerRetry(api, ownerHwnd, 300);
            Exception primaryEx = null;
            try {
                uint seqStart = api.GetClipboardSequenceNumber();
                IntPtr curOwner = api.GetClipboardOwner();
                uint ownerPid = 0;
                if (curOwner != IntPtr.Zero) {
                    api.GetWindowThreadProcessId(curOwner, out ownerPid);
                }
                int fmtCount = api.CountClipboardFormats();
                if (fmtCount == 0) {
                    int fmtErr = api.LastError();
                    if (fmtErr != 0) {
                        throw new Win32Exception(fmtErr, "CountClipboardFormats failed");
                    }
                }
                bool hasUni = api.IsClipboardFormatAvailable(CF_UNICODETEXT);
                string decodedText = null;
                if (hasUni) {
                    byte[] rawBytes = api.ReadUnicodeRawBytes();
                    int ulErr = 0;
                    if (!api.CheckUnlockResult(out ulErr) && ulErr != 0) {
                        throw new Win32Exception(ulErr, "GlobalUnlock failed on CF_UNICODETEXT read");
                    }
                    if (rawBytes == null || rawBytes.Length == 0) {
                        throw new InvalidDataException("CF_UNICODETEXT buffer size is zero while format is available");
                    }
                    if (rawBytes.Length < 2 || (rawBytes.Length % 2) != 0) {
                        throw new InvalidDataException("CF_UNICODETEXT buffer has invalid UTF-16 byte length");
                    }
                    int nulByteOffset = -1;
                    for (int i = 0; i + 1 < rawBytes.Length; i += 2) {
                        if (rawBytes[i] == 0 && rawBytes[i + 1] == 0) {
                            nulByteOffset = i;
                            break;
                        }
                    }
                    if (nulByteOffset < 0) {
                        throw new InvalidDataException("CF_UNICODETEXT buffer missing NUL terminator");
                    }
                    Encoding strictUtf16Le = new UnicodeEncoding(false, false, true);
                    decodedText = strictUtf16Le.GetString(rawBytes, 0, nulByteOffset);
                }
                uint seqEnd = api.GetClipboardSequenceNumber();
                if (seqEnd != seqStart) {
                    throw new InvalidOperationException("CLIPBOARD_SEQUENCE_CHANGED_DURING_SNAPSHOT");
                }
                return new ClipboardSnapshot {
                    Text = decodedText,
                    HasUnicodeText = hasUni,
                    FormatCount = fmtCount,
                    Sequence = (ulong)seqEnd,
                    OwnerHwndHex = string.Format("0x{0:X8}", curOwner.ToInt64()),
                    OwnerPid = (int)ownerPid
                };
            } catch (Exception ex) {
                primaryEx = ex;
                throw;
            } finally {
                bool closed = api.CloseClipboard();
                if (!closed && primaryEx == null) {
                    throw new Win32Exception(api.LastError(), "CloseClipboard failed after GetSnapshot");
                }
            }
        }

        public static SetTextResult SetTextWithApi(IClipboardWin32Api api, IntPtr ownerHwnd, string text, out bool clipboardModified) {
            if (api == null) throw new ArgumentNullException("api");
            if (text == null) throw new ArgumentNullException("text");
            clipboardModified = false;
            byte[] utf16 = Encoding.Unicode.GetBytes(text + "\0");
            OpenWithOwnerRetry(api, ownerHwnd, 300);
            Exception primaryEx = null;
            try {
                if (!api.EmptyClipboard()) {
                    throw new Win32Exception(api.LastError(), "EmptyClipboard failed");
                }
                clipboardModified = true;
                int setErr = 0;
                if (!api.SetUnicodeTextBytes(utf16, out setErr)) {
                    var ex = new Win32Exception(setErr, "SetClipboardData failed (win32=" + setErr + ")");
                    ex.Data["ClipboardModified"] = true;
                    throw ex;
                }
                IntPtr curOwner = api.GetClipboardOwner();
                uint ownerPid = 0;
                if (curOwner != IntPtr.Zero) {
                    api.GetWindowThreadProcessId(curOwner, out ownerPid);
                }
                return new SetTextResult {
                    ClipboardModified = true,
                    HarnessOwnerHwndHex = string.Format("0x{0:X8}", ownerHwnd.ToInt64()),
                    OwnerHwndHex = string.Format("0x{0:X8}", curOwner.ToInt64()),
                    OwnerPid = (int)ownerPid,
                    SequenceAfter = (ulong)api.GetClipboardSequenceNumber()
                };
            } catch (Exception ex) {
                ex.Data["ClipboardModified"] = clipboardModified;
                primaryEx = ex;
                throw;
            } finally {
                bool closed = api.CloseClipboard();
                if (!closed && primaryEx == null) {
                    var cex = new Win32Exception(api.LastError(), "CloseClipboard failed after SetText");
                    cex.Data["ClipboardModified"] = clipboardModified;
                    throw cex;
                }
            }
        }

        public static ConditionalClearResult ClearIfExpectedWithApi(IClipboardWin32Api api, IntPtr ownerHwnd, int harnessPid, int[] allowedFirefoxPids) {
            if (api == null) throw new ArgumentNullException("api");
            OpenWithOwnerRetry(api, ownerHwnd, 400);
            Exception primaryEx = null;
            try {
                IntPtr curOwner = api.GetClipboardOwner();
                uint rawPid = 0;
                if (curOwner != IntPtr.Zero) {
                    api.GetWindowThreadProcessId(curOwner, out rawPid);
                }
                int obsPid = (int)rawPid;
                string obsHwndHex = string.Format("0x{0:X8}", curOwner.ToInt64());
                int fmtCount = api.CountClipboardFormats();
                if (fmtCount == 0) {
                    int fmtErr = api.LastError();
                    if (fmtErr != 0) {
                        throw new Win32Exception(fmtErr, "CountClipboardFormats failed before Clear");
                    }
                }
                bool hasUni = api.IsClipboardFormatAvailable(CF_UNICODETEXT);
                bool hasData = (fmtCount > 0 || hasUni);
                bool pidAllowed = (obsPid == harnessPid) || (obsPid > 0 && allowedFirefoxPids != null && Array.IndexOf(allowedFirefoxPids, obsPid) >= 0);

                if (hasData && !pidAllowed) {
                    return new ConditionalClearResult {
                        Action = (obsPid <= 0) ? "skipped_unknown_owner" : "skipped_external_owner",
                        ClearedVerified = false,
                        ObservedOwnerPid = obsPid,
                        ObservedOwnerHwndHex = obsHwndHex,
                        FormatCountAfter = fmtCount,
                        HasUnicodeAfter = hasUni,
                        SequenceAfter = (ulong)api.GetClipboardSequenceNumber()
                    };
                }

                if (!api.EmptyClipboard()) {
                    throw new Win32Exception(api.LastError(), "EmptyClipboard failed during Clear");
                }
                int afterFmt = api.CountClipboardFormats();
                if (afterFmt == 0) {
                    int afterFmtErr = api.LastError();
                    if (afterFmtErr != 0) {
                        throw new Win32Exception(afterFmtErr, "CountClipboardFormats failed after Clear");
                    }
                }
                bool afterUni = api.IsClipboardFormatAvailable(CF_UNICODETEXT);
                bool verified = (afterFmt == 0 && !afterUni);
                return new ConditionalClearResult {
                    Action = verified ? "cleared_and_verified" : "clear_leftover_formats",
                    ClearedVerified = verified,
                    ObservedOwnerPid = obsPid,
                    ObservedOwnerHwndHex = obsHwndHex,
                    FormatCountAfter = afterFmt,
                    HasUnicodeAfter = afterUni,
                    SequenceAfter = (ulong)api.GetClipboardSequenceNumber()
                };
            } catch (Exception ex) {
                primaryEx = ex;
                throw;
            } finally {
                bool closed = api.CloseClipboard();
                if (!closed && primaryEx == null) {
                    throw new Win32Exception(api.LastError(), "CloseClipboard failed after ConditionalClear");
                }
            }
        }

        public static void ClearWithApi(IClipboardWin32Api api, IntPtr ownerHwnd) {
            if (api == null) throw new ArgumentNullException("api");
            OpenWithOwnerRetry(api, ownerHwnd, 400);
            Exception primaryEx = null;
            try {
                if (!api.EmptyClipboard()) {
                    throw new Win32Exception(api.LastError(), "EmptyClipboard failed during Clear");
                }
            } catch (Exception ex) {
                primaryEx = ex;
                throw;
            } finally {
                bool closed = api.CloseClipboard();
                if (!closed && primaryEx == null) {
                    throw new Win32Exception(api.LastError(), "CloseClipboard failed after Clear");
                }
            }
        }

        public static ClipboardSnapshot GetSnapshotWithOwner(IntPtr ownerHwnd) {
            return GetSnapshotWithApi(RealApi, ownerHwnd);
        }

        public static SetTextResult SetTextWithOwner(IntPtr ownerHwnd, string text) {
            bool modified = false;
            return SetTextWithApi(RealApi, ownerHwnd, text, out modified);
        }

        public static ConditionalClearResult ClearIfExpectedWithOwner(IntPtr ownerHwnd, int harnessPid, int[] allowedFirefoxPids) {
            return ClearIfExpectedWithApi(RealApi, ownerHwnd, harnessPid, allowedFirefoxPids);
        }

        public static void ClearWithOwner(IntPtr ownerHwnd) {
            ClearWithApi(RealApi, ownerHwnd);
        }
    }
}
'@
        Add-Type -TypeDefinition $src -Language CSharp | Out-Null
    }
}

function Get-DefaultOsClipboardOps {
    Initialize-OsClipboardWin32Type
    $ownerState = [hashtable]::Synchronized(@{ Hwnd = [IntPtr]::Zero })
    $ensureOwner = {
        if ($ownerState.Hwnd -eq [IntPtr]::Zero) {
            $ownerState.Hwnd = [Bh07OsClipboard.Win32Clipboard]::CreateOwnerWindow()
        }
        return [IntPtr]$ownerState.Hwnd
    }.GetNewClosure()

    return [ordered]@{
        GetSnapshot = {
            $hwnd = & $ensureOwner
            $s = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithOwner($hwnd)
            return [ordered]@{
                text             = $s.Text
                has_unicode_text = [bool]$s.HasUnicodeText
                format_count     = [int]$s.FormatCount
                sequence         = [uint64]$s.Sequence
                owner_hwnd       = [string]$s.OwnerHwndHex
                owner_pid        = [int]$s.OwnerPid
            }
        }.GetNewClosure()
        GetText = {
            $hwnd = & $ensureOwner
            $s = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithOwner($hwnd)
            return $s.Text
        }.GetNewClosure()
        SetText = {
            param([string]$Value)
            $hwnd = & $ensureOwner
            $r = [Bh07OsClipboard.Win32Clipboard]::SetTextWithOwner($hwnd, $Value)
            return [ordered]@{
                clipboard_modified = [bool]$r.ClipboardModified
                harness_owner_hwnd = [string]$r.HarnessOwnerHwndHex
                owner_hwnd         = [string]$r.OwnerHwndHex
                owner_pid          = [int]$r.OwnerPid
                sequence           = [uint64]$r.SequenceAfter
            }
        }.GetNewClosure()
        ClearIfExpected = {
            param([int]$HarnessPid, [int[]]$AllowedPids)
            $hwnd = & $ensureOwner
            $cr = [Bh07OsClipboard.Win32Clipboard]::ClearIfExpectedWithOwner($hwnd, $HarnessPid, $AllowedPids)
            return [ordered]@{
                action             = [string]$cr.Action
                cleared_verified   = [bool]$cr.ClearedVerified
                observed_owner_pid = [int]$cr.ObservedOwnerPid
                format_count_after = [int]$cr.FormatCountAfter
                has_unicode_after  = [bool]$cr.HasUnicodeAfter
                sequence_after     = [uint64]$cr.SequenceAfter
            }
        }.GetNewClosure()
        Clear   = {
            $hwnd = & $ensureOwner
            [Bh07OsClipboard.Win32Clipboard]::ClearWithOwner($hwnd)
        }.GetNewClosure()
        GetSeq  = {
            [uint64]([Bh07OsClipboard.Win32Clipboard]::GetClipboardSequenceNumber())
        }.GetNewClosure()
        Dispose = {
            if ($ownerState.Hwnd -ne [IntPtr]::Zero) {
                try {
                    [Bh07OsClipboard.Win32Clipboard]::DestroyOwnerWindow($ownerState.Hwnd)
                } finally {
                    $ownerState.Hwnd = [IntPtr]::Zero
                }
            }
        }.GetNewClosure()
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
        raw_bytes   = $bytes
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

function Get-BytesHmac12Hex {
    param(
        [byte[]]$Bytes,
        [byte[]]$HmacKey
    )
    if ($null -eq $HmacKey -or $HmacKey.Length -eq 0) {
        return $null
    }
    $hmac = [System.Security.Cryptography.HMACSHA256]::new($HmacKey)
    try {
        $safeBytes = if ($null -eq $Bytes) { [byte[]]@() } else { $Bytes }
        return ([System.BitConverter]::ToString($hmac.ComputeHash($safeBytes))).Replace('-', '').ToLowerInvariant().Substring(0, 12)
    } finally {
        $hmac.Dispose()
    }
}

function Read-ClipOpsSnapshot {
    param([hashtable]$ClipOps)
    if ($null -eq $ClipOps) {
        throw 'ClipOps missing'
    }
    if ($ClipOps.Contains('GetSnapshot') -and $null -ne $ClipOps.GetSnapshot) {
        return (& $ClipOps.GetSnapshot)
    }
    $txt = & $ClipOps.GetText
    $sq = [uint64](& $ClipOps.GetSeq)
    return [ordered]@{
        text             = $txt
        has_unicode_text = ($null -ne $txt)
        format_count     = if ($null -ne $txt) { 1 } else { 0 }
        sequence         = $sq
        owner_hwnd       = '0x00000000'
        owner_pid        = 0
    }
}

function Test-CohostClipboardOracle {
    param(
        [string]$Text,
        [byte[]]$HmacKey = $null
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $rawBytes = if ($null -eq $Text) { [byte[]]@() } else { $utf8.GetBytes($Text) }
    $hmac12 = Get-BytesHmac12Hex -Bytes $rawBytes -HmacKey $HmacKey
    $hashMode = if ($null -ne $hmac12) { 'ephemeral_hmac_sha256_per_run_key_discarded' } else { 'none' }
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
            clipboard_hmac_12      = $hmac12
            correlation_hash_mode  = $hashMode
        }
    }

    $racketEmoji = [char]::ConvertFromUtf32(0x1F3F8)
    $sessionTitleEsc = [regex]::Escape('UI Flow Session published to complete')
    $tongKetPrefix = [regex]::Escape('T' + [char]0x1ED5 + 'ng k' + [char]0x1EBF + 't: ')
    $titlePattern = "(?:\A|\r?\n)(?:$([regex]::Escape($racketEmoji)) )?(?:$tongKetPrefix)?$sessionTitleEsc[ \t]*(?=\r?\n|\z)"
    $titleMatched = [regex]::IsMatch($Text, $titlePattern)

    $peopleEmoji = [char]::ConvertFromUtf32(0x1F465)
    $countsCore = 'C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't: 2 ' + [char]0x00B7 + ' V' + [char]0x1EAF + 'ng: 0 ' + [char]0x00B7 + ' ' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2'
    $countsPattern = "(?:\A|\r?\n)(?:$peopleEmoji )?$countsCore[ \t]*(?=\r?\n|\z)"
    $countsMatchCount = ([regex]::Matches($Text, $countsPattern)).Count
    $attLabelPat = 'C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't:|V' + [char]0x1EAF + 'ng:|' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n:'
    $rawLines = @($Text -split "`r?`n")
    $attLineCount = (@($rawLines | Where-Object { [regex]::IsMatch($_, $attLabelPat) })).Count
    $countsMatched = [regex]::IsMatch($Text, $countsPattern) -and ($countsMatchCount -eq 1) -and ($attLineCount -eq 1)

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
        @{ Pat = '(?<![A-Za-z0-9_])0[0-9]{8,10}(?![A-Za-z0-9_])'; Opt = $cs },
        @{ Pat = '\+[0-9]{8,15}(?![A-Za-z0-9_])'; Opt = $cs },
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
        clipboard_hmac_12      = $hmac12
        correlation_hash_mode  = $hashMode
    }
}

function Test-GuestClipboardOracle {
    param(
        [string]$ActualText,
        [string]$ExpectedText,
        [byte[]]$HmacKey = $null
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $actualBytes = if ($null -eq $ActualText) { [byte[]]@() } else { $utf8.GetBytes($ActualText) }
    $expectedBytes = $utf8.GetBytes($ExpectedText)

    # Exact ordinal comparison: NO trim and NO CRLF normalization
    $exactEqual = [string]::Equals($ActualText, $ExpectedText, [System.StringComparison]::Ordinal)
    $actualHmac12 = Get-BytesHmac12Hex -Bytes $actualBytes -HmacKey $HmacKey
    $expectedHmac12 = Get-BytesHmac12Hex -Bytes $expectedBytes -HmacKey $HmacKey
    $hashMode = if ($null -ne $expectedHmac12) { 'ephemeral_hmac_sha256_per_run_key_discarded' } else { 'none' }

    return [ordered]@{
        oracle_ok             = $exactEqual
        oracle_error          = if ($exactEqual) { $null } else { 'CLIPBOARD_VALUE_MISMATCH' }
        exact_equal           = $exactEqual
        comparison_rule       = 'exact_ordinal_no_trim_no_crlf_normalization'
        clipboard_length      = if ($null -eq $ActualText) { 0 } else { $ActualText.Length }
        clipboard_hmac_12     = $actualHmac12
        expected_length       = $ExpectedText.Length
        expected_hmac_12      = $expectedHmac12
        correlation_hash_mode = $hashMode
    }
}

function New-SanitizedVietqrReceiptBlock {
    param(
        $RawVq,
        [bool]$SchemaValid
    )
    if ($null -eq $RawVq -or ($RawVq -isnot [System.Collections.IDictionary])) {
        return [ordered]@{
            schema_valid                 = $false
            route_scope                  = 'invalid'
            route_kept_active_after_step = $false
            route_fulfilled_count            = $null
            vietqr_seen_count            = $null
            vietqr_escaped_count         = $null
            vietqr_pending_count         = $null
            vietqr_fulfill_failed_count    = $null
        }
    }
    $scopeEnum = if ($RawVq.Contains('route_scope') -and ($RawVq['route_scope'] -is [string]) -and ($RawVq['route_scope'] -ceq 'context')) { 'context' } else { 'invalid' }
    $keptBool = if ($RawVq.Contains('route_kept_active_after_step') -and ($RawVq['route_kept_active_after_step'] -is [bool])) { [bool]$RawVq['route_kept_active_after_step'] } else { $false }
    $toNonNegInt = {
        param($Val)
        if ($null -eq $Val -or ($Val -is [bool]) -or ($Val -is [string]) -or ($Val -is [System.Collections.IDictionary]) -or ($Val -is [System.Collections.IEnumerable])) { return $null }
        try {
            $d = [double]$Val
            if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -lt 0 -or $d -ne [Math]::Truncate($d) -or $d -gt [double][int64]::MaxValue) { return $null }
            return [int64]$d
        } catch {
            return $null
        }
    }
    $sanitized = [ordered]@{
        schema_valid                 = $SchemaValid
        route_scope                  = $scopeEnum
        route_kept_active_after_step = $keptBool
        route_fulfilled_count            = (& $toNonNegInt $(if ($RawVq.Contains('route_fulfilled_count')) { $RawVq['route_fulfilled_count'] } else { $null }))
        vietqr_seen_count            = (& $toNonNegInt $(if ($RawVq.Contains('vietqr_seen_count')) { $RawVq['vietqr_seen_count'] } else { $null }))
        vietqr_escaped_count         = (& $toNonNegInt $(if ($RawVq.Contains('vietqr_escaped_count')) { $RawVq['vietqr_escaped_count'] } else { $null }))
        vietqr_pending_count         = (& $toNonNegInt $(if ($RawVq.Contains('vietqr_pending_count')) { $RawVq['vietqr_pending_count'] } else { $null }))
        vietqr_fulfill_failed_count    = (& $toNonNegInt $(if ($RawVq.Contains('vietqr_fulfill_failed_count')) { $RawVq['vietqr_fulfill_failed_count'] } else { $null }))
    }
    if ($RawVq.Contains('guard_reinstalled_in_step2') -and ($RawVq['guard_reinstalled_in_step2'] -is [bool])) {
        $sanitized['guard_reinstalled_in_step2'] = $RawVq['guard_reinstalled_in_step2']
    }
    return $sanitized
}

function Test-OsClipboardDriverPayload {
    param(
        $ParsedObject,
        [string]$ExpectedStep,
        $ExpectedDocTimeOrigin = $null
    )
    if ($null -eq $ParsedObject -or ($ParsedObject -isnot [System.Collections.IDictionary])) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
    }
    if ((-not $ParsedObject.Contains('ok')) -or ($ParsedObject['ok'] -isnot [bool]) -or ($ParsedObject['ok'] -ne $true)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
    }
    if ((-not $ParsedObject.Contains('step')) -or ($ParsedObject['step'] -isnot [string]) -or ($ParsedObject['step'] -cne $ExpectedStep)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
    }
    if ((-not $ParsedObject.Contains('copy_clicked')) -or ($ParsedObject['copy_clicked'] -isnot [bool]) -or ($ParsedObject['copy_clicked'] -ne $true)) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
    }
    if ((-not $ParsedObject.Contains('document_time_origin')) -or (-not (Test-PositiveFiniteNumber -Val $ParsedObject['document_time_origin']))) {
        return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
    }
    $docOrigin = [double]$ParsedObject['document_time_origin']
    if ($ExpectedStep -ceq 'guest_copy_reference') {
        if (-not (Test-PositiveFiniteNumber -Val $ExpectedDocTimeOrigin)) {
            return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $null; vietqr_block = $null }
        }
        if ($docOrigin -ne [double]$ExpectedDocTimeOrigin) {
            return [ordered]@{ valid = $false; error = 'DOCUMENT_CHANGED'; document_time_origin = $docOrigin; vietqr_block = $null }
        }
    }

    $vqOut = $null
    if ($ExpectedStep -ceq 'guest_copy_account' -or $ExpectedStep -ceq 'guest_copy_reference') {
        if ((-not $ParsedObject.Contains('vietqr_block')) -or ($null -eq $ParsedObject['vietqr_block']) -or ($ParsedObject['vietqr_block'] -isnot [System.Collections.IDictionary])) {
            return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $docOrigin; vietqr_block = (New-SanitizedVietqrReceiptBlock -RawVq $null -SchemaValid $false) }
        }
        $vqRaw = $ParsedObject['vietqr_block']
        $sanFail = New-SanitizedVietqrReceiptBlock -RawVq $vqRaw -SchemaValid $false
        if ($ExpectedStep -ceq 'guest_copy_reference' -and $sanFail['guard_reinstalled_in_step2'] -ne $true) {
            return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        if (($sanFail['route_scope'] -cne 'context') -or ($sanFail['route_kept_active_after_step'] -ne $true)) {
            return [ordered]@{ valid = $false; error = 'VIETQR_ROUTE_NOT_PERSISTENT'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        $fulfilledCnt = $sanFail['route_fulfilled_count']
        $seenCnt = $sanFail['vietqr_seen_count']
        $escCnt = $sanFail['vietqr_escaped_count']
        $pendCnt = $sanFail['vietqr_pending_count']
        $fulfillFailCnt = $sanFail['vietqr_fulfill_failed_count']
        if ($null -eq $fulfilledCnt -or $null -eq $seenCnt -or $null -eq $escCnt -or $null -eq $pendCnt -or $null -eq $fulfillFailCnt) {
            return [ordered]@{ valid = $false; error = 'INVALID_STEP_DRIVER_PAYLOAD'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        if ($escCnt -gt 0) {
            return [ordered]@{ valid = $false; error = 'VIETQR_REQUEST_ESCAPED'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        if ($fulfillFailCnt -gt 0 -or $pendCnt -gt 0 -or ($seenCnt -ne $fulfilledCnt)) {
            return [ordered]@{ valid = $false; error = 'VIETQR_ROUTE_INCOMPLETE'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        if ($ExpectedStep -ceq 'guest_copy_account' -and $fulfilledCnt -lt 1) {
            return [ordered]@{ valid = $false; error = 'VIETQR_ROUTE_NOT_TRIGGERED'; document_time_origin = $docOrigin; vietqr_block = $sanFail }
        }
        $vqOut = New-SanitizedVietqrReceiptBlock -RawVq $vqRaw -SchemaValid $true
    }

    return [ordered]@{
        valid                = $true
        error                = $null
        document_time_origin = $docOrigin
        vietqr_block         = $vqOut
    }
}

function New-UnrunClipboardBlock {
    return [ordered]@{
        attempted                       = $false
        sentinel_armed                  = $false
        sentinel_hmac_12                = $null
        sequence_before                 = $null
        sequence_after                  = $null
        sequence_delta                  = $null
        sequence_delta_is_one           = $null
        owner_hwnd                      = $null
        owner_pid                       = $null
        owner_in_firefox_tree           = $null
        attribution_status              = 'not_run'
        format_count                    = $null
        poll_iterations                 = 0
        clipboard_changed_after_stage   = $null
        poll_timed_out                  = $false
        clipboard_changed_from_sentinel = $false
        oracle_ok                       = $false
        oracle_error                    = $null
        clipboard_length                = $null
        clipboard_hmac_12               = $null
        correlation_hash_mode           = 'none'
    }
}

function New-UnrunOsClipboardStepReceipt {
    param(
        [string]$StepName,
        $DriverRelForward,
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
    if ([string]::IsNullOrEmpty($DriverRelForward)) {
        $phaseRec['driver_path'] = $null
    }
    if ([string]::IsNullOrEmpty($DriverSha256)) {
        $phaseRec['driver_sha256'] = $null
    }
    $phaseRec['step'] = $StepName
    $phaseRec['driver_error_code'] = $null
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
        [hashtable]$TouchState = $null,
        [byte[]]$EphemeralHmacKey = $null,
        [bool]$IsPrivateStepDriver = $false
    )

    $clipBlock = New-UnrunClipboardBlock
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $sentinel = 'bh07-clip-sentinel-' + ([guid]::NewGuid().ToString('N').Substring(0, 16))
    $clipBlock['sentinel_hmac_12'] = Get-BytesHmac12Hex -Bytes ($utf8NoBom.GetBytes($sentinel)) -HmacKey $EphemeralHmacKey
    $stepRunCodeArgvSanitized = if ($IsPrivateStepDriver) {
        @($RunCodeArgv | ForEach-Object { if ($_ -like '--filename=*') { '--filename=[ephemeral-private-redacted]' } else { $_ } })
    } else {
        $RunCodeArgv
    }
    $receiptDriverPath = if ($IsPrivateStepDriver) { $null } else { $DriverInfo.rel_forward }
    $receiptDriverSha = if ($IsPrivateStepDriver) { $null } else { $DriverInfo.sha256 }

    try {
        $preSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
        if ($null -eq $preSnap -or $null -eq $preSnap['sequence'] -or ([uint64]$preSnap['sequence']) -eq 0UL) {
            throw 'CLIPBOARD_SEQUENCE_ZERO_PRE_STEP'
        }
        $preSeq = [uint64]$preSnap['sequence']
        $setRes = $null
        try {
            $setRes = & $ClipOps.SetText $sentinel
            if ($null -ne $TouchState) { $TouchState['Touched'] = $true }
        } catch {
            if (Test-ClipboardModifiedException -Exception $_.Exception) {
                if ($null -ne $TouchState) { $TouchState['Touched'] = $true }
            }
            throw
        }
        $expectedArmHwnd = if ($null -ne $setRes -and ($setRes -is [System.Collections.IDictionary]) -and $setRes.Contains('harness_owner_hwnd')) {
            [string]$setRes['harness_owner_hwnd']
        } else {
            ''
        }
        $armedSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
        $readBack = $armedSnap['text']
        $armedSeq = if ($null -ne $armedSnap['sequence']) { [uint64]$armedSnap['sequence'] } else { 0UL }
        $armedPid = if ($null -ne $armedSnap['owner_pid']) { [int]$armedSnap['owner_pid'] } else { 0 }
        $armedHwnd = if ($null -ne $armedSnap['owner_hwnd']) { [string]$armedSnap['owner_hwnd'] } else { '' }
        $armSeqDelta = if ($armedSeq -ge $preSeq) {
            [uint64]($armedSeq - $preSeq)
        } elseif ($armedSeq -gt 0UL) {
            [uint64](($armedSeq - $preSeq) -band 0xFFFFFFFFUL)
        } else {
            0UL
        }
        $armTextOk = [string]::Equals($readBack, $sentinel, [System.StringComparison]::Ordinal)
        $armSeqOk = ($armedSeq -gt 0UL) -and ($armSeqDelta -ge 1UL)
        $armPidOk = ($armedPid -eq $PID)
        $armHwndOk = (-not [string]::IsNullOrWhiteSpace($armedHwnd)) -and ($armedHwnd -cne '0x00000000') -and (-not [string]::IsNullOrWhiteSpace($expectedArmHwnd)) -and ($armedHwnd -ceq $expectedArmHwnd)
        if ((-not $armTextOk) -or (-not $armSeqOk) -or (-not $armPidOk) -or (-not $armHwndOk)) {
            $stepRec = New-UnrunOsClipboardStepReceipt -StepName $StepName -DriverRelForward $receiptDriverPath -DriverSha256 $receiptDriverSha -RunCodeArgv $stepRunCodeArgvSanitized -PreconditionSample $PreconditionSample -PreconditionCheck $PreconditionCheck -Verdict 'ERROR' -CaseError 'CLIPBOARD_SENTINEL_VERIFY_FAILED'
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
        $seqBefore = $armedSeq
        $clipBlock['sentinel_armed'] = $true
        $clipBlock['sequence_before'] = $seqBefore
    } catch {
        $stepRec = New-UnrunOsClipboardStepReceipt -StepName $StepName -DriverRelForward $receiptDriverPath -DriverSha256 $receiptDriverSha -RunCodeArgv $stepRunCodeArgvSanitized -PreconditionSample $PreconditionSample -PreconditionCheck $PreconditionCheck -Verdict 'ERROR' -CaseError 'CLIPBOARD_PRE_STEP_FAILED'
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

    if ($IsPrivateStepDriver) {
        $script:OsClipPrivateLogPolicy = @{
            TargetLogFullPath = $DriverLogFullPath
            HmacKey           = $EphemeralHmacKey
        }
    }
    try {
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
    } finally {
        $script:OsClipPrivateLogPolicy = $null
    }

    $stepReceipt = $stageRes.phase_receipt
    $stepReceipt['step'] = $StepName
    $stepReceipt['driver_error_code'] = if ($null -ne $stepReceipt['driver_result']) { $stepReceipt['driver_result']['driver_error_code'] } else { $null }
    $stepReceipt['clipboard'] = $clipBlock

    if ($IsPrivateStepDriver) {
        $stepReceipt['driver_path'] = $null
        $stepReceipt['run_code_argv'] = $stepRunCodeArgvSanitized
        $stepReceipt['driver_sha256'] = $null
        $stepReceipt['driver_raw_output_sha256'] = $null
        $stepReceipt['driver_hash_policy'] = 'ephemeral_hmac_sha256_unkeyed_omitted'
        try {
            $stepReceipt['driver_hmac_12'] = Get-BytesHmac12Hex -Bytes ([System.IO.File]::ReadAllBytes($DriverInfo.full_path)) -HmacKey $EphemeralHmacKey
        } catch {
            $stepReceipt['driver_hmac_12'] = $null
        }
        $redactionOk = $true
        if (Test-Path -LiteralPath $DriverLogFullPath) {
            try {
                $logObj = Get-Content -LiteralPath $DriverLogFullPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
                if ($null -eq $logObj -or ($null -ne $logObj['raw_output_sha256']) -or ([string]$logObj['raw_output_hmac_12'] -cnotmatch '\A[0-9a-f]{12}\z')) {
                    $redactionOk = $false
                } else {
                    $stepReceipt['driver_log_sha256'] = Get-BytesSha256Hex -Bytes ([System.IO.File]::ReadAllBytes($DriverLogFullPath))
                }
            } catch {
                $redactionOk = $false
            }
        } elseif ($stageRes.stage_verdict -ceq 'PASS') {
            $redactionOk = $false
        }
        if (-not $redactionOk) {
            $stepReceipt['driver_log_scrub_error'] = $true
            $stepReceipt['verdict'] = 'ERROR'
            $stepReceipt['case_error'] = 'DRIVER_LOG_REDACTION_FAILED'
            return [ordered]@{
                step_verdict            = 'ERROR'
                case_error              = 'DRIVER_LOG_REDACTION_FAILED'
                collection_ok           = $false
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
    }

    $stepVerdict = $stageRes.stage_verdict
    $stepCaseError = $stageRes.case_error
    if ($stepCaseError -ceq 'PHASE2_PRECONDITION_FAILED') {
        $stepCaseError = 'PRECONDITION_FAILED'
        $stepReceipt['case_error'] = 'PRECONDITION_FAILED'
    }

    if ($stepVerdict -cne 'PASS') {
        if ($null -ne $stageRes.parsed_fail_object -and ($stageRes.parsed_fail_object -is [System.Collections.IDictionary]) -and $stageRes.parsed_fail_object.Contains('error_code')) {
            $failCode = $stageRes.parsed_fail_object['error_code']
            if ($failCode -is [string] -and ($failCode -ceq 'DOCUMENT_CHANGED' -or $failCode -ceq 'UNEXPECTED_URL')) {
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
    if ($null -ne $payloadCheck.vietqr_block) {
        $stepReceipt['vietqr_block'] = $payloadCheck.vietqr_block
    }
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

    # Poll OS clipboard atomically (text + owner_hwnd + owner_pid + sequence + format_count) until changed or deadline
    $clipBlock['attempted'] = $true
    $clipDeadline = [datetime]::UtcNow.AddMilliseconds($ClipboardTimeoutMs)
    $clipReadErr = $false
    $clipText = $null
    $lastSnap = $null
    $changedFromSentinel = $false
    $pollTimedOut = $false
    $pollIter = 0

    while ($true) {
        $pollIter++
        try {
            $curSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
            if ($null -eq $curSnap -or (-not ($curSnap -is [System.Collections.IDictionary])) -or (-not $curSnap.Contains('sequence'))) {
                throw 'Invalid clipboard snapshot'
            }
            $clipReadErr = $false
            $lastSnap = $curSnap
            $curVal = $curSnap['text']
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

    $seqAfter = if ($null -ne $lastSnap -and $null -ne $lastSnap['sequence']) { [uint64]$lastSnap['sequence'] } else { $null }
    $seqDelta = if ($null -ne $seqAfter) {
        if ($seqAfter -ge $seqBefore) {
            [uint64]($seqAfter - $seqBefore)
        } elseif ($seqAfter -gt 0UL) {
            [uint64](($seqAfter - $seqBefore) -band 0xFFFFFFFFUL)
        } else {
            0UL
        }
    } else {
        $null
    }
    $ownerHwndSeen = if ($null -ne $lastSnap -and $null -ne $lastSnap['owner_hwnd']) { [string]$lastSnap['owner_hwnd'] } else { $null }
    $ownerPidSeen = if ($null -ne $lastSnap -and $null -ne $lastSnap['owner_pid']) { [int]$lastSnap['owner_pid'] } else { $null }
    $fmtCountSeen = if ($null -ne $lastSnap -and $null -ne $lastSnap['format_count']) { [int]$lastSnap['format_count'] } else { $null }

    $clipBlock['sequence_after'] = $seqAfter
    $clipBlock['sequence_delta'] = $seqDelta
    $clipBlock['sequence_delta_is_one'] = if ($null -ne $seqDelta) { ($seqDelta -eq 1UL) } else { $null }
    $clipBlock['owner_hwnd'] = $ownerHwndSeen
    $clipBlock['owner_pid'] = $ownerPidSeen
    $clipBlock['format_count'] = $fmtCountSeen
    $clipBlock['poll_iterations'] = $pollIter
    $clipBlock['clipboard_changed_after_stage'] = ($pollIter -gt 1)
    $clipBlock['poll_timed_out'] = $pollTimedOut
    $clipBlock['clipboard_changed_from_sentinel'] = $changedFromSentinel

    if ($clipReadErr) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_READ_FAILED'
        $clipBlock['attribution_status'] = 'clipboard_read_failed'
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

    if ($null -ne $seqAfter -and $seqAfter -eq 0UL) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_SEQUENCE_INVALID'
        $clipBlock['attribution_status'] = 'sequence_zero'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_SEQUENCE_INVALID'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_SEQUENCE_INVALID'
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
        $clipBlock['attribution_status'] = 'no_non_empty_change_from_sentinel'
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

    if ($null -eq $seqDelta -or $seqDelta -lt 1UL) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_SEQUENCE_INVALID'
        $clipBlock['attribution_status'] = 'sequence_delta_not_positive'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_SEQUENCE_INVALID'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_SEQUENCE_INVALID'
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

    if ([string]::IsNullOrWhiteSpace($ownerHwndSeen) -or $ownerHwndSeen -eq '0x00000000' -or $null -eq $ownerPidSeen -or $ownerPidSeen -le 0) {
        $clipBlock['owner_in_firefox_tree'] = $false
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_OWNER_UNKNOWN'
        $clipBlock['attribution_status'] = 'missing_clipboard_owner'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_OWNER_UNKNOWN'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_OWNER_UNKNOWN'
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

    # Refresh owned Firefox PID tree before writer attribution so newly spawned Firefox child processes are recognized cleanly
    $verifiedTrackedMap = $stageRes.updated_tracked_pid_map
    $verifiedPids = [int[]]$stageRes.active_pids
    $provAmbiguous = $stageRes.pid_ambiguous
    $provReused = $stageRes.pid_reused
    $provCapped = $stageRes.pids_capped

    $provSnap = & $GetProcsBlock $false $ProcessQueryTimeoutMs
    if (-not $provSnap.Ok) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = $provSnap.Error
        $clipBlock['attribution_status'] = 'process_query_failed'
        $stepReceipt['verdict'] = 'ERROR'
        $stepReceipt['case_error'] = $provSnap.Error
        return [ordered]@{
            step_verdict            = 'ERROR'
            case_error              = $provSnap.Error
            collection_ok           = $false
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $provAmbiguous
            pid_reused              = $provReused
            pids_capped             = $provCapped
            updated_tracked_pid_map = $verifiedTrackedMap
            active_pids             = $verifiedPids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    $provUpdate = Update-TrackedFirefoxPids `
        -TrackedPidMap $verifiedTrackedMap `
        -CurrentProcesses $provSnap.Processes `
        -OpenStartedUtc $OpenStartedUtc `
        -ExpectedCacheRoot $ExpectedCacheRoot `
        -BeforeProcesses $BeforeProcs `
        -OwnedLauncherMap $OwnedLauncherMap `
        -SessionName $SessionName `
        -RunConfigRelPath $CfgRelForward
    $verifiedTrackedMap = $provUpdate.updated_pid_map
    if ($provUpdate.reused_detected) { $provReused = $true }
    if ($provUpdate.ambiguous_detected) { $provAmbiguous = $true }
    if ($provUpdate.pids_capped) { $provCapped = $true }
    if ($provReused -or $provAmbiguous -or $provCapped) {
        $provErr = if ($provAmbiguous) { 'AMBIGUOUS_FIREFOX_ROOT' } elseif ($provCapped) { 'PID_TREE_CAPPED' } else { 'FIREFOX_PID_REUSED_OR_LOST' }
        $clipBlock['owner_in_firefox_tree'] = $false
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = $provErr
        $clipBlock['attribution_status'] = 'pid_tree_ambiguous_or_reused'
        $stepReceipt['verdict'] = 'ERROR'
        $stepReceipt['case_error'] = $provErr
        return [ordered]@{
            step_verdict            = 'ERROR'
            case_error              = $provErr
            collection_ok           = $false
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $provAmbiguous
            pid_reused              = $provReused
            pids_capped             = $provCapped
            updated_tracked_pid_map = $verifiedTrackedMap
            active_pids             = @($provUpdate.active_pids)
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    $verifiedPids = @($provUpdate.active_pids)
    $ownerInFirefoxTree = ($verifiedPids -contains $ownerPidSeen)
    $clipBlock['owner_in_firefox_tree'] = $ownerInFirefoxTree
    if (-not $ownerInFirefoxTree) {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_WRITER_NOT_FIREFOX'
        $clipBlock['attribution_status'] = 'writer_outside_owned_firefox_tree'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_WRITER_NOT_FIREFOX'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_WRITER_NOT_FIREFOX'
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $provAmbiguous
            pid_reused              = $provReused
            pids_capped             = $provCapped
            updated_tracked_pid_map = $verifiedTrackedMap
            active_pids             = $verifiedPids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    # Immediate confirmation snapshot to detect post-poll interference before scoring oracle
    try {
        $confirmSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
        $confirmSeq = if ($null -ne $confirmSnap['sequence']) { [uint64]$confirmSnap['sequence'] } else { 0UL }
        $confirmPid = if ($null -ne $confirmSnap['owner_pid']) { [int]$confirmSnap['owner_pid'] } else { 0 }
        if ($confirmSeq -ne $seqAfter -or $confirmPid -ne $ownerPidSeen -or (-not [string]::Equals([string]$confirmSnap['text'], $clipText, [System.StringComparison]::Ordinal))) {
            $postErr = if ($confirmPid -ne $ownerPidSeen -and (-not ($verifiedPids -contains $confirmPid))) { 'CLIPBOARD_WRITER_NOT_FIREFOX' } else { 'CLIPBOARD_SEQUENCE_INVALID' }
            $clipBlock['owner_in_firefox_tree'] = if ($confirmPid -ne $ownerPidSeen) { ($verifiedPids -contains $confirmPid) } else { $ownerInFirefoxTree }
            $clipBlock['oracle_ok'] = $false
            $clipBlock['oracle_error'] = $postErr
            $clipBlock['attribution_status'] = 'post_poll_clipboard_mutated'
            $stepReceipt['verdict'] = 'FAIL'
            $stepReceipt['case_error'] = $postErr
            return [ordered]@{
                step_verdict            = 'FAIL'
                case_error              = $postErr
                collection_ok           = $stageRes.collection_ok
                run_invalid_occluded    = $stageRes.run_invalid_occluded
                cleanup_ok              = $stageRes.cleanup_ok
                cleanup_error           = $stageRes.cleanup_error
                pid_ambiguous           = $provAmbiguous
                pid_reused              = $provReused
                pids_capped             = $provCapped
                updated_tracked_pid_map = $verifiedTrackedMap
                active_pids             = $verifiedPids
                document_time_origin    = $payloadCheck.document_time_origin
                step_receipt            = $stepReceipt
            }
        }
    } catch {
        $clipBlock['oracle_ok'] = $false
        $clipBlock['oracle_error'] = 'CLIPBOARD_READ_FAILED'
        $clipBlock['attribution_status'] = 'post_poll_read_failed'
        $stepReceipt['verdict'] = 'FAIL'
        $stepReceipt['case_error'] = 'CLIPBOARD_READ_FAILED'
        return [ordered]@{
            step_verdict            = 'FAIL'
            case_error              = 'CLIPBOARD_READ_FAILED'
            collection_ok           = $stageRes.collection_ok
            run_invalid_occluded    = $stageRes.run_invalid_occluded
            cleanup_ok              = $stageRes.cleanup_ok
            cleanup_error           = $stageRes.cleanup_error
            pid_ambiguous           = $provAmbiguous
            pid_reused              = $provReused
            pids_capped             = $provCapped
            updated_tracked_pid_map = $verifiedTrackedMap
            active_pids             = $verifiedPids
            document_time_origin    = $payloadCheck.document_time_origin
            step_receipt            = $stepReceipt
        }
    }

    $clipBlock['attribution_status'] = 'verified_firefox_tree'

    $oracleRes = if ($StepName -ceq 'cohost_copy') {
        Test-CohostClipboardOracle -Text $clipText -HmacKey $EphemeralHmacKey
    } else {
        Test-GuestClipboardOracle -ActualText $clipText -ExpectedText $ExpectedGuestValue -HmacKey $EphemeralHmacKey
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
            pid_ambiguous           = $provAmbiguous
            pid_reused              = $provReused
            pids_capped             = $provCapped
            updated_tracked_pid_map = $verifiedTrackedMap
            active_pids             = $verifiedPids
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
        pid_ambiguous           = $provAmbiguous
        pid_reused              = $provReused
        pids_capped             = $provCapped
        updated_tracked_pid_map = $verifiedTrackedMap
        active_pids             = $verifiedPids
        document_time_origin    = $payloadCheck.document_time_origin
        step_receipt            = $stepReceipt
    }
}

function Write-PrivateOsClipboardDriver {
    param(
        [string]$TargetPath,
        [string]$Directory,
        [System.Collections.IDictionary]$Driver,
        [System.Collections.Generic.List[string]]$CreatedFiles
    )
    $dirItem = Get-Item -LiteralPath $Directory -Force
    if (-not $dirItem.PSIsContainer -or ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or
        [System.IO.Path]::GetDirectoryName($TargetPath) -ine $Directory) {
        Fail-Guard 'PRIVATE_DRIVER_WRITE_FAILED' 'invalid directory for ephemeral driver'
    }
    $stream = [System.IO.FileStream]::new($TargetPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $CreatedFiles.Add($TargetPath)
        $stream.Write($Driver['bytes'], 0, $Driver['bytes'].Length)
    } finally {
        $stream.Dispose()
    }
    $null = Assert-FileSafeSingleLink -FilePath $TargetPath -ExpectedDirFull $Directory -ErrorCode 'PRIVATE_DRIVER_WRITE_FAILED'
    Assert-WrittenFileSha256 -FilePath $TargetPath -ExpectedSha256 $Driver['sha256']
}

function Remove-VerifiedPrivateRunArtifacts {
    param(
        [string]$PrivateDirFull,
        [string]$PrivateRootFull,
        [bool]$DirCreatedByRun = $false,
        [string[]]$ExplicitFilePaths = @()
    )
    $allDeleted = $true
    if (-not $DirCreatedByRun -or [string]::IsNullOrWhiteSpace($PrivateDirFull) -or [string]::IsNullOrWhiteSpace($PrivateRootFull)) {
        return $false
    }
    $canonRoot = [System.IO.Path]::GetFullPath($PrivateRootFull)
    $canonDir = [System.IO.Path]::GetFullPath($PrivateDirFull)
    $rootPrefix = $canonRoot.TrimEnd('\') + '\'
    if (-not $canonDir.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    foreach ($dir in @($canonRoot, $canonDir)) {
        try {
            if (-not (Test-Path -LiteralPath $dir)) { continue }
            $di = Get-Item -LiteralPath $dir -Force
            if (-not $di.PSIsContainer -or ($di.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $di.LinkTarget)) {
                return $false
            }
        } catch {
            return $false
        }
    }

    foreach ($ep in $ExplicitFilePaths) {
        if ([string]::IsNullOrWhiteSpace($ep)) { continue }
        $tp = [System.IO.Path]::GetFullPath($ep)
        if ([System.IO.Path]::GetDirectoryName($tp) -ine $canonDir) {
            $allDeleted = $false
            continue
        }
        if (Test-Path -LiteralPath $tp) {
            try {
                $null = Assert-FileSafeSingleLink -FilePath $tp -ExpectedDirFull $canonDir -ErrorCode 'PRIVATE_DRIVER_CLEANUP_FAILED'
                $fi = Get-Item -LiteralPath $tp -Force
                if ($fi.IsReadOnly) {
                    $fi.IsReadOnly = $false
                }
                [System.IO.File]::Delete($tp)
            } catch {
                $allDeleted = $false
            }
        }
        if ([System.IO.File]::Exists($tp) -or (Test-Path -LiteralPath $tp)) {
            $allDeleted = $false
        }
    }

    if (Test-Path -LiteralPath $canonDir) {
        try {
            [System.IO.Directory]::Delete($canonDir, $false)
        } catch {
            $allDeleted = $false
        }
        if ([System.IO.Directory]::Exists($canonDir) -or (Test-Path -LiteralPath $canonDir)) {
            $allDeleted = $false
        }
    }

    return $allDeleted
}

function Get-PlaywrightCliSinkInventory {
    param([string]$RepoRoot)
    $sinkFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot '.playwright-cli'))
    $map = @{}
    if (-not (Test-Path -LiteralPath $sinkFull)) {
        return [ordered]@{ exists = $false; valid = $true; error = $null; files = $map }
    }
    try {
        $dInfo = Get-Item -LiteralPath $sinkFull -Force
        if (($dInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $dInfo.LinkTarget) -or (-not $dInfo.PSIsContainer)) {
            return [ordered]@{ exists = $true; valid = $false; error = 'CLI_SINK_PREINVENTORY_FAILED'; files = @{} }
        }
        foreach ($f in @(Get-ChildItem -LiteralPath $sinkFull -Force -File -Recurse)) {
            if (($f.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $f.LinkTarget)) {
                return [ordered]@{ exists = $true; valid = $false; error = 'CLI_SINK_PREINVENTORY_FAILED'; files = @{} }
            }
            $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
            $map[[System.IO.Path]::GetFullPath($f.FullName)] = [ordered]@{
                sha256 = (Get-BytesSha256Hex -Bytes $bytes)
                length = $bytes.Length
            }
        }
        return [ordered]@{ exists = $true; valid = $true; error = $null; files = $map }
    } catch {
        return [ordered]@{ exists = $true; valid = $false; error = 'CLI_SINK_PREINVENTORY_FAILED'; files = @{} }
    }
}

function Complete-PlaywrightCliSinkAudit {
    param(
        [string]$RepoRoot,
        [hashtable]$PreInventory,
        [string[]]$CanaryValues = @()
    )
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $sinkFull = [System.IO.Path]::GetFullPath((Join-Path $canonRepo '.playwright-cli'))
    $scanTerms = @($CanaryValues | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $scanPerformed = ($scanTerms.Count -gt 0)

    if ($null -eq $PreInventory -or ($PreInventory['valid'] -ne $true)) {
        return [ordered]@{
            sink_rel                        = '.playwright-cli'
            audit_ok                        = $false
            audit_error                     = 'CLI_SINK_PREINVENTORY_FAILED'
            sink_dir_valid                  = $false
            pre_existing_count              = 0
            new_or_modified_count           = 0
            modified_preexisting_count      = 0
            private_canary_scan_performed   = $scanPerformed
            private_canary_detected         = $false
            canary_match_count              = 0
            canary_relative_paths           = @()
            cleanup_deleted_new_files_count = 0
            cleanup_delete_errors_count     = 0
            claim_boundary                  = 'Pre-inventory failed; .playwright-cli/ left untouched on disk.'
        }
    }

    $preFiles = if ($PreInventory.Contains('files')) { $PreInventory['files'] } else { @{} }
    if (-not (Test-Path -LiteralPath $sinkFull)) {
        return [ordered]@{
            sink_rel                        = '.playwright-cli'
            audit_ok                        = $true
            audit_error                     = $null
            sink_dir_valid                  = $true
            pre_existing_count              = $preFiles.Count
            new_or_modified_count           = 0
            modified_preexisting_count      = 0
            private_canary_scan_performed   = $scanPerformed
            private_canary_detected         = $false
            canary_match_count              = 0
            canary_relative_paths           = @()
            cleanup_deleted_new_files_count = 0
            cleanup_delete_errors_count     = 0
            claim_boundary                  = 'External .playwright-cli/ sink does not exist; zero files created or deleted.'
        }
    }

    $newCount = 0
    $modPreCount = 0
    $canaryMatchCount = 0
    $canaryDetected = $false
    $canaryRelPaths = [System.Collections.Generic.List[string]]::new()
    $utf8Decode = [System.Text.UTF8Encoding]::new($false, $false)

    try {
        $dInfo = Get-Item -LiteralPath $sinkFull -Force
        if (($dInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $dInfo.LinkTarget) -or (-not $dInfo.PSIsContainer)) {
            throw 'Invalid sink dir'
        }
        foreach ($pf in @(Get-ChildItem -LiteralPath $sinkFull -Force -File -Recurse)) {
            if (($pf.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $pf.LinkTarget)) {
                throw 'Reparse file in sink'
            }
            $canonP = [System.IO.Path]::GetFullPath($pf.FullName)
            $isPre = $preFiles.ContainsKey($canonP)
            $bytes = [System.IO.File]::ReadAllBytes($canonP)
            $curSha = Get-BytesSha256Hex -Bytes $bytes
            $changedOrNew = (-not $isPre) -or ($preFiles[$canonP]['sha256'] -cne $curSha)
            if ($changedOrNew) {
                $newCount++
                if ($isPre) { $modPreCount++ }
                if ($scanPerformed) {
                    $txt = $utf8Decode.GetString($bytes)
                    $fileHit = $false
                    foreach ($term in $scanTerms) {
                        if ($txt.Contains($term, [System.StringComparison]::Ordinal)) {
                            $canaryDetected = $true
                            $canaryMatchCount++
                            $fileHit = $true
                        }
                    }
                    if ($fileHit) {
                        $relFwd = ([System.IO.Path]::GetRelativePath($canonRepo, $canonP)).Replace('\', '/')
                        [void]$canaryRelPaths.Add($relFwd)
                    }
                }
            }
        }
    } catch {
        return [ordered]@{
            sink_rel                        = '.playwright-cli'
            audit_ok                        = $false
            audit_error                     = 'CLI_SINK_POSTINVENTORY_FAILED'
            sink_dir_valid                  = $false
            pre_existing_count              = $preFiles.Count
            new_or_modified_count           = $newCount
            modified_preexisting_count      = $modPreCount
            private_canary_scan_performed   = $scanPerformed
            private_canary_detected         = $canaryDetected
            canary_match_count              = $canaryMatchCount
            canary_relative_paths           = [string[]]$canaryRelPaths.ToArray()
            cleanup_deleted_new_files_count = 0
            cleanup_delete_errors_count     = 0
            claim_boundary                  = 'Post-inventory of .playwright-cli/ failed; no files deleted.'
        }
    }

    return [ordered]@{
        sink_rel                        = '.playwright-cli'
        audit_ok                        = $true
        audit_error                     = if ($canaryDetected) { 'CLI_SINK_CANARY_DETECTED' } else { $null }
        sink_dir_valid                  = $true
        pre_existing_count              = $preFiles.Count
        new_or_modified_count           = $newCount
        modified_preexisting_count      = $modPreCount
        private_canary_scan_performed   = $scanPerformed
        private_canary_detected         = $canaryDetected
        canary_match_count              = $canaryMatchCount
        canary_relative_paths           = [string[]]$canaryRelPaths.ToArray()
        cleanup_deleted_new_files_count = 0
        cleanup_delete_errors_count     = 0
        claim_boundary                  = 'Wrapper controls stdout, receipt, and wrapper-normalized logs; .playwright-cli/ is inventoried and canary-scanned ONLY without deleting files (operator handles host sink cleanup; any detected canary blocks PASS).'
    }
}

function Invoke-OsClipboardAtomicClear {
    param(
        [hashtable]$ClipOps,
        [int]$HarnessPid,
        [int[]]$AllowedFirefoxPids = @()
    )
    if ($null -eq $ClipOps) {
        throw 'ClipOps missing'
    }
    if ($ClipOps.Contains('ClearIfExpected') -and $null -ne $ClipOps.ClearIfExpected) {
        return (& $ClipOps.ClearIfExpected $HarnessPid $AllowedFirefoxPids)
    }
    $preSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
    $fmtPre = if ($null -ne $preSnap['format_count']) { [int]$preSnap['format_count'] } else { 0 }
    $hasUniPre = [bool]$preSnap['has_unicode_text']
    $obsPid = if ($null -ne $preSnap['owner_pid']) { [int]$preSnap['owner_pid'] } else { 0 }
    $hasData = ($fmtPre -gt 0 -or $hasUniPre)
    $pidAllowed = ($obsPid -eq $HarnessPid) -or ($obsPid -gt 0 -and ($AllowedFirefoxPids -contains $obsPid))
    if ($hasData -and (-not $pidAllowed)) {
        return [ordered]@{
            action             = if ($obsPid -le 0) { 'skipped_unknown_owner' } else { 'skipped_external_owner' }
            cleared_verified   = $false
            observed_owner_pid = $obsPid
            format_count_after = $fmtPre
            has_unicode_after  = $hasUniPre
        }
    }
    & $ClipOps.Clear
    $afterSnap = Read-ClipOpsSnapshot -ClipOps $ClipOps
    $afterFmt = if ($null -ne $afterSnap['format_count']) { [int]$afterSnap['format_count'] } else { -1 }
    $afterVal = $afterSnap['text']
    $afterUni = [bool]$afterSnap['has_unicode_text']
    $verified = ($afterFmt -eq 0 -and (-not $afterUni) -and [string]::IsNullOrEmpty($afterVal))
    return [ordered]@{
        action             = if ($verified) { 'cleared_and_verified' } else { 'clear_leftover_formats' }
        cleared_verified   = $verified
        observed_owner_pid = $obsPid
        format_count_after = $afterFmt
        has_unicode_after  = $afterUni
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
    $privateRootRel = '.build/bh07-osclip-private'
    $privateOutInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $privateRootRel -InvocationId $invocationId -DryRunOnly $true

    $canonRepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
    $canonOutRoot = [System.IO.Path]::GetFullPath((Join-Path $canonRepoRoot ($outInfo.out_dir_rel_forward.Replace('/', '\'))))
    $canonPrivateRoot = [System.IO.Path]::GetFullPath((Join-Path $canonRepoRoot ($privateRootRel.Replace('/', '\'))))
    $outPrefix = $canonOutRoot.TrimEnd('\') + '\'
    $privPrefix = $canonPrivateRoot.TrimEnd('\') + '\'
    if (($canonOutRoot -ieq $canonPrivateRoot) -or $canonOutRoot.StartsWith($privPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or $canonPrivateRoot.StartsWith($outPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Fail-Guard 'GUARD_INVALID_OUT_DIR' '-OutDir cannot equal, contain, or reside inside .build/bh07-osclip-private'
    }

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

    $runSubDirRel = $outInfo.run_sub_dir_rel_forward
    $runSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($runSubDirRel.Replace('/', '\'))))
    $privateSubDirRel = $privateOutInfo.run_sub_dir_rel_forward
    $privateSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($privateSubDirRel.Replace('/', '\'))))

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
    $step1DriverRelForward = "$privateSubDirRel/$step1DriverLeaf"
    $step1DriverLogRelForward = "$runSubDirRel/$runId-step1-driver.log"

    $step2Name = if ($Mode -ceq 'guest_qr') { 'guest_copy_reference' } else { $null }
    $step2DriverLeaf = if ($Mode -ceq 'guest_qr') { "$runId-step2-guest-reference.js" } else { $null }
    $step2DriverRelForward = if ($Mode -ceq 'guest_qr') { "$privateSubDirRel/$step2DriverLeaf" } else { $null }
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
        writer_provenance_api                 = 'user32.dll!GetClipboardOwner+GetWindowThreadProcessId'
        writer_provenance_limits              = 'Host operates under declared single-user dedicated test machine premise (no concurrent external clipboard/playwright-cli actors). Win32 GetClipboardOwner identifies the window owning clipboard at snapshot time; same-desktop processes at equal UIPI could still race OpenClipboard or read via async monitors.'
        format_empty_verification_api         = 'user32.dll!CountClipboardFormats'
        correlation_hash_mode                 = 'ephemeral_hmac_sha256_per_run_key_discarded'
        comparison_rule_guest                 = 'exact_ordinal_no_trim_no_crlf_normalization'
        comparison_rule_cohost                = 'exact_session_title_plus_exact_counts_2_0_2_and_zero_forbidden_patterns'
        sequence_number_api                   = 'user32.dll!GetClipboardSequenceNumber'
        sequence_delta_rule                   = 'must_be_>=1_and_sequence_nonzero'
        sequence_delta_not_one_interpretation = 'recorded_only_not_auto_concluded_when_attributed_to_firefox_tree'
        vietqr_block_scope                    = 'context_route_installed_per_guest_run_code_with_separate_counters'
        vietqr_inter_step_coverage            = 'route_coverage_unverified_between_step1_run_code_end_and_step2_guard_installation'
        vietqr_route_kept_active_semantics    = 'driver_did_not_unroute_on_return_wrapper_lifetime_unverified'
        vietqr_final_snapshot                 = 'after_guest_fee_document_retires_to_about_blank'
        vietqr_post_close_telemetry           = 'not_observable_after_cli_close_declared_limit'
        cli_sink_audit_policy                 = 'inventory_and_canary_scan_only_never_delete'
        operator_host_clipboard_constraint    = 'Dedicated single-user test machine: operator must not copy or run concurrent playwright-cli/clipboard tools during run.'
    }

    if ($DryRun) {
        $dryPlan = [ordered]@{
            schema_version                 = 2
            mode_type                      = 'os_clipboard'
            dry_run                        = $true
            ok                             = $true
            error                          = $null
            invocation_id                  = $invocationId
            label                          = $Label
            mode                           = $Mode
            browser_guard_mode             = 'precondition'
            session                        = $sessionName
            same_session_planned           = ($Mode -ceq 'guest_qr')
            out_dir                        = $outInfo.out_dir_rel_forward
            run_sub_dir                    = $runSubDirRel
            private_driver_dir             = $privateSubDirRel
            private_driver_ephemeral       = $true
            receipt_path                   = $receiptRelForward
            scenario_template_path         = $fixedTemplateRel
            scenario_template_sha256       = $tplSha256
            expected_receiver_path         = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.rel_forward } else { $null }
            expected_receiver_file_present = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.present } else { $null }
            config                         = $modeSpec.config_obj
            config_path                    = $cfgRelForward
            config_sha256                  = $modeSpec.config_sha256
            observer_path                  = $fixedObserverRel
            open_argv                      = $openArgv
            step1_name                     = $step1Name
            step1_driver_path              = $step1DriverRelForward
            step1_run_code_argv            = $step1RunCodeArgv
            step2_name                     = $step2Name
            step2_driver_path              = $step2DriverRelForward
            step2_run_code_argv            = $step2RunCodeArgv
            close_argv                     = $closeArgv
            measurement_contract           = $measurementContract
            timeouts                       = [ordered]@{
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

    $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $false
    $runSubDirRel = $outInfo.run_sub_dir_rel_forward
    $runSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($runSubDirRel.Replace('/', '\'))))

    $clipOps = if ($null -ne $InjectedClipboardOps) { $InjectedClipboardOps } else { Get-DefaultOsClipboardOps }

    $ephemeralHmacKey = [byte[]]::new(32)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($ephemeralHmacKey)
    try {
        $expectedReceiverHmac12 = if ($Mode -ceq 'guest_qr' -and $null -ne $expectedReceiverInfo -and $null -ne $expectedReceiverInfo['raw_bytes']) {
            Get-BytesHmac12Hex -Bytes $expectedReceiverInfo['raw_bytes'] -HmacKey $ephemeralHmacKey
        } else {
            $null
        }
        $canaryTerms = if ($Mode -ceq 'guest_qr' -and $null -ne $expectedReceiverInfo -and $null -ne $expectedReceiverInfo['data']) {
            @($expectedReceiverInfo['data'].Values)
        } else {
            @()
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
        $clipboardClearedVerified = $null
        $clipboardCleanupAction = 'skipped_untouched'
        $clipboardPreCloseAction = 'skipped_untouched'
        $privateDriverDeletedVerified = $false
        $privateSubDirCreated = $false
        $privateRootFull = $canonPrivateRoot
        $privateDriverPathsCreated = [System.Collections.Generic.List[string]]::new()
        $cliSinkPreInventory = Get-PlaywrightCliSinkInventory -RepoRoot $RepoRoot
        $cliSinkAudit = $null
        $knownOwnedFirefoxPids = [System.Collections.Generic.HashSet[int]]::new()
        $targetRootPids = @()
        $targetPids = @()
        $pidAmbiguous = $false
        $pidReused = $false
        $pidsCapped = $false

        $anyPreconditionFailed = $false
        $isPrivateStep1 = ($Mode -ceq 'guest_qr')
        $step1RunCodeArgvReceipt = if ($isPrivateStep1) {
            @($step1RunCodeArgv | ForEach-Object { if ($_ -like '--filename=*') { '--filename=[ephemeral-private-redacted]' } else { $_ } })
        } else {
            $step1RunCodeArgv
        }
        $step1ReceiptBlock = New-UnrunOsClipboardStepReceipt -StepName $step1Name -DriverRelForward $(if ($isPrivateStep1) { $null } else { $step1DriverRelForward }) -DriverSha256 $null -RunCodeArgv $step1RunCodeArgvReceipt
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
            if ($cliSinkPreInventory['valid'] -ne $true) {
                $caseError = 'CLI_SINK_PREINVENTORY_FAILED'
                $cleanupOk = $false
                if ($null -eq $cleanupError) { $cleanupError = 'CLI_SINK_PREINVENTORY_FAILED' }
                throw 'GUARDED_ABORT:CLI_SINK_PREINVENTORY_FAILED'
            }

            # Create config + ephemeral private driver directory & step1 driver strictly inside try/finally so ANY error triggers verified cleanup
            $cfgFullPath = Join-Path $RepoRoot ($cfgRelForward.Replace('/', '\'))
            Write-Utf8NoBomSafe -FilePath $cfgFullPath -Content $modeSpec.config_json
            Assert-WrittenFileSha256 -FilePath $cfgFullPath -ExpectedSha256 $modeSpec.config_sha256
            if (-not (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgFullPath)) -Mode 'precondition')) {
                Fail-Guard 'GUARD_INVALID_CONFIG' 'written guarded config failed strict schema validation'
            }

            $privateOutInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $privateRootRel -InvocationId $invocationId -DryRunOnly $false
            $privateSubDirCreated = $true
            $privateSubDirRel = $privateOutInfo.run_sub_dir_rel_forward
            $privateSubDirFull = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot ($privateSubDirRel.Replace('/', '\'))))

            $step1Spec = if ($Mode -ceq 'cohost_copy') {
                New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'cohost_copy'
            } else {
                New-OsClipboardStepDriverBytes -TemplateBytes $tplBytesPinned -Step 'guest_copy_account' -ExpectedReceiver $expectedReceiverInfo.data
            }
            $step1DriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $privateSubDirFull $step1DriverLeaf))
            Write-PrivateOsClipboardDriver -TargetPath $step1DriverFullPath -Directory $privateSubDirFull -Driver $step1Spec -CreatedFiles $privateDriverPathsCreated
            $step1DriverSha256 = $step1Spec.sha256
        $step1DriverInfo = [ordered]@{
            full_path   = $step1DriverFullPath
            rel_forward = $step1DriverRelForward
            sha256      = $step1DriverSha256
        }
        if (-not $isPrivateStep1) {
            $step1ReceiptBlock['driver_sha256'] = $step1DriverSha256
        }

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
                    foreach ($tp in $targetPids) { [void]$knownOwnedFirefoxPids.Add([int]$tp) }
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
                    $step1ReceiptBlock = New-UnrunOsClipboardStepReceipt -StepName $step1Name -DriverRelForward $(if ($isPrivateStep1) { $null } else { $step1DriverRelForward }) -DriverSha256 $(if ($isPrivateStep1) { $null } else { $step1DriverSha256 }) -RunCodeArgv $step1RunCodeArgvReceipt -PreconditionSample $s1AfterOpenSample -PreconditionCheck $s1PreCheck -Verdict 'PRECONDITION_FAILED' -CaseError $caseError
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
                        -TouchState $clipboardTouchState `
                        -EphemeralHmacKey $ephemeralHmacKey `
                        -IsPrivateStepDriver $isPrivateStep1

                    $step1ReceiptBlock = $step1Res.step_receipt
                    $trackedPidMap = $step1Res.updated_tracked_pid_map
                    foreach ($tp in $step1Res.active_pids) { [void]$knownOwnedFirefoxPids.Add([int]$tp) }
                    foreach ($mk in $trackedPidMap.Keys) { [void]$knownOwnedFirefoxPids.Add([int]$mk) }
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
                        $step2DriverFullPath = [System.IO.Path]::GetFullPath((Join-Path $privateSubDirFull $step2DriverLeaf))
                        Write-PrivateOsClipboardDriver -TargetPath $step2DriverFullPath -Directory $privateSubDirFull -Driver $step2Spec -CreatedFiles $privateDriverPathsCreated
                        $step2DriverSha256 = $step2Spec.sha256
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
                            foreach ($tp in $preS2Update.active_pids) { [void]$knownOwnedFirefoxPids.Add([int]$tp) }
                            foreach ($mk in $trackedPidMap.Keys) { [void]$knownOwnedFirefoxPids.Add([int]$mk) }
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
                                -TouchState $clipboardTouchState `
                                -EphemeralHmacKey $ephemeralHmacKey `
                                -IsPrivateStepDriver $false

                            $step2ReceiptBlock = $step2Res.step_receipt
                            $trackedPidMap = $step2Res.updated_tracked_pid_map
                            foreach ($tp in $step2Res.active_pids) { [void]$knownOwnedFirefoxPids.Add([int]$tp) }
                            foreach ($mk in $trackedPidMap.Keys) { [void]$knownOwnedFirefoxPids.Add([int]$mk) }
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
        # Clear while Firefox can still be identified as the owner. Closing can leave data without an owner.
        if ($sessionAttempted -and $clipboardTouchState['Touched'] -eq $true) {
            try {
                $preCloseClear = Invoke-OsClipboardAtomicClear -ClipOps $clipOps -HarnessPid $PID -AllowedFirefoxPids @($knownOwnedFirefoxPids)
                $clipboardPreCloseAction = [string]$preCloseClear['action']
            } catch {
                $clipboardPreCloseAction = 'clear_failed'
            }
        }

        # Close the session before verifying clipboard cleanup again.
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

        # Step 2 of cleanup: ONLY clear OS clipboard when harness actually touched clipboard (Touched == $true)
        # Inspect owner & EmptyClipboard + CountClipboardFormats==0 atomically in single open; preserve unknown/external owner (OC3, OC7).
        if ($clipboardTouchState['Touched'] -eq $true) {
            try {
                if ($null -eq $clipOps) {
                    $clipOps = if ($null -ne $InjectedClipboardOps) { $InjectedClipboardOps } else { Get-DefaultOsClipboardOps }
                }
                $externalWriterAlreadyDetected = ($null -ne $step1ReceiptBlock -and ($step1ReceiptBlock['case_error'] -ceq 'CLIPBOARD_WRITER_NOT_FIREFOX')) -or
                    ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['case_error'] -ceq 'CLIPBOARD_WRITER_NOT_FIREFOX'))
                $unknownWriterAlreadyDetected = ($null -ne $step1ReceiptBlock -and ($step1ReceiptBlock['case_error'] -ceq 'CLIPBOARD_OWNER_UNKNOWN')) -or
                    ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['case_error'] -ceq 'CLIPBOARD_OWNER_UNKNOWN'))
                $atomicClearRes = Invoke-OsClipboardAtomicClear -ClipOps $clipOps -HarnessPid $PID -AllowedFirefoxPids @($knownOwnedFirefoxPids)
                $clipboardCleanupAction = [string]$atomicClearRes['action']
                $clipboardClearedVerified = [bool]$atomicClearRes['cleared_verified']
                if ($clipboardCleanupAction -ceq 'cleared_and_verified') {
                    # Cleaned and verified CountClipboardFormats == 0
                } elseif ($clipboardCleanupAction -ceq 'skipped_unknown_owner') {
                    $clipboardClearedVerified = $false
                    if (-not $unknownWriterAlreadyDetected) {
                        $cleanupOk = $false
                        if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_OWNER_UNKNOWN_BEFORE_CLEAR' }
                    }
                } elseif ($clipboardCleanupAction -ceq 'skipped_external_owner') {
                    $clipboardClearedVerified = $false
                    if (-not $externalWriterAlreadyDetected) {
                        $cleanupOk = $false
                        if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_OWNER_LOST_BEFORE_CLEAR' }
                    }
                } else {
                    $clipboardClearedVerified = $false
                    $cleanupOk = $false
                    if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_CLEAR_NOT_EMPTY' }
                }
            } catch {
                $clipboardClearedVerified = $false
                $clipboardCleanupAction = 'clear_failed'
                $cleanupOk = $false
                if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_CLEAR_FAILED' }
            }
        }

        # Step 3 of cleanup: Dispose harness-owned Win32 message-only HWND (OC1)
        if ($null -ne $clipOps -and $clipOps.Contains('Dispose') -and $null -ne $clipOps.Dispose) {
            try {
                & $clipOps.Dispose
            } catch {
                $cleanupOk = $false
                if ($null -eq $cleanupError) { $cleanupError = 'CLIPBOARD_OWNER_DISPOSE_FAILED' }
            }
        }

        # Step 4 of cleanup: Delete ONLY ephemeral private dir/files actually created by THIS run (OC4, OC12)
        if ((-not $privateSubDirCreated) -and ($privateDriverPathsCreated.Count -eq 0)) {
            $privateDriverDeletedVerified = $true
        } else {
            $privateDriverDeletedVerified = Remove-VerifiedPrivateRunArtifacts -PrivateDirFull $privateSubDirFull -PrivateRootFull $privateRootFull -DirCreatedByRun $privateSubDirCreated -ExplicitFilePaths $privateDriverPathsCreated.ToArray()
        }
        if (-not $privateDriverDeletedVerified) {
            $cleanupOk = $false
            if ($null -eq $cleanupError) { $cleanupError = 'PRIVATE_DRIVER_CLEANUP_FAILED' }
        }

        # Step 5 of cleanup: Inventory & canary-scan .playwright-cli/ WITHOUT deleting any sink files (OC5, OC11)
        $cliSinkAudit = Complete-PlaywrightCliSinkAudit -RepoRoot $RepoRoot -PreInventory $cliSinkPreInventory -CanaryValues $canaryTerms
        if ((-not $cliSinkPreInventory['valid']) -or (-not $cliSinkAudit['audit_ok']) -or (-not $cliSinkAudit['sink_dir_valid'])) {
            $cleanupOk = $false
            if ($null -eq $cleanupError) {
                $cleanupError = if ($cliSinkAudit['audit_error']) { [string]$cliSinkAudit['audit_error'] } else { 'CLI_SINK_POSTINVENTORY_FAILED' }
            }
        } elseif ($cliSinkAudit['private_canary_detected'] -eq $true) {
            $cleanupOk = $false
            if ($null -eq $cleanupError) { $cleanupError = 'CLI_SINK_CANARY_DETECTED' }
            if ($null -eq $caseError) { $caseError = 'CLI_SINK_CANARY_DETECTED' }
        }
    }

    $finishedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $externalWriterInSteps = ($null -ne $step1ReceiptBlock -and ($step1ReceiptBlock['case_error'] -ceq 'CLIPBOARD_WRITER_NOT_FIREFOX')) -or
        ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['case_error'] -ceq 'CLIPBOARD_WRITER_NOT_FIREFOX'))
    $unknownWriterInSteps = ($null -ne $step1ReceiptBlock -and ($step1ReceiptBlock['case_error'] -ceq 'CLIPBOARD_OWNER_UNKNOWN')) -or
        ($null -ne $step2ReceiptBlock -and ($step2ReceiptBlock['case_error'] -ceq 'CLIPBOARD_OWNER_UNKNOWN'))
    $unownedSafelySkipped = (($clipboardCleanupAction -ceq 'skipped_external_owner') -and $externalWriterInSteps) -or
        (($clipboardCleanupAction -ceq 'skipped_unknown_owner') -and $unknownWriterInSteps)
    $clipboardClearOk = if ($clipboardTouchState['Touched'] -eq $true) { ($clipboardClearedVerified -eq $true) -or $unownedSafelySkipped } else { $true }
    $closeConditionOk = if ($sessionAttempted) { ($closeExit -eq 0) -and $cleanupOk -and $clipboardClearOk -and $privateDriverDeletedVerified } else { $cleanupOk -and $privateDriverDeletedVerified }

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
        'VIETQR_REQUEST_ESCAPED', 'VIETQR_ROUTE_INCOMPLETE', 'VIETQR_ROUTE_NOT_PERSISTENT', 'VIETQR_ROUTE_NOT_TRIGGERED',
        'CLIPBOARD_READ_FAILED', 'CLIPBOARD_NOT_WRITTEN', 'CLIPBOARD_EMPTY',
        'CLIPBOARD_SEQUENCE_INVALID', 'CLIPBOARD_OWNER_UNKNOWN', 'CLIPBOARD_WRITER_NOT_FIREFOX',
        'CLIPBOARD_VALUE_MISMATCH', 'COHOST_TITLE_MISSING', 'COHOST_COUNTS_MISMATCH',
        'COHOST_FORBIDDEN_CONTENT'
    )

    $cliSinkCleanForPass = ($cliSinkPreInventory['valid'] -eq $true) -and ($null -ne $cliSinkAudit) -and ($cliSinkAudit['audit_ok'] -eq $true) -and ($cliSinkAudit['private_canary_detected'] -ne $true)
    $anyInfraCollectionError = (-not $cliSinkCleanForPass) -or
        ($sessionAttempted -and ($openExit -ne 0)) -or
        (-not $closeConditionOk) -or
        (-not $cleanupOk) -or
        (-not $privateDriverDeletedVerified) -or
        (($openExit -eq 0) -and ($targetPids.Count -eq 0)) -or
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

    $overallInfraOk = (-not $anyInfraCollectionError)
    $overallCollectionOk = (-not $anyPreconditionFailed) -and $overallInfraOk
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
        $overallInfraOk -and
        $closeConditionOk
    } else {
        ($step1ReceiptBlock['verdict'] -ceq 'PASS') -and
        ($step1ReceiptBlock['clipboard']['oracle_ok'] -eq $true) -and
        ($null -ne $step2ReceiptBlock) -and
        ($step2ReceiptBlock['verdict'] -ceq 'PASS') -and
        ($step2ReceiptBlock['clipboard']['oracle_ok'] -eq $true) -and
        ($documentTimeOriginSame -eq $true) -and
        ($sameSessionForSteps -eq $true) -and
        $overallInfraOk -and
        $closeConditionOk
    }

    # Clear verdict precedence (OC3): cleanup/collection ERROR always yields exit 1, never masked by exit 3 or exit 4!
    $verdict = if (-not $overallInfraOk) {
        'ERROR'
    } elseif ($overallRunInvalidOccluded) {
        'RUN_INVALID_OCCLUDED'
    } elseif ($anyPreconditionFailed) {
        'PRECONDITION_FAILED'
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
        schema_version                        = 2
        mode_type                             = 'os_clipboard'
        dry_run                               = $false
        invocation_id                         = $invocationId
        label                                 = $Label
        mode                                  = $Mode
        browser_guard_mode                    = 'precondition'
        ok                                    = ($verdict -ceq 'PASS')
        verdict                               = $verdict
        exit_code                             = $exitCode
        exit_code_convention                  = '0=PASS, 1=GUARD_OR_COLLECTION_OR_CLEANUP_ERROR, 2=DRIVER_OR_ORACLE_FAILED, 3=PRECONDITION_FAILED, 4=RUN_INVALID_OCCLUDED'
        collection_ok                         = $overallCollectionOk
        run_invalid_occluded                  = $overallRunInvalidOccluded
        invalid_reasons                       = [string[]]$overallInvalidReasons.ToArray()
        session                               = $sessionName
        same_session_for_steps                = $sameSessionForSteps
        both_steps_attempted                  = $bothStepsAttempted
        document_time_origin_same             = $documentTimeOriginSame
        started_at_utc                        = $startedAtUtc
        finished_at_utc                       = $finishedAtUtc
        out_dir                               = $outInfo.out_dir_rel_forward
        run_sub_dir                           = $runSubDirRel
        receipt_path                          = $receiptRelForward
        private_driver_ephemeral              = $true
        private_driver_deleted_verified       = $privateDriverDeletedVerified
        scenario_template_path                = $fixedTemplateRel
        scenario_template_sha256              = $tplSha256
        expected_receiver_path                = if ($null -ne $expectedReceiverInfo) { $expectedReceiverInfo.rel_forward } else { $null }
        expected_receiver_sha256              = $null
        expected_receiver_hmac_12             = $expectedReceiverHmac12
        expected_receiver_unkeyed_hash_omitted = ($Mode -ceq 'guest_qr')
        expected_receiver_lifecycle           = if ($Mode -ceq 'guest_qr') { 'external_producer_read_only_input_not_copied_and_excluded_from_published_bundle' } else { $null }
        config                                = $modeSpec.config_obj
        config_path                           = $cfgRelForward
        config_sha256                         = $modeSpec.config_sha256
        open_argv                             = $openArgv
        close_argv                            = $closeArgv
        session_attempted                     = $sessionAttempted
        open_exit                             = $openExit
        close_exit                            = $closeExit
        case_error                            = $caseError
        cleanup_ok                            = $cleanupOk
        cleanup_error                         = $cleanupError
        clipboard_pre_close_action            = $clipboardPreCloseAction
        clipboard_cleanup_action              = $clipboardCleanupAction
        clipboard_cleared_verified            = $clipboardClearedVerified
        cli_sink_audit                        = $cliSinkAudit
        cleanup_scope                         = [ordered]@{
            cim_timeout_count                  = $cleanupTrack.CimTimeoutCount
            cim_timeout_unverified_stop_count  = $cleanupTrack.CimUnverifiedStopCount
            run_code_kill_attempted            = $cleanupTrack.RunCodeKillAttempted
            run_code_root_exit_verified        = $cleanupTrack.RunCodeRootExitVerified
            run_code_descendants_exit_verified = $false
        }
        pid_ambiguous                         = $pidAmbiguous
        pid_reused_or_lost                    = $pidReused
        pids_capped                           = $pidsCapped
        target_root_pids                      = [int[]]$targetRootPids
        target_firefox_pids                   = [int[]]$targetPids
        steps                                 = $stepsBlock
        measurement_contract                  = $measurementContract
        timeouts                              = [ordered]@{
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
    } finally {
        # Outermost finally guarantees per-run ephemeral HMAC key zeroing even if inventory, cleanup, or receipt write throws (OC6)
        if ($null -ne $ephemeralHmacKey) {
            [System.Array]::Clear($ephemeralHmacKey, 0, $ephemeralHmacKey.Length)
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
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
}
