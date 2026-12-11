[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Win32','x64')][string]$Architecture,
    [Parameter(Mandatory)][string]$ComponentDll,
    [switch]$RunLargeBenchmark,
    [switch]$RunFullLength111Mix,
    [switch]$RunDirectGuard,
    [switch]$RunPhysicalMetadata,
    [switch]$RunVirtualReplayGain,
    [switch]$RunCueTiming,
    [switch]$RunUiContracts,
    [switch]$RunRealAuditUia,
    [switch]$RunRealTimingUia,
    [string]$CompanionDiscoggerDll,
    [string]$CompanionDiscoggerConfigDb,
    [string]$CompanionStudioDll
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'readonly_inventory_guard.ps1')

if ($env:GITHUB_ACTIONS -ne 'true' -or [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'Only disposable GitHub Actions runners are allowed to execute this write test'
}
if (@(Get-Process -Name foobar2000 -ErrorAction SilentlyContinue).Count -gt 0) {
    throw 'An unrelated foobar process is running. Refusing test.'
}
$specs = @{
    Win32 = @{ url='https://www.foobar2000.org/files/foobar2000_v2.26.1.exe'; hash='849BC4424326DA81049746E9A2255A3A707E56B76CC69ED11714ED23C69ECE52' }
    x64 = @{ url='https://www.foobar2000.org/files/foobar2000-x64_v2.26.1.exe'; hash='72FE15A88B085EE4E49D68114E2BB9655000C2E0FDF40DCC128BBEF8BCAF3600' }
}
$spec = $specs[$Architecture]
$root = Join-Path $env:RUNNER_TEMP ('mi-virtual-write-'+$Architecture+'-'+[Guid]::NewGuid().ToString('N'))
$portable = Join-Path $root 'foobar'
$exe = Join-Path $portable 'foobar2000.exe'
$source = Join-Path $root 'track-01.mp3'
$before = Join-Path $root 'track-01.mp3.before'
$installer = $null
$process = $null
$priorDiscoggerQaDir = [Environment]::GetEnvironmentVariable('DISCOGGER_QA_MEDIA_DIR','Process')
$priorTemp = [Environment]::GetEnvironmentVariable('TEMP','Process')
$priorTmp = [Environment]::GetEnvironmentVariable('TMP','Process')
$priorR4Root = [Environment]::GetEnvironmentVariable('MI_R4_QA_ROOT','Process')
$discoggerQaDir = $null
$discoggerQaMp3 = $null
$discoggerQaBefore = $null

try {
    $null = New-Item -ItemType Directory -Path $root
    $component = (Resolve-Path -LiteralPath $ComponentDll -ErrorAction Stop).Path
    if ([IO.Path]::GetFileName($component) -cne 'foo_metadata_isolation.dll') {
        throw 'Unexpected test-only DLL name'
    }
    # Use only the already-existing owner-hosted byte-identical ORIGINAL
    # foobar setup asset, verified independently against the exact Microsoft
    # winget SHA-256 pin. The transport code is immutable, from the separate
    # reviewed public infrastructure revision that passed both real hosts.
    # No new installer uploads, caches shared across jobs, modified builds,
    # third-party download mirrors or user-machine filesystem access.
    $transport = Join-Path (Get-Location).Path '.ci_installer/.github/actions/foobar-host-smoke/pinned-installer-cache.ps1'
    if (-not (Test-Path -LiteralPath $transport -PathType Leaf)) {
        throw 'Immutable shared official-installer transport source missing'
    }
    . $transport
    $filename = if ($Architecture -eq 'Win32') {
        'foobar2000_v2.26.1.exe'
    } else {
        'foobar2000-x64_v2.26.1.exe'
    }
    $trustedAsset = 'https://github.com/lxsdd/dev-infrastructure-public/releases/download/foobar-ci-upstream-v2.26.1/' + $filename
    $installer = Get-FoobarPinnedInstaller -Architecture $Architecture -Version '2.26.1' -Url $spec.url -Sha256 $spec.hash -CacheRoot $env:RUNNER_TEMP -MirrorUrl $trustedAsset
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ine $spec.hash) {
        throw 'Original foobar installer transport failed immutable SHA-256 verification'
    }
    Write-Host "REAL_E2E_FOOBAR_PINNED_ORIGINAL_INSTALLER_$Architecture=PASS"
    $installed = Start-Process -FilePath $installer -ArgumentList @('/S',"/D=$portable") -PassThru -Wait
    if ($installed.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $exe)) {
        throw 'Isolated official foobar install failed'
    }
    $null = New-Item -ItemType File -Path (Join-Path $portable 'portable_mode_enabled')
    $components = Join-Path $portable 'components'
    $null = New-Item -ItemType Directory -Force -Path $components
    Copy-Item -LiteralPath $component -Destination (Join-Path $components 'foo_metadata_isolation.dll')

    $discoggerCoLoad = -not [string]::IsNullOrWhiteSpace($CompanionDiscoggerDll)
    $studioCoLoad = -not [string]::IsNullOrWhiteSpace($CompanionStudioDll)
    if ($studioCoLoad) {
        if (-not $discoggerCoLoad) { throw 'Three-component host test requires modified Discogger too' }
        if ($env:DISCOGGER_MODIFIED_SOURCE_SHA -cne 'e67f9c97423e2f5a7736e91b3399ac531e05d844') {
            throw 'Discogger source pin was not independently verified by the workflow'
        }
        if ($env:MMS_PINNED_SOURCE_SHA -cne 'bcf5d456cdf86fae7d986849468d78f9edb5e995') {
            throw 'Studio source pin was not independently verified by the workflow'
        }
        $studioDll = (Resolve-Path -LiteralPath $CompanionStudioDll -ErrorAction Stop).Path
        $studioRoot = (Resolve-Path -LiteralPath (Join-Path (Get-Location) 'external/studio-draft')).Path
        if ([IO.Path]::GetFileName($studioDll) -cne 'foo_music_metadata_studio.dll' -or
            -not $studioDll.StartsWith($studioRoot + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Unexpected Studio binary outside independently pinned disposable source build'
        }
        Copy-Item -LiteralPath $studioDll -Destination (Join-Path $components 'foo_music_metadata_studio.dll')
        Write-Host ('MMS_PINNED_CI_SOURCE_SHA=' + $env:MMS_PINNED_SOURCE_SHA)
        Write-Host ('MMS_PINNED_CI_BINARY_SHA256=' + (Get-FileHash -LiteralPath $studioDll -Algorithm SHA256).Hash)
    }
    if ($discoggerCoLoad) {
        if ([string]::IsNullOrWhiteSpace($CompanionDiscoggerConfigDb)) {
            throw 'Modified Discogger co-load requires its independently sourced SQLite sidecar'
        }
        $draftDll = (Resolve-Path -LiteralPath $CompanionDiscoggerDll -ErrorAction Stop).Path
        $draftDb = (Resolve-Path -LiteralPath $CompanionDiscoggerConfigDb -ErrorAction Stop).Path
        if ([IO.Path]::GetFileName($draftDll) -cne 'foo_discogger.dll' -or
            [IO.Path]::GetFileName($draftDb) -cne 'foo_discogger.dll.db' -or
            -not $draftDll.StartsWith($env:RUNNER_TEMP.TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or
            -not $draftDb.StartsWith((Resolve-Path -LiteralPath (Join-Path (Get-Location) 'external/discogger-draft')).Path+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Co-load expects the pinned modified Discogger DLL from the disposable runner and the exact checked-out source SQLite sidecar'
        }
        $dbSignature = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($draftDb),0,16)
        if ($dbSignature -cne ("SQLite format 3"+[char]0)) {
            throw 'Modified Discogger source-side configuration DB is not SQLite'
        }
        Copy-Item -LiteralPath $draftDll -Destination (Join-Path $components 'foo_discogger.dll')
        $userDir = if($Architecture -eq 'Win32'){'user-components'}else{'user-components-x64'}
        foreach($profileRoot in @($portable,(Join-Path $portable 'profile'))) {
            $sidecarPath = Join-Path $profileRoot ($userDir+'/foo_discogger/foo_discogger.dll.db')
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $sidecarPath) | Out-Null
            Copy-Item -LiteralPath $draftDb -Destination $sidecarPath
            New-Item -ItemType Directory -Force -Path (Join-Path $profileRoot 'configuration') | Out-Null
        }
        Write-Host ('DISCOGGER_MODIFIED_CI_SOURCE_SHA=' + $env:DISCOGGER_MODIFIED_SOURCE_SHA)
        Write-Host ('DISCOGGER_MODIFIED_CI_BINARY_SHA256=' + (Get-FileHash -LiteralPath $draftDll -Algorithm SHA256).Hash)

        # Discogger's genuine SDK file_info_manager runner-only writer needs
        # its own separate synthetic MP3. It cannot reach user files or OAuth.
        $discoggerQaDir = Join-Path $root 'discogger-physical-sdk-qa'
        $null = New-Item -ItemType Directory -Path $discoggerQaDir
        $discoggerQaMp3 = Join-Path $discoggerQaDir 'synthetic-metadata.mp3'
        & python 'external/discogger-draft/tests/create-synthetic-mp3.py' $discoggerQaMp3
        if ($LASTEXITCODE -ne 0) { throw 'Discogger pinned synthetic MP3 generator failed' }
        $discoggerQaBefore = Join-Path $discoggerQaDir 'synthetic-metadata.mp3.before'
        Copy-Item -LiteralPath $discoggerQaMp3 -Destination $discoggerQaBefore
        [Environment]::SetEnvironmentVariable('DISCOGGER_QA_MEDIA_DIR',$discoggerQaDir,'Process')
    }

    & python tests/make_isolated_embedded_mp3.py $source
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic embedded-Cue fixture generation failed' }
    Copy-Item -LiteralPath $source -Destination $before

    # Protect the original embedded-CUE carrier against identical-byte rewrites.
    # SHA-only tests would miss a physical tagger touching the source mtime.
    # The positive Physical writer later uses a separate disposable MP3.
    $embeddedCueSource = $source
    $embeddedCueBaselineHash = (Get-FileHash -LiteralPath $embeddedCueSource -Algorithm SHA256).Hash
    $embeddedCueBaselineTicks = (Get-Item -LiteralPath $embeddedCueSource).LastWriteTimeUtc.Ticks
    function Assert-EmbeddedCueNoWrite([string]$phase) {
        if (-not $studioCoLoad) { return }
        if ((Get-FileHash -LiteralPath $embeddedCueSource -Algorithm SHA256).Hash -cne $embeddedCueBaselineHash -or
            (Get-Item -LiteralPath $embeddedCueSource).LastWriteTimeUtc.Ticks -ne $embeddedCueBaselineTicks) {
            throw "Embedded-CUE source changed during three-component co-load: $phase"
        }
    }

    # Each native host owns an isolated temporary directory. No test scans or
    # cleans unrelated sessions, and retained recovery data is verified before
    # the disposable runner root is removed.
    $sessionTemp = Join-Path $root 'recovery-temp'
    $null = New-Item -ItemType Directory -Path $sessionTemp
    [Environment]::SetEnvironmentVariable('TEMP',$sessionTemp,'Process')
    [Environment]::SetEnvironmentVariable('TMP',$sessionTemp,'Process')
    [Environment]::SetEnvironmentVariable('MI_R4_QA_ROOT',$root,'Process')
    $process = Start-Process -FilePath $exe -WorkingDirectory $portable -PassThru
    $ready = $false
    for ($i=0; $i -lt 70; $i++) {
        Start-Sleep -Milliseconds 500
        $process.Refresh()
        if ($process.HasExited) { throw 'Real foobar host crashed' }
        try {
            $modules = @((Get-Process -Id $process.Id -ErrorAction Stop).Modules)
            $found = @($modules | Where-Object {
                $_.ModuleName -ieq 'foo_metadata_isolation.dll' -and
                $_.FileName.StartsWith($portable,[StringComparison]::OrdinalIgnoreCase)
            })
            if ($found.Count -eq 1) { $ready = $true; break }
        } catch [System.ComponentModel.Win32Exception] { }
    }
    if (-not $ready) { throw 'Test-only DLL not loaded in the actual foobar host' }
    Write-Host "PROBE_COMPONENT_LOAD_$Architecture=PASS"
    if ($discoggerCoLoad) {
        $discoggerReady = $false
        for ($try = 0; $try -lt 50; $try++) {
            $process.Refresh()
            if ($process.HasExited) { throw 'Two-component foobar host terminated' }
            try {
                $seen = @((Get-Process -Id $process.Id -ErrorAction Stop).Modules |
                    Where-Object { $_.ModuleName -ieq 'foo_discogger.dll' -and
                        $_.FileName.StartsWith($portable,[StringComparison]::OrdinalIgnoreCase) })
                if ($seen.Count -eq 1) { $discoggerReady = $true; break }
            } catch [System.ComponentModel.Win32Exception] {}
            Start-Sleep -Milliseconds 250
        }
        if (-not $discoggerReady) { throw 'Original host did not load the modified Discogger DLL' }
        # A loaded DLL does not mean its asynchronous startup CONFIG.load()
        # has completed. The original Discogger GUI host test waits before
        # checking this SQLite side effect; use a bounded non-mutating poll.
        $configReady = $false
        for($configPoll=0;$configPoll -lt 80;$configPoll++){
            $process.Refresh()
            if($process.HasExited){throw 'Two-component foobar exited during Discogger initialization'}
            foreach($profileRoot in @($portable,(Join-Path $portable 'profile'))) {
                $actualDb = Join-Path $profileRoot 'configuration/foo_discogger.dll.db'
                if(Test-Path -LiteralPath $actualDb -PathType Leaf) {
                    $dbStream = $null
                    try {
                        $dbStream=[IO.File]::Open($actualDb,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
                        if($dbStream.Length -ge 16) {
                            $head=New-Object byte[] 16
                            if($dbStream.Read($head,0,16) -eq 16 -and
                                [Text.Encoding]::ASCII.GetString($head) -ceq ("SQLite format 3"+[char]0)) {
                                $configReady=$true
                            }
                        }
                    } catch [IO.IOException] {
                        # Writer still publishing the runner-local SQLite DB.
                    } finally {
                        if($null -ne $dbStream){$dbStream.Dispose()}
                    }
                }
            }
            if($configReady){break}
            Start-Sleep -Milliseconds 250
        }
        if(-not $configReady) {
            throw 'Modified Discogger failed bounded portable SQLite initialization; no co-load PASS'
        }
        Write-Host "MODIFIED_DISCOGGER_AND_METADATA_ISOLATION_HOST_COLOAD_$Architecture=PASS"
    }
    if ($studioCoLoad) {
        $studioReady = $false
        for ($try=0; $try -lt 50; $try++) {
            $process.Refresh()
            if ($process.HasExited) { throw 'Three-component foobar host terminated unexpectedly' }
            try {
                $seen = @((Get-Process -Id $process.Id -ErrorAction Stop).Modules |
                    Where-Object { $_.ModuleName -ieq 'foo_music_metadata_studio.dll' -and
                        $_.FileName.StartsWith($portable,[StringComparison]::OrdinalIgnoreCase) })
                if ($seen.Count -eq 1) { $studioReady = $true; break }
            } catch [System.ComponentModel.Win32Exception] {}
            Start-Sleep -Milliseconds 250
        }
        if (-not $studioReady) { throw 'Genuine foobar host did not load pinned Studio component' }
        Write-Host "MMS_DISCOGGER_METADATA_ISOLATION_TRI_COLOAD_$Architecture=PASS"
    }

    # Discover native owned dialogs by HWND, not by the desktop UIA tree:
    # an owned modal MessageBox need not appear as a root UIA child. Verify
    # actual HWND/PID, native text and accessible name/role before clicking.
    function Initialize-R4RecoveryWarningObserver {
        if ('MetadataIsolationRecoveryWarningObserver' -as [type]) { return }
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class MetadataIsolationRecoveryWarningObserver {
    delegate bool Visitor(IntPtr hwnd,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(Visitor callback,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr hwnd,Visitor callback,IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowTextW(IntPtr hwnd,StringBuilder text,int capacity);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassNameW(IntPtr hwnd,StringBuilder text,int capacity);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr hwnd);
    [DllImport("user32.dll",EntryPoint="SendMessageTimeoutW",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern IntPtr SendText(IntPtr hwnd,uint msg,IntPtr wparam,StringBuilder text,uint flags,uint timeout,out IntPtr result);
    [DllImport("user32.dll",EntryPoint="PostMessageW",SetLastError=true)]
    static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wparam,IntPtr lparam);
    [ComImport,Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
    public interface AccessibleName { [DispId(-5003)] string this[object child] {get;} }
    [ComImport,Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
    public interface AccessibleRole { [DispId(-5006)] object this[object child] {get;} }
    [DllImport("oleacc.dll",ExactSpelling=true)]
    static extern int AccessibleObjectFromWindow(IntPtr hwnd,int objectId,ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out AccessibleName accessible);
    const string Title="Metadata Isolation - Recovery required";
    static string ClassName(IntPtr hwnd) {
        var b=new StringBuilder(128); GetClassNameW(hwnd,b,b.Capacity); return b.ToString();
    }
    static string Caption(IntPtr hwnd) {
        var b=new StringBuilder(256); GetWindowTextW(hwnd,b,b.Capacity); return b.ToString();
    }
    static bool Owned(IntPtr hwnd,uint pid) {
        uint actual; return hwnd!=IntPtr.Zero && GetWindowThreadProcessId(hwnd,out actual)!=0 && actual==pid;
    }
    static void RequireOwned(IntPtr hwnd,uint pid) {
        if(!Owned(hwnd,pid) || !IsWindowVisible(hwnd))
            throw new InvalidOperationException("Recovery control is not visible in the disposable host");
    }
    public static IntPtr Find(uint pid) {
        var matches=new List<IntPtr>();
        if(!EnumWindows((hwnd,unused)=>{
            if(Owned(hwnd,pid) && Caption(hwnd)==Title) matches.Add(hwnd);
            return true;
        },IntPtr.Zero)) throw new InvalidOperationException("Recovery HWND enumeration failed");
        if(matches.Count>1) throw new InvalidOperationException("Ambiguous native recovery warning");
        if(matches.Count==0) return IntPtr.Zero;
        if(ClassName(matches[0])!="#32770")
            throw new InvalidOperationException("Unexpected recovery warning window class");
        return matches[0];
    }
    public static string NativeText(IntPtr hwnd,uint pid) {
        RequireOwned(hwnd,pid);
        var b=new StringBuilder(32768); IntPtr result;
        if(SendText(hwnd,0x000D,new IntPtr(b.Capacity),b,2,3000,out result)==IntPtr.Zero ||
           result.ToInt64()>=b.Capacity-1)
            throw new InvalidOperationException("Native recovery control text unavailable or truncated");
        return b.ToString();
    }
    public static IntPtr Body(IntPtr dialog,uint pid) {
        RequireOwned(dialog,pid);
        var candidates=new List<IntPtr>();
        EnumChildWindows(dialog,(hwnd,unused)=>{
            if(Owned(hwnd,pid) && IsWindowVisible(hwnd) && ClassName(hwnd)=="Static")
                candidates.Add(hwnd);
            return true;
        },IntPtr.Zero);
        var matches=new List<IntPtr>();
        foreach(var hwnd in candidates) {
            if(NativeText(hwnd,pid).Contains("CRITICAL: Metadata Isolation could not confirm complete recovery."))
                matches.Add(hwnd);
        }
        if(matches.Count!=1) throw new InvalidOperationException("Unique native recovery warning body missing");
        return matches[0];
    }
    public static IntPtr AcknowledgeButton(IntPtr dialog,uint pid) {
        RequireOwned(dialog,pid);
        // Hosted native dialogs may expose actual buttons with unmapped
        // IDs. As with the qualified timing review, identify the visible
        // descendant by native class/caption, never by IDOK alone.
        var candidates=new List<IntPtr>();
        EnumChildWindows(dialog,(hwnd,unused)=>{
            if(Owned(hwnd,pid) && IsWindowVisible(hwnd) && ClassName(hwnd)=="Button")
                candidates.Add(hwnd);
            return true;
        },IntPtr.Zero);
        if(candidates.Count>1)
            throw new InvalidOperationException("Recovery warning has ambiguous visible native actions");
        if(candidates.Count==0) return IntPtr.Zero;
        var button=candidates[0];
        if(NativeText(button,pid)!="OK")
            throw new InvalidOperationException("Recovery warning has unexpected visible native action");
        return IsWindowEnabled(button)?button:IntPtr.Zero;
    }
    public static int ObservedButtonId(IntPtr button,uint pid) {
        RequireOwned(button,pid);
        return GetDlgCtrlID(button);
    }
    public static string MsaaName(IntPtr hwnd,uint pid,int expectedRole) {
        RequireOwned(hwnd,pid);
        var iid=new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
        AccessibleName accessible=null;
        if(AccessibleObjectFromWindow(hwnd,-4,ref iid,out accessible)!=0 || accessible==null)
            throw new InvalidOperationException("Recovery control has no MSAA client object");
        try {
            object role=((AccessibleRole)accessible)[0];
            if(role==null || Convert.ToInt32(role)!=expectedRole)
                throw new InvalidOperationException("Recovery control MSAA role mismatch");
            return accessible[0];
        } finally { Marshal.ReleaseComObject(accessible); }
    }
    public static void Click(IntPtr dialog,IntPtr button,uint pid) {
        if(Find(pid)!=dialog || AcknowledgeButton(dialog,pid)!=button)
            throw new InvalidOperationException("Recovery warning identity changed before acknowledgement");
        if(!PostMessage(button,0x00F5,IntPtr.Zero,IntPtr.Zero))
            throw new InvalidOperationException("Native recovery acknowledgement dispatch failed");
    }
}
'@
    }
    function Get-R4AccessibleControl([IntPtr]$hwnd,[uint32]$ownerPid,[string]$nativeText,[bool]$isButton) {
        $expectedType = if ($isButton) { [System.Windows.Automation.ControlType]::Button } else { [System.Windows.Automation.ControlType]::Text }
        $normalized = ($nativeText -replace '\s+',' ').Trim()
        try {
            $element = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
            if ($null -ne $element -and $element.Current.ProcessId -eq $ownerPid -and
                $element.Current.ControlType -eq $expectedType -and
                -not [string]::IsNullOrWhiteSpace($element.Current.Name) -and
                ($element.Current.Name -replace '\s+',' ').Trim() -ceq $normalized) {
                return @{ Text=$element.Current.Name; Provider='UIA' }
            }
        } catch {
            # An unavailable UIA provider is not a PASS. Require independent
            # positive MSAA client-name/role evidence for this same HWND below.
        }
        $role = if ($isButton) { 43 } else { 41 }
        $name = [MetadataIsolationRecoveryWarningObserver]::MsaaName($hwnd,$ownerPid,$role)
        if ([string]::IsNullOrWhiteSpace($name) -or ($name -replace '\s+',' ').Trim() -cne $normalized) {
            throw 'Recovery accessible name does not equal the native control text'
        }
        return @{ Text=$name; Provider='MSAA' }
    }

    function Invoke-IsolatedProbe([string]$token,[string]$secondSource='') {
        $inventoryBaseline = $null
        if ($token -ceq '/metadata-isolation-probe-embedded-cue-inventory') {
            if ($secondSource) { throw 'Read-only inventory accepts exactly one source' }
            $inventoryBaseline = Get-ReadonlyInventoryFingerprint $source
        }
        $report = "$source.metadata-isolation-probe.txt"
        if (Test-Path -LiteralPath $report) { throw "Refusing stale report: $token" }
        $inspectWarning = $token -ceq '/metadata-isolation-probe-r4-finalize-changed'
        $warningText = $null
        $warningHandle = [IntPtr]::Zero
        $warningProviders = @()
        $warningWindowSeen = $false
        $warningButtonSeen = $false
        if ($inspectWarning) {
            Initialize-R4RecoveryWarningObserver
            if ([MetadataIsolationRecoveryWarningObserver]::Find([uint32]$process.Id) -ne [IntPtr]::Zero) {
                throw 'Refusing stale native recovery warning before probe'
            }
        }
        $arguments = @($token,('"' + $source + '"'))
        if ($secondSource) { $arguments += ('"' + $secondSource + '"') }
        $launcher = Start-Process -FilePath $exe -WorkingDirectory $portable -ArgumentList $arguments -PassThru
        if (-not $launcher.WaitForExit(20000)) { throw "Probe launcher timeout: $token" }
        if ($launcher.ExitCode -ne 0) { throw "Probe launcher failed: $token" }
        $last = -1L
        $stable = 0
        for ($i=0; $i -lt 1200; $i++) {
            if ($inspectWarning -and $null -eq $warningText) {
                $warningHandle = [MetadataIsolationRecoveryWarningObserver]::Find([uint32]$process.Id)
                if ($warningHandle -ne [IntPtr]::Zero -and
                    [MetadataIsolationRecoveryWarningObserver]::IsWindowVisible($warningHandle)) {
                    if (-not $warningWindowSeen) {
                        Write-Host "R4_NATIVE_RECOVERY_WARNING_HWND_FOUND_$Architecture"
                        $warningWindowSeen = $true
                    }
                    $button = [MetadataIsolationRecoveryWarningObserver]::AcknowledgeButton($warningHandle,[uint32]$process.Id)
                    if ($button -eq [IntPtr]::Zero) {
                        # A visible root is not necessarily a fully initialized
                        # modal. Bounded polling must not click a hidden control.
                        Start-Sleep -Milliseconds 100
                        $process.Refresh()
                        if ($process.HasExited) { throw 'Host exited while awaiting native recovery acknowledgement' }
                        continue
                    }
                    $warningButtonSeen = $true
                    Write-Host ("R4_NATIVE_RECOVERY_WARNING_BUTTON_FOUND_{0}; observed_id={1}" -f
                        $Architecture,([MetadataIsolationRecoveryWarningObserver]::ObservedButtonId($button,[uint32]$process.Id)))
                    $body = [MetadataIsolationRecoveryWarningObserver]::Body($warningHandle,[uint32]$process.Id)
                    $nativeText = [MetadataIsolationRecoveryWarningObserver]::NativeText($body,[uint32]$process.Id)
                    $buttonText = [MetadataIsolationRecoveryWarningObserver]::NativeText($button,[uint32]$process.Id)
                    if ($nativeText -notmatch 'could not confirm complete recovery' -or
                        $nativeText -notmatch 'Do not modify the affected files further' -or
                        $nativeText -notmatch 'No automatic restore will run on restart' -or
                        $nativeText -notmatch 'Keep this folder until recovery has been verified' -or
                        $buttonText -cne 'OK') {
                        throw 'R4 actual native warning does not state the uncertain recovery contract'
                    }
                    $bodyAccess = Get-R4AccessibleControl $body ([uint32]$process.Id) $nativeText $false
                    $buttonAccess = Get-R4AccessibleControl $button ([uint32]$process.Id) $buttonText $true
                    $warningProviders = @($bodyAccess.Provider,$buttonAccess.Provider)
                    $warningText = $bodyAccess.Text
                    Write-Host ('R4_NATIVE_RECOVERY_WARNING_PROVIDERS=' + ($warningProviders -join ','))
                    [MetadataIsolationRecoveryWarningObserver]::Click($warningHandle,$button,[uint32]$process.Id)
                }
            }
            if (Test-Path -LiteralPath $report) {
                $length = (Get-Item -LiteralPath $report).Length
                if ($length -gt 0 -and $length -eq $last) { $stable++ } else { $stable = 0 }
                if ($stable -ge 4) { break }
                $last = $length
            }
            Start-Sleep -Milliseconds 100
            $process.Refresh()
            if ($process.HasExited) { throw "Host exited during $token" }
        }
        if ($stable -lt 4) {
            if ($inspectWarning) {
                Write-Host ("R4_RECOVERY_WARNING_TIMEOUT: hwnd_seen={0}; button_seen={1}; accessible_body_seen={2}; provider_count={3}" -f
                    $warningWindowSeen,$warningButtonSeen,($null -ne $warningText),$warningProviders.Count)
            }
            throw "Probe report timeout: $token"
        }
        if ($inspectWarning) {
            $warningReceipt = Get-Content -LiteralPath $report -Raw
            $folder = [regex]::Match($warningReceipt,'(?m)^r4_recovery_directory=([^\r\n]+)')
            if ($null -eq $warningText -or -not $folder.Success -or
                $warningText.IndexOf($folder.Groups[1].Value,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
                throw 'R4 real accessible warning did not expose the exact retained recovery folder'
            }
            if ([MetadataIsolationRecoveryWarningObserver]::Find([uint32]$process.Id) -ne [IntPtr]::Zero) {
                throw 'R4 recovery acknowledgement did not dismiss the actual warning'
            }
            if ($warningProviders.Count -ne 2) { throw 'R4 missing actual accessibility provider evidence' }
            if ($warningProviders -notcontains 'MSAA') {
                Write-Host "R4_NATIVE_RECOVERY_WARNING_UIA_$Architecture=PASS"
            } else {
                Write-Host "R4_NATIVE_RECOVERY_WARNING_MSAA_FALLBACK_$Architecture=PASS"
            }
            Write-Host "R4_NATIVE_RECOVERY_WARNING_ACCESSIBILITY_$Architecture=PASS"
        }
        if ($null -ne $inventoryBaseline) { Assert-ReadonlyInventoryUnchanged $inventoryBaseline }
        return $report
    }

    $inventoryMtime = (Get-Item -LiteralPath $source).LastWriteTimeUtc.Ticks
    $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
    $inventoryText = Get-Content -LiteralPath $inventory -Raw
    if ($inventoryText -notmatch '(?m)^inventory_subsong_count=2\s*$') {
        throw "Fixture was not exposed as two embedded virtual tracks: $inventoryText"
    }
    & python tests/assert_physical_virtual_inventory.py $inventory
    if ($LASTEXITCODE -ne 0) { throw 'Original-host physical/virtual Cue inventory oracle failed' }
    # A read-only inventory must never certify a blocked unsafe write.
    if ($inventoryText -notmatch '(?m)^inventory_protection_after=UNKNOWN\s*$') {
        throw "Read-only inventory incorrectly promoted write-block status: $inventoryText"
    }
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
        throw 'Read-only inventory changed the physical MP3'
    }
    if ((Get-Item -LiteralPath $source).LastWriteTimeUtc.Ticks -ne $inventoryMtime) {
        throw 'Read-only physical/virtual preview changed physical MP3 timestamp'
    }
    Remove-Item -LiteralPath $inventory -Force
    Write-Host "EMBEDDED_CUE_INVENTORY_$Architecture=PASS"

    if ($discoggerCoLoad) {
        # Only inspect original production context menu entries. Do not run
        # Discogger, trigger OAuth, save art, or perform tag commits.
        $menuReport = Invoke-IsolatedProbe '/metadata-isolation-probe-context-tree-physical'
        $menuText = Get-Content -LiteralPath $menuReport -Raw
        if ($menuText -notmatch '(?m)^write_result=context_tree_listed\s*$' -or
            $menuText -notmatch '(?im)^context_command=.*(Discogger|Write tags\.\.\.)') {
            throw 'Modified Discogger physical tagging command missing from original host context menu'
        }
        Remove-Item -LiteralPath $menuReport -Force
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Modified Discogger context enumeration altered synthetic embedded-Cue media'
        }
        Write-Host "MODIFIED_DISCOGGER_PHYSICAL_CONTEXT_READ_ONLY_$Architecture=PASS"

        # Actual Discogger-owned physical write, not the Metadata Isolation
        # diagnostic writer: exercise the checked-out DLL's runner-only native
        # SDK file_info_manager, with both actual components loaded.
        # This is not an authenticated Discogs search or original GUI write.
        $qaCompletion = Join-Path $discoggerQaDir 'qa-mp3-completed.txt'
        if (Test-Path -LiteralPath $qaCompletion) {
            throw 'Discogger co-load physical write completion marker already exists'
        }
        $qaLauncher = Start-Process -FilePath $exe -WorkingDirectory $portable -ArgumentList '/command:"Discogger QA MP3 write"' -PassThru
        if (-not $qaLauncher.WaitForExit(15000) -or $qaLauncher.ExitCode -ne 0) {
            throw 'Original foobar failed to dispatch real runner-only Discogger SDK writer'
        }
        $qaConfirmed = $false
        for ($qaPoll = 0; $qaPoll -lt 160; $qaPoll++) {
            if (Test-Path -LiteralPath $qaCompletion -PathType Leaf) {
                $qaCount = (Get-Content -LiteralPath $qaCompletion -Raw).Trim()
                if ($qaCount -ceq '1') {
                    $qaConfirmed = $true
                    break
                }
                if ($qaCount.Length -gt 0) {
                    throw 'Discogger SDK physical completion marker is invalid'
                }
            }
            $process.Refresh()
            if ($process.HasExited) {
                throw 'Original foobar exited before Discogger SDK physical writer completed'
            }
            Start-Sleep -Milliseconds 250
        }
        if (-not $qaConfirmed) {
            throw 'No genuine Discogger SDK physical completion callback; no positive PASS'
        }
        & python 'external/discogger-draft/tests/verify-runner-physical-tags.py' $discoggerQaBefore $discoggerQaMp3
        if ($LASTEXITCODE -ne 0) {
            throw 'Independent original Discogger MP3 physical tag/APIC/audio preservation oracle failed'
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Discogger-owned test write unexpectedly changed the separate embedded-Cue source'
        }
        Assert-EmbeddedCueNoWrite 'after-discogger-physical-write'
        Write-Host "MODIFIED_DISCOGGER_NATIVE_SDK_PHYSICAL_MP3_WRITE_COLOAD_$Architecture=PASS"
        # The second identical Discogger-owned SDK request must be a true
        # no-op even while Metadata Isolation is loaded in the same host.
        # A callback alone is insufficient: verify both bytes and mtime.
        $qaNoOpHash = (Get-FileHash -LiteralPath $discoggerQaMp3 -Algorithm SHA256).Hash
        $qaNoOpTicks = (Get-Item -LiteralPath $discoggerQaMp3).LastWriteTimeUtc.Ticks
        $qaNoOpLauncher = Start-Process -FilePath $exe -WorkingDirectory $portable -ArgumentList '/command:"Discogger QA MP3 write"' -PassThru
        if (-not $qaNoOpLauncher.WaitForExit(15000) -or $qaNoOpLauncher.ExitCode -ne 0) {
            throw 'Original foobar failed to dispatch identical Discogger SDK no-op'
        }
        $qaNoOpConfirmed = $false
        for ($qaPoll = 0; $qaPoll -lt 160; $qaPoll++) {
            if (Test-Path -LiteralPath $qaCompletion -PathType Leaf) {
                $qaCount = (Get-Content -LiteralPath $qaCompletion -Raw).Trim()
                if ($qaCount -ceq '2') {
                    $qaNoOpConfirmed = $true
                    break
                }
                if ($qaCount -cne '1') {
                    throw 'Discogger SDK no-op completion marker is invalid'
                }
            }
            $process.Refresh()
            if ($process.HasExited) {
                throw 'Original foobar exited before identical Discogger SDK no-op completed'
            }
            Start-Sleep -Milliseconds 250
        }
        if (-not $qaNoOpConfirmed) {
            throw 'No genuine Discogger SDK identical no-op completion callback'
        }
        if ((Get-FileHash -LiteralPath $discoggerQaMp3 -Algorithm SHA256).Hash -ne $qaNoOpHash -or
            (Get-Item -LiteralPath $discoggerQaMp3).LastWriteTimeUtc.Ticks -ne $qaNoOpTicks) {
            throw 'Identical Discogger SDK operation rewrote physical MP3 during co-load'
        }
        Assert-EmbeddedCueNoWrite 'after-discogger-identical-noop'
        Write-Host "MODIFIED_DISCOGGER_NATIVE_SDK_PHYSICAL_MP3_NOOP_COLOAD_$Architecture=PASS"
    }

    # This calls the real C++ production assess_physical_metadata() from the
    # isolated original foobar host, not a reimplemented Python classifier.
    # Exercise the REVIEW-versus-INCOMPLETE/EMPTY regression on an unchanged
    # disposable embedded-CUE MP3 before any synthetic write scenarios.
    $classifierReport = Invoke-IsolatedProbe '/metadata-isolation-probe-physical-audit-classifier'
    & python tests/assert_physical_audit_classifier.py $classifierReport $before $source
    if ($LASTEXITCODE -ne 0) { throw 'Real native physical audit classifier regression oracle failed' }
    Remove-Item -LiteralPath $classifierReport -Force
    Assert-EmbeddedCueNoWrite 'after-physical-audit-classifier'
    Write-Host "REAL_HOST_PHYSICAL_AUDIT_CLASSIFIER_$Architecture=PASS"

    # Exercise the actual optimized C++ map_to_physical_targets() in the
    # original host. Every scenario stays read-only and restores the existing
    # report-file contract before the next isolated probe.
    $mappingCases = @(
        @{ scenario='single'; token='/metadata-isolation-probe-map-physical' },
        @{ scenario='duplicate'; token='/metadata-isolation-probe-map-physical-duplicate' },
        @{ scenario='case-alias'; token='/metadata-isolation-probe-map-physical-case-alias' },
        @{ scenario='all-subsongs'; token='/metadata-isolation-probe-map-all-handles-physical' },
        @{ scenario='remote-rejected'; token='/metadata-isolation-probe-map-physical-remote' },
        @{ scenario='remote-first-rejected'; token='/metadata-isolation-probe-map-physical-remote-first' }
    )
    foreach ($mappingCase in $mappingCases) {
        $mapReport = Invoke-IsolatedProbe $mappingCase.token
        & python tests/assert_physical_target_mapping.py $mapReport $before $source --scenario $mappingCase.scenario
        if ($LASTEXITCODE -ne 0) {
            throw "Original foobar physical-source mapper regression: $($mappingCase.scenario)"
        }
        Remove-Item -LiteralPath $mapReport -Force
    }
    Write-Host "REAL_HOST_PHYSICAL_TARGET_MAPPING_MATRIX_$Architecture=PASS"

    # A genuine NTFS hardlink has a *different name* but exactly the same
    # underlying physical file. Verify that the production target router
    # refuses to produce two writes to that physical identity.
    $hardlink = Join-Path $root 'track-01-hardlink.mp3'
    if (Test-Path -LiteralPath $hardlink) { throw 'Hardlink fixture unexpectedly exists' }
    $null = New-Item -ItemType HardLink -Path $hardlink -Target $source -ErrorAction Stop
    $hardlinkReport = Invoke-IsolatedProbe '/metadata-isolation-probe-map-physical-hardlink-alias'
    & python tests/assert_physical_target_mapping.py $hardlinkReport $before $source --scenario hardlink-alias
    if ($LASTEXITCODE -ne 0) { throw 'Native hardlink source-identity mapping regression' }
    Remove-Item -LiteralPath $hardlinkReport -Force
    Remove-Item -LiteralPath $hardlink -Force
    Write-Host "REAL_HOST_PHYSICAL_HARDLINK_ALIAS_$Architecture=PASS"

    # Test a genuinely non-ASCII Windows directory name in the original
    # foobar host. The physical media is an independent synthetic copy, and
    # the read-only report plus SHA baseline are checked by the same oracle.
    $unicodeDir = Join-Path $root (([string][char]0x00C4) + 'hre')
    $null = New-Item -ItemType Directory -Path $unicodeDir
    $unicodeSource = Join-Path $unicodeDir 'track-01.mp3'
    $unicodeBefore = Join-Path $unicodeDir 'track-01.mp3.before'
    Copy-Item -LiteralPath $source -Destination $unicodeSource
    Copy-Item -LiteralPath $unicodeSource -Destination $unicodeBefore
    $source = $unicodeSource
    $before = $unicodeBefore
    $unicodeReport = Invoke-IsolatedProbe '/metadata-isolation-probe-map-physical-unicode-case-alias'
    & python tests/assert_physical_target_mapping.py $unicodeReport $unicodeBefore $unicodeSource --scenario unicode-case-alias
    if ($LASTEXITCODE -ne 0) { throw 'Native Unicode case-alias physical mapping failed' }
    Remove-Item -LiteralPath $unicodeReport -Force
    $source = Join-Path $root 'track-01.mp3'
    $before = Join-Path $root 'track-01.mp3.before'
    Write-Host "REAL_HOST_PHYSICAL_UNICODE_CASE_ALIAS_$Architecture=PASS"

    # A separate source-only fixture matrix exercises real path comparison
    # and first-appearance order for 111 distinct local physical files.
    # Copies never leave RUNNER_TEMP and none of the mapper actions writes.
    $originalSource = $source
    $originalBefore = $before
    $manyDir = Join-Path $root 'physical-111-distinct'
    $null = New-Item -ItemType Directory -Path $manyDir
    $source = Join-Path $manyDir 'track-01.mp3'
    $before = Join-Path $manyDir 'track-01.mp3.before'
    Copy-Item -LiteralPath $originalSource -Destination $source
    Copy-Item -LiteralPath $source -Destination $before
    for ($index = 2; $index -le 111; $index++) {
        $newLeaf = ('track-{0:D2}.mp3' -f $index)
        Copy-Item -LiteralPath $source -Destination (Join-Path $manyDir $newLeaf)
    }
    $manyReport = Invoke-IsolatedProbe '/metadata-isolation-probe-map-111-distinct-physical'
    & python tests/assert_physical_target_mapping.py $manyReport $before $source --scenario many-distinct
    if ($LASTEXITCODE -ne 0) { throw 'Native 111-source physical mapping regression oracle failed' }
    Remove-Item -LiteralPath $manyReport -Force
    $source = $originalSource
    $before = $originalBefore
    Write-Host "REAL_HOST_PHYSICAL_111_DISTINCT_TARGETS_$Architecture=PASS"

    # All earlier co-load checks are read-only for this original carrier.
    # Subsequent positive Virtual TITLE commits intentionally change it.
    Assert-EmbeddedCueNoWrite 'before-intentional-virtual-commit'
    $report = Invoke-IsolatedProbe '/metadata-isolation-probe-production-shadow-title'
    & python tests/assert_isolated_virtual_write.py $before $source $report
    if ($LASTEXITCODE -ne 0) { throw 'Independent virtual-write oracle failed' }
    Write-Host "REAL_HOST_VIRTUAL_TITLE_WRITE_$Architecture=PASS"

    # New, completely separate original fixture for each safety outcome.
    # No output from an earlier scenario can influence any later case.
    $cases = @(
        @{ name='partial-style'; token='/metadata-isolation-probe-production-shadow-partial-style' },
        @{ name='strict'; token='/metadata-isolation-probe-production-shadow-partial-style-strict' },
        @{ name='blocking'; token='/metadata-isolation-probe-production-shadow-mixed' },
        @{ name='rollback'; token='/metadata-isolation-probe-production-shadow-rollback' }
    )
    foreach ($case in $cases) {
        $caseDir = Join-Path $root $case.name
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw "Fixture generation failed for $($case.name)" }
        Copy-Item -LiteralPath $source -Destination $before
        $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
        $inventoryText = Get-Content -LiteralPath $inventory -Raw
        if ($inventoryText -notmatch '(?m)^inventory_subsong_count=2[ \t\r\n]*$') {
            throw "Fixture not exposed as two tracks for $($case.name)"
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw "Read-only inventory modified $($case.name)"
        }
        Remove-Item -LiteralPath $inventory -Force
        $report = Invoke-IsolatedProbe $case.token
        & python tests/assert_isolated_virtual_write.py $before $source $report --scenario $case.name
        if ($LASTEXITCODE -ne 0) {
            throw "Independent scenario oracle failed: $($case.name)"
        }
        Write-Host "REAL_HOST_$($case.name.ToUpperInvariant())_$Architecture=PASS"
    }
    if ($RunLargeBenchmark) {
        # Small and larger physical audio payload, same 111 virtual tracks.
        # Observe scaling without accessing user media or asserting fake latency.
        foreach ($repeats in @(160, 7000)) {
            $caseDir = Join-Path $root ("benchmark-111-" + $repeats)
            $source = Join-Path $caseDir 'track-01.mp3'
            $before = Join-Path $caseDir 'track-01.mp3.before'
            & python tests/make_large_embedded_mp3.py $source --repeats $repeats
            if ($LASTEXITCODE -ne 0) { throw "111-track fixture failed: $repeats" }
            Copy-Item -LiteralPath $source -Destination $before
            $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
            $inventoryText = Get-Content -LiteralPath $inventory -Raw
            if ($inventoryText -notmatch '(?m)^inventory_subsong_count=111[ \t\r\n]*$') {
                throw "foobar did not expose 111 virtual Cue tracks: repeats=$repeats"
            }
            if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
                throw "111-track read-only inventory mutated source: repeats=$repeats"
            }
            Remove-Item -LiteralPath $inventory -Force
            Write-Host "EMBEDDED_CUE_111_INVENTORY_$Architecture=PASS repeats=$repeats"
            $report = Invoke-IsolatedProbe '/metadata-isolation-probe-projection-benchmark'
            & python tests/assert_large_virtual_benchmark.py $before $source $report
            if ($LASTEXITCODE -ne 0) { throw "111-track oracle failed: repeats=$repeats" }
            Write-Host "REAL_HOST_111_VIRTUAL_COMMIT_$Architecture=PASS repeats=$repeats"
        }
    }

    if ($RunFullLength111Mix) {
        # No owner's copyrighted media. Deterministic 320 kbit/s synthetic
        # MPEG-1 Layer III, approx. 84 minutes / 193 MiB, 111 CUE tracks.
        # Full-file audio hashes are streamed by the independent oracle.
        $caseDir = Join-Path $root 'full-length-111-synthetic-320k'
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_full_length_111_mix.py $source
        if ($LASTEXITCODE -ne 0) { throw 'Full-length synthetic 111-track Mix generation failed' }
        $size = (Get-Item -LiteralPath $source).Length
        if ($size -lt 180000000 -or $size -gt 240000000) {
            throw 'Full-length synthetic Mix outside verified size bounds'
        }
        Copy-Item -LiteralPath $source -Destination $before -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Full-length synthetic Mix baseline copy changed'
        }
        $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
        $inventoryText = Get-Content -LiteralPath $inventory -Raw
        if ($inventoryText -notmatch '(?m)^inventory_subsong_count=111[ \t\r\n]*$') {
            throw 'Real foobar host did not expose 111 full-length virtual tracks'
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Full-length 111-track read-only host inventory changed source'
        }
        Remove-Item -LiteralPath $inventory -Force
        Write-Host "REAL_HOST_FULL_LENGTH_111_INVENTORY_$Architecture=PASS;Bytes=$size"
        $report = Invoke-IsolatedProbe '/metadata-isolation-probe-projection-benchmark'
        & python tests/assert_full_length_111_mix.py $before $source $report
        if ($LASTEXITCODE -ne 0) {
            throw "Full-length 111-track audio/CUE/ID3 streaming oracle failed ($Architecture)"
        }
        Write-Host "REAL_HOST_FULL_LENGTH_111_VIRTUAL_COMMIT_$Architecture=PASS"
    }

    if ($RunVirtualReplayGain) {
        $caseDir = Join-Path $root 'virtual-replaygain'
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'ReplayGain fixture generation failed' }
        Copy-Item -LiteralPath $source -Destination $before
        $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
        $inventoryText = Get-Content -LiteralPath $inventory -Raw
        $inventoryLines = @($inventoryText.Split([char]10) | ForEach-Object { $_.Trim() })
        if (-not ($inventoryLines -ccontains 'inventory_subsong_count=2')) {
            throw 'ReplayGain fixture did not expose two virtual tracks'
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'ReplayGain fixture mutated by read-only inventory'
        }
        Remove-Item -LiteralPath $inventory -Force
        $report = Invoke-IsolatedProbe '/metadata-isolation-probe-production-shadow-replaygain'
        & python tests/assert_isolated_replaygain_write.py $before $source $report
        if ($LASTEXITCODE -ne 0) { throw 'Independent Virtual ReplayGain oracle failed' }
        Write-Host "REAL_HOST_VIRTUAL_REPLAYGAIN_$Architecture=PASS"
    }
    if ($RunCueTiming) {
        foreach ($test in @('index01-change','index01-invalid')) {
            $caseDir = Join-Path $root ('cue-timing-' + $test)
            $source = Join-Path $caseDir 'track-01.mp3'
            $before = Join-Path $caseDir 'track-01.mp3.before'
            & python tests/make_isolated_timing_mp3.py $source
            if ($LASTEXITCODE -ne 0) { throw "Timing fixture creation failed: $test" }
            Copy-Item -LiteralPath $source -Destination $before
            $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
            $text = Get-Content -LiteralPath $inventory -Raw
            $lines = @($text.Split([char]10) | ForEach-Object { $_.Trim() })
            if (-not ($lines -ccontains 'inventory_subsong_count=3')) {
                throw "foobar did not expose 3 embedded Cue subsongs: $test"
            }
            if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
                throw "Cue inventory changed source: $test"
            }
            Remove-Item -LiteralPath $inventory -Force
            $report = Invoke-IsolatedProbe ('/metadata-isolation-probe-production-timing-' + $test)
            Get-Content -LiteralPath $report | Select-Object -First 70 | ForEach-Object { Write-Host "TIMING_PROBE: $_" }
            & python tests/assert_isolated_timing_write.py $before $source $report --scenario $test
            if ($LASTEXITCODE -ne 0) { throw "Timing postimage validation failed: $test" }
            Write-Host ("REAL_HOST_CUE_TIMING_" + $Architecture + "=" + $test + ":PASS")
        }
    }
    if ($RunPhysicalMetadata) {
        # Positive counterexample: physical tag writes must remain possible.
        $caseDir = Join-Path $root 'physical-title'
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'Physical fixture generation failed' }
        Copy-Item -LiteralPath $source -Destination $before
        $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
        $inventoryText = Get-Content -LiteralPath $inventory -Raw
        $inventoryLines = @($inventoryText.Split([char]10) | ForEach-Object { $_.Trim() })
        if (-not ($inventoryLines -ccontains 'inventory_subsong_count=2')) {
            throw 'Physical fixture did not expose 2 virtual subsongs'
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Physical fixture mutated by read-only inventory'
        }
        Remove-Item -LiteralPath $inventory -Force
        $report = Invoke-IsolatedProbe '/metadata-isolation-probe-physical-title'
        & python tests/assert_isolated_physical_write.py $before $source $report
        if ($LASTEXITCODE -ne 0) { throw 'Independent Physical writer oracle failed' }
        Write-Host "REAL_HOST_PHYSICAL_TITLE_WRITE_$Architecture=PASS"
    }
    if ($RunDirectGuard) {
        # Run last: direct host Guard message may be modal.
        $caseDir = Join-Path $root 'guard-direct'
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'Direct Guard fixture generation failed' }
        Copy-Item -LiteralPath $source -Destination $before
        [IO.File]::WriteAllText(($source + '.metadata-isolation-guard-fixture.txt'), 'MI-DISPOSABLE-FOOBAR-GUARD-V1', [Text.UTF8Encoding]::new($false))
        $inventory = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
        $inventoryText = Get-Content -LiteralPath $inventory -Raw
        $inventoryLines = @($inventoryText.Split([char]10) | ForEach-Object { $_.Trim() })
        if (-not ($inventoryLines -ccontains 'inventory_subsong_count=2')) {
            throw 'Direct Guard fixture did not expose exactly two tracks'
        }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
            throw 'Direct Guard fixture mutated during inventory'
        }
        Remove-Item -LiteralPath $inventory -Force
        $report = Invoke-IsolatedProbe '/metadata-isolation-probe-direct-guard-virtual-title'
        Get-Content -LiteralPath $report | Select-Object -First 60 | ForEach-Object { Write-Host "GUARD_PROBE: $_" }
        & python tests/assert_isolated_write_guard.py $before $source $report
        if ($LASTEXITCODE -ne 0) { throw 'Direct Guard byte preservation failed' }
        Write-Host "REAL_HOST_DIRECT_VIRTUAL_WRITE_GUARD_$Architecture=PASS"
    }

    if ($RunUiContracts) {
        $caseDir = Join-Path $root 'ui-contracts'
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'UI contract fixture generation failed' }
        Copy-Item -LiteralPath $source -Destination $before
        foreach ($scenario in @('logging','tooltip-light','tooltip-dark')) {
            $command = switch ($scenario) {
                'logging' { '/metadata-isolation-probe-logging-contract' }
                'tooltip-light' { '/metadata-isolation-probe-tooltip-contract' }
                'tooltip-dark' { '/metadata-isolation-probe-tooltip-contract-dark' }
            }
            $report = Invoke-IsolatedProbe $command
            if ($scenario -like "tooltip-*") { Get-Content -LiteralPath $report | Select-Object -First 45 | ForEach-Object { Write-Host "TOOLTIP_PROBE: $_" } }
            & python tests/assert_isolated_ux_contracts.py $report --scenario $scenario
            if ($LASTEXITCODE -ne 0) { throw "Native UI contract failed: $scenario" }
            Remove-Item -LiteralPath $report -Force
            if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash) {
                throw "UI contract altered disposable audio: $scenario"
            }
            Write-Host ('REAL_HOST_UI_' + $Architecture + '=' + $scenario + ':PASS')
        }
    }

    # R4 actual production transaction/restore paths: failure cases do not
    # count as success merely because the host returned a report.
    function Get-R4DamagedHash([string]$path) {
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] = 0x58
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') }
        finally { $sha.Dispose() }
    }
    function Get-R4FileIdentity([string]$path) {
        $identity = & python -c "import os,sys; s=os.stat(sys.argv[1]); print(s.st_dev,s.st_ino)" $path
        if ($LASTEXITCODE -ne 0 -or $identity -notmatch '^\d+ [1-9]\d*$') { throw 'R4 independent file identity unavailable' }
        return $identity
    }
    # Explicit native no-op, including timestamp and target identity.
    $caseDir = Join-Path $root 'r4-noop'
    $source = Join-Path $caseDir 'track-01.mp3'
    & python tests/make_isolated_embedded_mp3.py $source
    if ($LASTEXITCODE -ne 0) { throw 'R4 no-op fixture creation failed' }
    $noopBefore = Get-ReadonlyInventoryFingerprint $source
    $noopId = Get-R4FileIdentity $source
    $report = Invoke-IsolatedProbe '/metadata-isolation-probe-production-shadow-nochange'
    $receipt = Get-Content -LiteralPath $report -Raw
    if ($receipt -notmatch '(?m)^r4_attempted=0\s*$' -or
        $receipt -notmatch '(?m)^r4_recovery_required=false\s*$' -or
        $receipt -notmatch '(?m)^r4_cleanup_retained=false\s*$' -or
        (Get-R4FileIdentity $source) -cne $noopId) { throw 'R4 no-op changed target/cleanup state' }
    Assert-ReadonlyInventoryUnchanged $noopBefore
    Write-Host "R4_NATIVE_NOOP_$Architecture=PASS"
    $r4Retained = @()
    $r4Cases = @('restore-denied','backup-corrupt','backup-foreign','backup-unreadable',
        'postrestore-unverified','partial-install','foreign-target','finalize-changed','finalize-failure','finalize-lock-cancel')
    foreach ($fault in $r4Cases) {
        $caseDir = Join-Path $root ('r4-' + $fault)
        $source = Join-Path $caseDir 'track-01.mp3'
        $before = Join-Path $caseDir 'track-01.mp3.before'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'R4 fixture creation failed' }
        Copy-Item -LiteralPath $source -Destination $before
        $originalHash = (Get-FileHash -LiteralPath $before -Algorithm SHA256).Hash
        $originalIdentity = Get-R4FileIdentity $source
        $report = Invoke-IsolatedProbe ('/metadata-isolation-probe-r4-' + $fault)
        $receipt = Get-Content -LiteralPath $report -Raw
        if ($receipt -notmatch '(?m)^write_result=not_committed\s*$' -or
            $receipt -notmatch '(?m)^r4_attempted=1\s*$') {
            # Runner-local synthetic report only; no recovery path in public output.
            $receipt -split '\r?\n' | Where-Object { $_ -match '^(write_result|diagnostic_prepared|diagnostic_committable|diagnostic_committed|r4_attempted|r4_restored|r4_recovery_required|r4_cleanup_retained|error)=' } | ForEach-Object { Write-Host ('R4_PROBE: ' + $_) }
            throw "R4 actual transaction not exercised: $fault"
        }
        if ($fault -in @('finalize-changed','finalize-failure','finalize-lock-cancel')) {
            if ($receipt -notmatch '(?m)^r4_reentry_rejected=true\s*$') {
                throw 'R4 production command reentry fence did not reject all five calls'
            }
            Write-Host ('R4_NATIVE_FINALIZATION_REENTRY_' + $fault.ToUpperInvariant().Replace('-','_') + '_' + $Architecture + '=PASS')
        }
        if ($fault -ceq 'finalize-lock-cancel' -and
            $receipt -notmatch '(?m)^r4_lock_cancel_verified=true\s*$') {
            throw 'R4 actual contended SDK lock cancellation was not observed'
        }
        if ($fault -ceq 'finalize-failure') {
            if ($receipt -notmatch '(?m)^r4_restored=1\s*$' -or
                $receipt -notmatch '(?m)^r4_recovery_required=false\s*$' -or
                $receipt -notmatch '(?m)^r4_cleanup_retained=false\s*$' -or
                (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne $originalHash -or
                (Get-R4FileIdentity $source) -cne $originalIdentity) {
                throw 'R4 finalization rollback/cleanup verification failed'
            }
        } else {
            if ($receipt -notmatch '(?m)^r4_restored=0\s*$' -or
                $receipt -notmatch '(?m)^r4_recovery_required=true\s*$' -or
                $receipt -notmatch '(?m)^r4_cleanup_retained=true\s*$') { throw "R4 unsafe success/cleanup: $fault" }
            $match = [regex]::Match($receipt,'(?m)^r4_recovery_directory=([^\r\n]+)')
            if (-not $match.Success) { throw 'R4 missing private recovery location' }
            $recovery = [IO.Path]::GetFullPath($match.Groups[1].Value)
            if (-not $recovery.StartsWith($sessionTemp + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'R4 foreign recovery location' }
            $manifest = Join-Path $recovery 'recovery-1.txt'
            $resultRecord = Join-Path $recovery 'recovery-1.result.txt'
            if (-not (Test-Path -LiteralPath $resultRecord -PathType Leaf) -or
                (Get-Content -LiteralPath $resultRecord -Raw) -notmatch '(?m)^state=recovery_required\s*$') { throw 'R4 missing durable uncertain result' }
            $backup = Join-Path $recovery 'backup-1.mp3'
            $patch = Join-Path $recovery 'patched-1.mp3'
            if (-not (Test-Path -LiteralPath $manifest -PathType Leaf) -or
                -not (Test-Path -LiteralPath $backup -PathType Leaf) -or
                -not (Test-Path -LiteralPath $patch -PathType Leaf)) { throw "R4 missing retained evidence: $fault" }
            $mapping = Get-Content -LiteralPath $manifest -Raw
            $mappedSource = [regex]::Match($mapping,'(?m)^source=([^\r\n]+)')
            $mappedBackup = [regex]::Match($mapping,'(?m)^backup=([^\r\n]+)')
            if (-not $mappedSource.Success -or -not $mappedBackup.Success -or
                [IO.Path]::GetFullPath($mappedSource.Groups[1].Value) -ine $source -or
                [IO.Path]::GetFullPath($mappedBackup.Groups[1].Value) -ine $backup) { throw 'R4 incorrect recovery mapping' }
            $backupHash = (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash
            if ($fault -ceq 'backup-corrupt') {
                if ($backupHash -cne (Get-R4DamagedHash $before)) { throw 'R4 corruption was not injected' }
            } elseif ($backupHash -cne $originalHash) { throw "R4 retained backup not original: $fault" }
            if ($fault -ceq 'backup-foreign') {
                if ((Get-FileHash -LiteralPath ($backup + '.qa-original') -Algorithm SHA256).Hash -cne $originalHash -or
                    (Get-R4FileIdentity $backup) -ceq (Get-R4FileIdentity ($backup + '.qa-original'))) {
                    throw 'R4 displaced original backup was not retained'
                }
            }
            $expected = switch ($fault) {
                'partial-install' { Get-R4DamagedHash $before }
                'postrestore-unverified' { Get-R4DamagedHash $before }
                'finalize-changed' { Get-R4DamagedHash $patch }
                default { (Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash }
            }
            if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne $expected -or $expected -ceq $originalHash) {
                throw "R4 unexpected target state: $fault"
            }
            if ($fault -ceq 'foreign-target') {
                if ((Get-R4FileIdentity $source) -ceq $originalIdentity -or
                    (Get-R4FileIdentity ($source + '.qa-original')) -cne $originalIdentity -or
                    (Get-FileHash -LiteralPath ($source + '.qa-original') -Algorithm SHA256).Hash -cne $expected) {
                    throw 'R4 target rebind not exercised or foreign target overwritten'
                }
            } elseif ((Get-R4FileIdentity $source) -cne $originalIdentity) { throw 'R4 unexpected target identity change' }
            $r4Retained += @{ directory=$recovery; backup=$backup; backupHash=$backupHash;
                manifest=$manifest; manifestHash=(Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash;
                resultRecord=$resultRecord; resultHash=(Get-FileHash -LiteralPath $resultRecord -Algorithm SHA256).Hash;
                source=$source; sourceHash=$expected; sourceIdentity=(Get-R4FileIdentity $source) }
        }
        Write-Host ('R4_NATIVE_' + $fault.ToUpperInvariant().Replace('-','_') + '_' + $Architecture + '=PASS')
    }
    # Rollback after first install must not rewrite a merely prepared second file.
    $caseDir = Join-Path $root 'r4-touched-batch'
    $source = Join-Path $caseDir 'track-01.mp3'
    $second = Join-Path $caseDir 'track-02.mp3'
    & python tests/make_isolated_embedded_mp3.py $source
    if ($LASTEXITCODE -ne 0) { throw 'R4 batch fixture creation failed' }
    Copy-Item -LiteralPath $source -Destination $second
    $firstHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    $secondBefore = Get-ReadonlyInventoryFingerprint $second
    $secondIdentity = Get-R4FileIdentity $second
    $report = Invoke-IsolatedProbe '/metadata-isolation-probe-production-shadow-rollback' $second
    $receipt = Get-Content -LiteralPath $report -Raw
    if ($receipt -notmatch '(?m)^production_virtual_track_count=4\s*$' -or
        $receipt -notmatch '(?m)^write_result=not_committed\s*$' -or
        $receipt -notmatch '(?m)^r4_attempted=1\s*$' -or
        $receipt -notmatch '(?m)^r4_restored=1\s*$' -or
        $receipt -notmatch '(?m)^r4_cleanup_retained=false\s*$' -or
        (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne $firstHash -or
        (Get-R4FileIdentity $second) -cne $secondIdentity) {
        throw 'R4 touched-only batch rollback not verified'
    }
    Assert-ReadonlyInventoryUnchanged $secondBefore
    Write-Host "R4_NATIVE_TOUCHED_ONLY_BATCH_$Architecture=PASS"

    if ($RunRealAuditUia) {
        $caseDir = Join-Path $root 'real-audit-ui'
        $source = Join-Path $caseDir 'track-01.mp3'
        & python tests/make_isolated_embedded_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'Real Audit UI fixture generation failed' }
        $adapter = Join-Path (Get-Location).Path '.ci_shared/scripts/windows-ui-accessibility.ps1'
        & ./tests/assert_real_audit_uia.ps1 -FoobarPid $process.Id -Executable $exe -Workdir $portable -FixturePath $source -AdapterPath $adapter -InvokeSelectionProbe { param($source) Invoke-IsolatedProbe '/metadata-isolation-probe-audit-selection' } -InvokePairProbe { param($source) Invoke-IsolatedProbe '/metadata-isolation-probe-audit-pair' } -InvokeManyProbe { param($source) Invoke-IsolatedProbe '/metadata-isolation-probe-audit-many' }
        $columnReport = Invoke-IsolatedProbe '/metadata-isolation-probe-audit-internal-ui-state'
        Get-Content -LiteralPath $columnReport | Select-String -Pattern '^audit_column_restore' | ForEach-Object { Write-Host $_ }
        if (-not (Select-String -LiteralPath $columnReport -Pattern '^audit_column_restore_pass=true$' -Quiet)) {
            throw 'Original native column restoration regression failed'
        }
        Write-Host "REAL_HOST_COLUMN_RESTORE_$Architecture=PASS"
        Write-Host "REAL_HOST_PRODUCTION_AUDIT_UIA_$Architecture=PASS"
    }

    if ($RunRealTimingUia) {
        $caseDir = Join-Path $root 'real-virtual-timing-ui'
        $source = Join-Path $caseDir 'track-01.mp3'
        & python tests/make_isolated_timing_mp3.py $source
        if ($LASTEXITCODE -ne 0) { throw 'Real Virtual timing UI fixture creation failed' }
        $adapter = Join-Path (Get-Location).Path '.ci_shared/scripts/windows-ui-accessibility.ps1'
        & ./tests/assert_real_virtual_timing_uia.ps1 -FoobarPid $process.Id -Executable $exe -Workdir $portable -FixturePath $source -AdapterPath $adapter
        Write-Host ('REAL_HOST_PRODUCTION_VIRTUAL_TIMING_UIA_' + $Architecture + '=PASS')
    }

    # A new genuine host calls actual startup cleanup on prior dead-process
    # session directories. Check retained data by independent SHA256 afterwards.
    if ($r4Retained.Count -ne 9) { throw 'Incomplete R4 retained cases' }
    # Legacy/crash-before-intent directory with no durable outcome: never
    # infer that a dead process makes its backup disposable.
    $legacyDir = Join-Path $sessionTemp ('foo_metadata_isolation-' + $process.Id + '-1-99999')
    $null = New-Item -ItemType Directory -Path $legacyDir
    $legacyBackup = Join-Path $legacyDir 'backup-1.mp3'
    Copy-Item -LiteralPath $source -Destination $legacyBackup
    $legacyHash = (Get-FileHash -LiteralPath $legacyBackup -Algorithm SHA256).Hash
    $exitLauncher = Start-Process -FilePath $exe -WorkingDirectory $portable -ArgumentList '/exit' -PassThru
    if (-not $exitLauncher.WaitForExit(20000) -or -not $process.WaitForExit(20000)) {
        throw 'R4 old host did not terminate gracefully'
    }
    $process = Start-Process -FilePath $exe -WorkingDirectory $portable -PassThru
    $ready = $false
    for ($i=0; $i -lt 70; $i++) {
        Start-Sleep -Milliseconds 500
        $process.Refresh()
        if ($process.HasExited) { throw 'R4 restarted host crashed' }
        try {
            $found = @((Get-Process -Id $process.Id -ErrorAction Stop).Modules |
                Where-Object { $_.ModuleName -ieq 'foo_metadata_isolation.dll' -and
                    $_.FileName.StartsWith($portable,[StringComparison]::OrdinalIgnoreCase) })
            if ($found.Count -eq 1) { $ready = $true; break }
        } catch [System.ComponentModel.Win32Exception] { }
    }
    if (-not $ready) { throw 'R4 restart component not loaded' }
    $source = Join-Path $root 'r4-restart-inventory\track-01.mp3'
    & python tests/make_isolated_embedded_mp3.py $source
    if ($LASTEXITCODE -ne 0) { throw 'R4 restart fixture creation failed' }
    $null = Invoke-IsolatedProbe '/metadata-isolation-probe-embedded-cue-inventory'
    if ((Get-FileHash -LiteralPath $legacyBackup -Algorithm SHA256).Hash -cne $legacyHash) {
        throw 'R4 ambiguous legacy recovery not retained'
    }
    foreach ($owned in $r4Retained) {
        if ((Get-FileHash -LiteralPath $owned.backup -Algorithm SHA256).Hash -cne $owned.backupHash -or
            (Get-FileHash -LiteralPath $owned.manifest -Algorithm SHA256).Hash -cne $owned.manifestHash -or
            (Get-FileHash -LiteralPath $owned.resultRecord -Algorithm SHA256).Hash -cne $owned.resultHash -or
            (Get-FileHash -LiteralPath $owned.source -Algorithm SHA256).Hash -cne $owned.sourceHash -or
            (Get-R4FileIdentity $owned.source) -cne $owned.sourceIdentity) {
            throw 'R4 recovery evidence or source state did not survive native restart'
        }
    }
    Write-Host "R4_NATIVE_RESTART_RETENTION_$Architecture=PASS"

} finally {
    [Environment]::SetEnvironmentVariable('TEMP',$priorTemp,'Process')
    [Environment]::SetEnvironmentVariable('TMP',$priorTmp,'Process')
    [Environment]::SetEnvironmentVariable('MI_R4_QA_ROOT',$priorR4Root,'Process')
    [Environment]::SetEnvironmentVariable('DISCOGGER_QA_MEDIA_DIR',$priorDiscoggerQaDir,'Process')
    if ($null -ne $process) {
        try {
            if (-not $process.HasExited) {
                Stop-Process -Id $process.Id -Force -ErrorAction Stop
            }
        } catch {
            Write-Warning 'Could not stop disposable host process'
        }
    }
    if (Test-Path -LiteralPath $root) {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
