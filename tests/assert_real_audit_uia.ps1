[CmdletBinding()]
param(
  [Parameter(Mandatory)][int]$FoobarPid,
  [Parameter(Mandatory)][string]$Executable,
  [Parameter(Mandatory)][string]$Workdir,
  [Parameter(Mandatory)][string]$FixturePath,
  [Parameter(Mandatory)][scriptblock]$InvokeSelectionProbe,
  [Parameter(Mandatory)][scriptblock]$InvokePairProbe,
  [Parameter(Mandatory)][scriptblock]$InvokeManyProbe,
  [Parameter(Mandatory)][string]$AdapterPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) {
  throw 'Native UIA test is restricted to disposable GitHub Windows runners'
}
$root=[IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\') + '\'
$fixture=[IO.Path]::GetFullPath($FixturePath)
if (-not $fixture.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetFileName($fixture) -cne 'track-01.mp3') {
  throw 'Refusing non-disposable UIA media fixture'
}
if (-not (Test-Path -LiteralPath $AdapterPath) -or
    -not (Test-Path -LiteralPath $fixture)) {
  throw 'UIA adapter or synthetic fixture missing'
}
. $AdapterPath

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class MetadataIsolationWindowLocator {
  public delegate bool Visitor(IntPtr window, IntPtr state);
  [DllImport("user32.dll")] public static extern bool EnumWindows(Visitor visitor, IntPtr state);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr window, StringBuilder output, int maxCount);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr window, StringBuilder output, int maxCount);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left,Top,Right,Bottom; }
  [DllImport("user32.dll",SetLastError=true)] private static extern bool GetWindowRect(IntPtr window,out RECT rect);
  public static int[] NativeRectangle(IntPtr window) {
    RECT rect;
    if(!GetWindowRect(window,out rect)) throw new InvalidOperationException("Native Audit rectangle unavailable");
    return new int[] {rect.Left,rect.Top,rect.Right-rect.Left,rect.Bottom-rect.Top};
  }
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr window, uint command);
  [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent, IntPtr child);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr window, int controlId);
  [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", SetLastError=true)]
  private static extern IntPtr SendMessageTimeout(IntPtr window,uint message,IntPtr wParam,IntPtr lParam,uint flags,uint timeout,out IntPtr result);
  // GetWindowTextW cannot retrieve EDIT text from a different process.
  // WM_GETTEXT is a system message: Windows marshals the output buffer across
  // processes, so this is an independent native oracle for the UIA value.
  [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode, SetLastError=true)]
  private static extern IntPtr SendTextMessageTimeout(IntPtr window,uint message,IntPtr wParam,StringBuilder output,uint flags,uint timeout,out IntPtr result);
  public static string ReadEditText(IntPtr window) {
    if(window==IntPtr.Zero) throw new InvalidOperationException("Native Audit detail EDIT missing");
    var output=new StringBuilder(4096);
    IntPtr copied;
    if(SendTextMessageTimeout(window,0x000D,new IntPtr(output.Capacity),output,0x0002,2500,out copied)==IntPtr.Zero)
      throw new InvalidOperationException("Native Audit detail WM_GETTEXT timed out");
    if(copied.ToInt64() >= output.Capacity-1)
      throw new InvalidOperationException("Native Audit detail exceeds test buffer");
    return output.ToString();
  }
  [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr window);
  [DllImport("user32.dll")] public static extern bool EnableWindow(IntPtr window,bool enabled);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window,int command);
  [DllImport("user32.dll", EntryPoint="PostMessageW", SetLastError=true)] public static extern bool PostMessage(IntPtr window,uint message,IntPtr wParam,IntPtr lParam);
  public static IntPtr SendMessage(IntPtr window,uint message,IntPtr wParam,IntPtr lParam) {
    IntPtr result;
    if (window==IntPtr.Zero || SendMessageTimeout(window,message,wParam,lParam,0x0002,2500,out result)==IntPtr.Zero)
      throw new InvalidOperationException("Audited native control did not respond within 2.5s; message="+message.ToString("X"));
    return result;
  }
  public static string Status(IntPtr window) {
    IntPtr label=GetDlgItem(window,1201);
    if (label==IntPtr.Zero) throw new InvalidOperationException("Audit status control missing");
    var text=new StringBuilder(512);
    GetWindowTextW(label,text,text.Capacity);
    return text.ToString();
  }
  public static int ItemCount(IntPtr window) {
    IntPtr list=GetDlgItem(window,1203);
    if (list==IntPtr.Zero) throw new InvalidOperationException("Audit ListView missing");
    return checked((int)SendMessage(list,0x1004,IntPtr.Zero,IntPtr.Zero).ToInt64());
  }
  public static int CurrentFilter(IntPtr window) {
    IntPtr combo=GetDlgItem(window,1202);
    if (combo==IntPtr.Zero) throw new InvalidOperationException("Audit filter missing");
    return checked((int)SendMessage(combo,0x0147,IntPtr.Zero,IntPtr.Zero).ToInt64());
  }
  public static void SelectFilter(IntPtr window,int index) {
    IntPtr combo=GetDlgItem(window,1202);
    if (combo==IntPtr.Zero) throw new InvalidOperationException("Audit filter missing");
    long selected=SendMessage(combo,0x014E,new IntPtr(index),IntPtr.Zero).ToInt64();
    if (selected!=index) throw new InvalidOperationException("Audit filter selection rejected");
    // Wait for the real CBN_SELCHANGE handler to finish. The All filter can
    // retain the same native row count, so count polling cannot acknowledge
    // an asynchronous posted command before testing old provider lifetime.
    SendMessage(window,0x0111,new IntPtr((1 << 16) | 1202),combo);
  }
  public static bool PhysicalEditEnabled(IntPtr window) {
    IntPtr button=GetDlgItem(window,1206);
    if(button==IntPtr.Zero) throw new InvalidOperationException("Physical Properties control missing");
    return IsWindowEnabled(button);
  }
  public static void FailNextLibraryEnumeration(IntPtr window) {
    if (!PostMessage(window,0x8000+0x64,IntPtr.Zero,IntPtr.Zero))
      throw new InvalidOperationException("Synthetic library enumeration probe rejected");
  }
  public static void Rescan(IntPtr window) {
    IntPtr button=GetDlgItem(window,1204);
    if (button==IntPtr.Zero || !IsWindowEnabled(button))
      throw new InvalidOperationException("Audit Rescan control unavailable");
    // BM_CLICK is a synchronous native button command and is processed on
    // the target GUI thread before the host status is inspected.
    SendMessage(button,0x00F5,IntPtr.Zero,IntPtr.Zero);
  }
  public static void SortFirstColumn(IntPtr window) {
    IntPtr list=GetDlgItem(window,1203);
    IntPtr header=SendMessage(list,0x101F,IntPtr.Zero,IntPtr.Zero);
    if(header==IntPtr.Zero) throw new InvalidOperationException("Audit native header missing");
    // Real header input, handled by the original ListView/WM_NOTIFY path.
    IntPtr point=new IntPtr((8 << 16) | 10);
    SendMessage(header,0x0201,new IntPtr(1),point);
    SendMessage(header,0x0202,IntPtr.Zero,point);
  }
  public static void ArmActionReentry(IntPtr window,int mode) {
    if(SendMessage(window,0x8000+0x65,new IntPtr(mode),IntPtr.Zero).ToInt64()!=1)
      throw new InvalidOperationException("Disposable original Audit action reentry probe rejected");
  }
  public static IntPtr FindProperties(int processId, bool fixtureOnly=false, bool frameOnly=false) {
    IntPtr found=IntPtr.Zero;
    int count=0;
    EnumWindows((window, ignored) => {
      uint owner;
      GetWindowThreadProcessId(window,out owner);
      if(owner!=(uint)processId || !IsWindowVisible(window))return true;
      var name=new StringBuilder(512);
      GetWindowTextW(window,name,name.Capacity);
      if(name.ToString().StartsWith("Properties",StringComparison.Ordinal)) {
        // The real editor exposes both a generic Properties dialog and a
        // target-titled frame. Negative checks detect either; positive close
        // targets only the frame for the known synthetic physical TITLE.
        var className=new StringBuilder(128);
        GetClassNameW(window,className,className.Capacity);
        bool editor=className.ToString()=="#32770" &&
          GetDlgItem(window,1)!=IntPtr.Zero && GetDlgItem(window,2)!=IntPtr.Zero;
        if(fixtureOnly) Console.WriteLine("AUDIT_PROPERTIES_CANDIDATE class="+className.ToString()+
          "; editor="+editor+"; title="+name.ToString());
        if(editor && (!fixtureOnly || name.ToString()=="Properties - Physical Original Title") &&
           (!frameOnly || name.ToString()!="Properties")) {
          found=window; count++;
        }
      }
      return true;
    },IntPtr.Zero);
    if((fixtureOnly || frameOnly) && count>1)
      throw new InvalidOperationException("Ambiguous native physical fixture Properties frames");
    return found;
  }
  public static IntPtr FindOwned(int processId, string title) {
    IntPtr found=IntPtr.Zero;
    int count=0;
    EnumWindows((window, ignored) => {
      uint owner;
      GetWindowThreadProcessId(window, out owner);
      if (owner != (uint)processId || !IsWindowVisible(window)) return true;
      var name=new StringBuilder(256);
      GetWindowTextW(window, name, name.Capacity);
      if (String.Equals(name.ToString(),title,StringComparison.Ordinal)) {
        found=window; count++;
      }
      return true;
    },IntPtr.Zero);
    return count == 1 ? found : IntPtr.Zero;
  }
}
'@

$title='Metadata Isolation - Physical Metadata Audit'
$context='Metadata Isolation/Audit physical metadata for selection...'
function Open-Audit {
  param([string]$menu)
  $cli='/context_command:"'+$menu+'"'
  $p=Start-Process -FilePath $Executable -WorkingDirectory $Workdir -ArgumentList @($cli,('"' + $fixture + '"')) -PassThru
  if (-not $p.WaitForExit(20000)) { throw 'Context command launcher timeout' }
  if ($p.ExitCode -ne 0) { throw 'Context command launcher failed' }
}
function Find-Audit {
  for($i=0;$i -lt 70;$i++){
    $window=[MetadataIsolationWindowLocator]::FindOwned($FoobarPid,$title)
    if($window -ne [IntPtr]::Zero){return $window}
    Start-Sleep -Milliseconds 200
  }
  return [IntPtr]::Zero
}
$before=(Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
$beforeMtime=(Get-Item -LiteralPath $fixture).LastWriteTimeUtc.Ticks
Open-Audit $context
$window=Find-Audit
if($window -eq [IntPtr]::Zero) {
  # Some foobar builds expose the context command only by leaf label.
  Open-Audit 'Audit physical metadata for selection...'
  $window=Find-Audit
}
if($window -eq [IntPtr]::Zero){throw 'Real foobar Audit HWND not found as exactly one visible process-owned window'}
$result=Test-WindowsUiAccessibility -WindowHandle $window -RequiredNames @(
    'Rescan','Cancel scan','Edit physical metadata...','Reset columns','Close')
if(-not $result.Passed){
  throw ('Real Audit UIA geometry failed: '+($result.Issues -join ','))
}
Write-Host 'PRODUCTION_AUDIT_UIA_GEOMETRY=PASS'
Write-Host ('PRODUCTION_AUDIT_UIA_EXPECTED_ELEMENTS='+$result.ExpectedElements)
Open-Audit $context
$reopened=Find-Audit
if($reopened -eq [IntPtr]::Zero -or $reopened -ne $window){
  throw 'Real Audit dialog duplicated or failed to reuse process-owned HWND'
}
Write-Host 'PRODUCTION_AUDIT_MODELESS_REUSE=PASS'
# The source is intentionally INCOMPLETE: physical DATE is absent while
# TITLE/ARTIST/ALBUM/GENRE and the embedded CUESHEET exist.
function Assert-CompletedAudit {
  param([IntPtr]$Dialog, [int]$Count=1)
  $expected = "Audited $Count embedded-Cue physical files: $Count problems, 0 OK"
  for($i=0;$i -lt 150;$i++){
    $status=[MetadataIsolationWindowLocator]::Status($Dialog)
    if($status -eq $expected){
      return
    }
    if($status.StartsWith('Audit failed',[StringComparison]::Ordinal)){
      throw 'Actual Audit reports a physical metadata read failure'
    }
    Start-Sleep -Milliseconds 100
  }
  # Report the bounded actual native state, rather than hiding all failures
  # behind UNEXPECTED; this identifies a missing context selection on CI.
  $statusClass=if($status.StartsWith('Scanning')){'SCANNING'}else{'UNEXPECTED'}
  $safeStatus=($status -replace '[\r\n]', ' ')
  if($safeStatus.Length -gt 240){$safeStatus=$safeStatus.Substring(0,240)}
  throw ('Actual read-only audit did not complete with expected classification; status class=' +
    $statusClass + '; status=' + $safeStatus +
    '; rows=' + [MetadataIsolationWindowLocator]::ItemCount($Dialog) +
    '; filter=' + [MetadataIsolationWindowLocator]::CurrentFilter($Dialog) +
    '; physical_edit_enabled=' + [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog))
}
Assert-CompletedAudit $window
Write-Host ('AUDIT_DEFAULT_FILTER_INDEX='+[MetadataIsolationWindowLocator]::CurrentFilter($window))
Write-Host ('AUDIT_DEFAULT_VISIBLE_ROWS='+[MetadataIsolationWindowLocator]::ItemCount($window))
if ([MetadataIsolationWindowLocator]::ItemCount($window) -ne 1) { throw 'Audit results list must contain exactly one synthetic problem row' }
# Independent UIA view of the actual native SysListView32 (no Win32 messages).
$ownedList=[MetadataIsolationWindowLocator]::GetDlgItem($window,1203)
$uiList=[System.Windows.Automation.AutomationElement]::FromHandle($ownedList)
if($null -eq $uiList){throw 'Native Audit ListView is not exposed through Windows UIA'}
$uiDataRows=$uiList.FindAll(
  [System.Windows.Automation.TreeScope]::Descendants,
  [System.Windows.Automation.PropertyCondition]::new(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::DataItem))
$uiListRows=$uiList.FindAll(
  [System.Windows.Automation.TreeScope]::Descendants,
  [System.Windows.Automation.PropertyCondition]::new(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::ListItem))
Write-Host ('AUDIT_DEFAULT_UIA_DATAITEMS='+$uiDataRows.Count)
Write-Host ('AUDIT_DEFAULT_UIA_LISTITEMS='+$uiListRows.Count)


# Test-only accessibility diagnostics. Native ListView counts are evaluated
# separately; these observations may be PENDING, never forged into a UIA PASS.
$rawWalker=[System.Windows.Automation.TreeWalker]::RawViewWalker
$rawChild=$rawWalker.GetFirstChild($uiList)
$rawCount=0
$rawListItems=0
while($null -ne $rawChild -and $rawCount -lt 64){
  $rawCount++
  $type=$rawChild.Current.ControlType
  if($type -eq [System.Windows.Automation.ControlType]::ListItem -or
     $type -eq [System.Windows.Automation.ControlType]::DataItem){$rawListItems++}
  $rawChild=$rawWalker.GetNextSibling($rawChild)
}
Write-Host ('AUDIT_UIA_RAW_CHILDREN='+$rawCount)
Write-Host ('AUDIT_UIA_RAW_DIRECT_ROW_CHILDREN='+$rawListItems)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class IsolatedAuditMsaa {
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"), InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleMinimal {
    [DispId(-5001)] int accChildCount { get; }
  }
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"), InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleRole {
    [DispId(-5006)] object this[object child] { get; }
  }
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"), InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleName {
    [DispId(-5003)] string this[object child] { get; }
  }
  [DllImport("oleacc.dll", ExactSpelling=true)]
  private static extern int AccessibleObjectFromWindow(
     IntPtr hwnd, int dwObjectID, ref Guid riid,
     [MarshalAs(UnmanagedType.Interface)] out IAccessibleMinimal accessible);
  public static int[] ChildRoleSummary(IntPtr hwnd) {
    var iid = new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
    IAccessibleMinimal accessible = null;
    int hr = AccessibleObjectFromWindow(hwnd, -4, ref iid, out accessible);
    if (hr != 0 || accessible == null) return new int[] { hr, -1, -1, -1, -1 };
    try {
      int limit = Math.Min(32, accessible.accChildCount);
      int listItems=0, expectedNames=0, readFailures=0;
      IAccessibleRole roleView=(IAccessibleRole)accessible;
      IAccessibleName nameView=(IAccessibleName)accessible;
      for (int i=1; i<=limit; i++) {
        try {
          object role = roleView[i];
          if (role != null && Convert.ToInt32(role)==34) listItems++;
          var label = nameView[i];
          if (label != null && label.IndexOf("Incomplete", StringComparison.OrdinalIgnoreCase)>=0) expectedNames++;
        } catch (Exception) { readFailures++; }
      }
      return new int[] { hr, limit, listItems, expectedNames, readFailures };
    } catch (Exception) { return new int[] { hr, -2, -2, -2, -2 }; }
    finally { if (accessible != null) Marshal.ReleaseComObject(accessible); }
  }
  public static int[] ChildCount(IntPtr hwnd) {
    var iid = new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
    IAccessibleMinimal accessible = null;
    int hr = AccessibleObjectFromWindow(hwnd, -4, ref iid, out accessible);
    if (hr != 0 || accessible == null) return new int[] { hr, -1 };
    try { return new int[] { hr, accessible.accChildCount }; }
    catch (COMException ex) { return new int[] { ex.ErrorCode, -2 }; }
    finally { if (accessible != null) Marshal.ReleaseComObject(accessible); }
  }
}
'@
$msaa=[IsolatedAuditMsaa]::ChildCount($ownedList)
Write-Host ('AUDIT_MSAA_HRESULT='+$msaa[0])
Write-Host ('AUDIT_MSAA_CHILDREN='+$msaa[1])
$msaaDetails=[IsolatedAuditMsaa]::ChildRoleSummary($ownedList)
Write-Host ('AUDIT_MSAA_INSPECTED_CHILDREN='+$msaaDetails[1])
Write-Host ('AUDIT_MSAA_LISTITEM_ROLES='+$msaaDetails[2])
Write-Host ('AUDIT_MSAA_SYNTHETIC_INCOMPLETE_NAMES='+$msaaDetails[3])
Write-Host ('AUDIT_MSAA_DETAIL_FAILURES='+$msaaDetails[4])
if($msaa[0] -ne 0 -or $msaaDetails[0] -ne 0 -or
   $msaa[1] -ne $msaaDetails[1] -or
   $msaaDetails[2] -ne 1 -or $msaaDetails[3] -ne 1 -or
   $msaaDetails[4] -ne 0){
  throw 'Native Audit MSAA accessibility does not expose exactly one readable synthetic INCOMPLETE result row'
}
Write-Host 'PRODUCTION_AUDIT_MSAA_SINGLE_ROW=PASS'
# Independently prove that a real keyboard can focus/select the native audit
# row and that its actual MSAA accessible state reflects the selection.
# This is evidence for keyboard+MSAA, not full UIA/screen-reader acceptance.
& ./tests/assert_real_audit_keyboard_msaa.ps1 -FoobarPid $FoobarPid -AuditHwnd $window -ListHwnd $ownedList

# Read actual selected data from an independent, visible, read-only
# Windows EDIT control. Unlike native ListView row enumeration, its standard
# UIA ValuePattern does not depend on the host's ListView accessibility
# provider. Require real data: never substitute a PowerShell-computed label.
$detailHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($window,1212)
if($detailHwnd -eq [IntPtr]::Zero) {
  throw 'Actual Audit accessible selected-result control missing'
}
# The real user flow is HOME in the ListView followed by Tab to the
# read-only detail. Ask the dialog manager to move focus as the keyboard
# would; the production EN_SETFOCUS handler must refresh the selected row.
# No synthetic call directly into application model code is permitted.
[void][MetadataIsolationWindowLocator]::SendMessage(
  $window,0x0028,$detailHwnd,[IntPtr]::new(1))
Start-Sleep -Milliseconds 100
$detailElement=[System.Windows.Automation.AutomationElement]::FromHandle($detailHwnd)
if($null -eq $detailElement) {
  throw 'Accessible selected-result control not exposed as Windows UIA element'
}
$detailType=$detailElement.Current.ControlType.ProgrammaticName
Write-Host ('PRODUCTION_AUDIT_DETAIL_UIA_CONTROL_TYPE='+$detailType)
# Verify UIA and native MSAA independently on the real selected detail.
$valuePattern=$null
if($detailElement.TryGetCurrentPattern(
    [System.Windows.Automation.ValuePattern]::Pattern,[ref]$valuePattern)) {
  $value=[System.Windows.Automation.ValuePattern]$valuePattern
  if(-not $value.Current.IsReadOnly) {
    throw 'Native Audit selected result UIA ValuePattern is unexpectedly writable'
  }
  # Compare the provider's actual value against the independent native
  # selection text. Merely exposing a read-only pattern is insufficient.
  $uiSelectedValue=$value.Current.Value
  $nativeSelected=[MetadataIsolationWindowLocator]::ReadEditText($detailHwnd)
  if($uiSelectedValue -cne $nativeSelected -or
     $uiSelectedValue.IndexOf('INCOMPLETE',[StringComparison]::OrdinalIgnoreCase) -lt 0 -or
     $uiSelectedValue.IndexOf('track-01.mp3',[StringComparison]::OrdinalIgnoreCase) -lt 0 -or
     $uiSelectedValue.IndexOf('DATE',[StringComparison]::OrdinalIgnoreCase) -lt 0){
    throw 'Actual UIA ValuePattern does not match the selected synthetic result'
  }
  Write-Host 'PRODUCTION_AUDIT_SELECTED_RESULT_UIA_VALUE_PATTERN=PASS'
}else{
  throw 'The selected result must expose a read-only UI Automation ValuePattern'
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MetadataIsolationAuditDetailAccessibility {
    [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),
      InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
    public interface IAccessibleValue {
        [DispId(-5004)] string this[object child] { get; }
    }
    [DllImport("oleacc.dll", ExactSpelling=true)]
    static extern int AccessibleObjectFromWindow(
        IntPtr hwnd, int dwObjectID, ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IAccessibleValue accessible);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW", SetLastError=true)]
    static extern int GetWindowLong(IntPtr hwnd,int index);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int GetClassNameW(IntPtr hwnd,
        [Out] System.Text.StringBuilder name,int capacity);

    public static bool NativeReadOnlyEdit(IntPtr hwnd) {
        var className = new System.Text.StringBuilder(64);
        GetClassNameW(hwnd,className,className.Capacity);
        // ES_READONLY=0x0800, GWL_STYLE=-16.
        return String.Equals(className.ToString(),"Edit",StringComparison.OrdinalIgnoreCase)
            && (GetWindowLong(hwnd,-16) & 0x0800) != 0;
    }
    public static string GetNativeAccessibleValue(IntPtr hwnd) {
        var iid=new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
        IAccessibleValue accessible=null;
        int hr=AccessibleObjectFromWindow(hwnd,-4,ref iid,out accessible);
        if(hr!=0 || accessible==null) throw new COMException(
            "Real native selected-result EDIT has no MSAA accessible object",hr);
        try { return accessible[0]; }
        finally { Marshal.ReleaseComObject(accessible); }
    }
}
'@

if(-not [MetadataIsolationAuditDetailAccessibility]::NativeReadOnlyEdit($detailHwnd)) {
  throw 'Actual selected-result Windows control is not a read-only Edit'
}
$actualDetail=[MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd)
# Only an automatically generated runner-local, copyright-free MP3 is present.
# Diagnose native EDIT text versus the MSAA object's own value without ever
# printing live library metadata, tokens, settings or paths outside RUNNER_TEMP.
$nativeDetail=[System.Text.StringBuilder]::new(1024)
[void][MetadataIsolationWindowLocator]::GetWindowTextW(
  $detailHwnd,$nativeDetail,$nativeDetail.Capacity)
$msaaText=if($null -eq $actualDetail){''}else{[string]$actualDetail}
$nativeText=$nativeDetail.ToString()
Write-Host ('AUDIT_ACCESSIBLE_DETAIL_NATIVE_LENGTH='+$nativeText.Length)
Write-Host ('AUDIT_ACCESSIBLE_DETAIL_MSAA_LENGTH='+$msaaText.Length)
foreach($token in @('INCOMPLETE','track-01.mp3','DATE')){
  Write-Host ('AUDIT_ACCESSIBLE_DETAIL_NATIVE_'+$token.Replace('-','_')+'='+(
      $nativeText.IndexOf($token,[StringComparison]::OrdinalIgnoreCase) -ge 0))
  Write-Host ('AUDIT_ACCESSIBLE_DETAIL_MSAA_'+$token.Replace('-','_')+'='+(
      $msaaText.IndexOf($token,[StringComparison]::OrdinalIgnoreCase) -ge 0))
}
if([string]::IsNullOrWhiteSpace($actualDetail) -or
   $actualDetail.IndexOf('INCOMPLETE',[StringComparison]::OrdinalIgnoreCase) -lt 0 -or
   $actualDetail.IndexOf('track-01.mp3',[StringComparison]::OrdinalIgnoreCase) -lt 0 -or
   $actualDetail.IndexOf('DATE',[StringComparison]::OrdinalIgnoreCase) -lt 0) {
  throw 'Real MSAA selected-result value omits synthetic status/file/missing-field details'
}
Write-Host 'PRODUCTION_AUDIT_SELECTED_RESULT_READONLY_MSAA_VALUE=PASS'

$uiRowCount=$uiDataRows.Count+$uiListRows.Count
if($uiRowCount -gt 0){
  if($uiRowCount -ne 1){ throw 'Native Audit UIA has inconsistent result child count' }
  $uiRow=if($uiDataRows.Count -eq 1){$uiDataRows.Item(0)}else{$uiListRows.Item(0)}
  $uiRowBounds=$uiRow.Current.BoundingRectangle
  if($uiRow.Current.IsOffscreen -or $uiRowBounds.Width -lt 2 -or $uiRowBounds.Height -lt 2){
    throw 'Native Audit UIA result row offscreen or without usable bounds'
  }
  $uiRootBounds=$uiList.Current.BoundingRectangle
  $intersection=[System.Windows.Rect]::Intersect($uiRootBounds,$uiRowBounds)
  if($intersection.IsEmpty -or $intersection.Width -lt 2 -or $intersection.Height -lt 2){
    throw 'Native Audit UIA result row outside parent ListView'
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_RESULT_ROW=PASS'
}else{
  throw 'Production Audit provider failed to expose actual UIA result rows'
}

. ./tests/assert_real_audit_result_rows.ps1
$rowProof=Assert-AuditUiaRows $window $uiList 1 @('track-01.mp3')
Assert-AuditUiaSelection $window $rowProof[0] 'track-01.mp3'

Write-Host 'PRODUCTION_AUDIT_INCOMPLETE_CLASSIFIER=PASS'
# Each change is applied to the actual production ComboBox and WM_COMMAND,
# never by calling internal C++ application logic or mocking rows.
foreach($entry in @(
  @{Name='All';Index=1;Expected=1},
  @{Name='OK';Index=6;Expected=0},
  @{Name='Incomplete';Index=3;Expected=1},
  @{Name='Empty';Index=2;Expected=0},
  @{Name='Problems';Index=0;Expected=1},
  @{Name='Mismatch';Index=4;Expected=0},
  @{Name='Review';Index=5;Expected=0}
)){
  $staleRow=$null
  $stalePattern=$null
  if($rowProof.Count -gt 0){
    $staleRow=$rowProof[0]
    $stalePattern=$staleRow.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  }
  [MetadataIsolationWindowLocator]::SelectFilter($window,[int]$entry.Index)
  $seen=-1
  for($retry=0;$retry -lt 50;$retry++){
    $seen=[MetadataIsolationWindowLocator]::ItemCount($window)
    if($seen -eq [int]$entry.Expected){break}
    Start-Sleep -Milliseconds 100
  }
  if($seen -ne [int]$entry.Expected){
    throw ('Actual native audit '+$entry.Name+' filter count incorrect; expected '+$entry.Expected+' observed '+$seen)
  }
  if($null -ne $staleRow){Assert-AuditUiaStale $staleRow $stalePattern}
  $rowProof=Assert-AuditUiaRows $window $uiList ([int]$entry.Expected) @('track-01.mp3')
  if($entry.Expected -eq 1){Assert-AuditUiaSelection $window $rowProof[0] 'track-01.mp3'}
  # Independently inspect the actual native ListView selected-item count
  # and the live MSAA value of the production read-only detail control.
  # A zero-row filter MUST erase the previously selected synthetic file
  # from the accessible value; no stale hidden-result disclosure is allowed.
  $actualList=[MetadataIsolationWindowLocator]::GetDlgItem($window,1203)
  $selectedCount=[MetadataIsolationWindowLocator]::SendMessage(
      $actualList,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($selectedCount -lt 0 -or $selectedCount -gt $seen){
    throw "Audit $($entry.Name) filter has an inconsistent native selection count"
  }
  if($seen -eq 0){
    if($selectedCount -ne 0){
      throw "Audit $($entry.Name) filter retained a hidden native selection"
    }
    $clear=$false
    for($detailRetry=0;$detailRetry -lt 40;$detailRetry++){
      $detailValue=[MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd)
      if($detailValue -ceq 'No result selected.'){$clear=$true;break}
      Start-Sleep -Milliseconds 50
    }
    if(-not $clear){
      throw "Audit $($entry.Name) filter leaked a stale selected-result accessible value"
    }
    # The same hidden result must also disappear from the independent UIA
    # provider when it exposes ValuePattern. Do not turn an absent provider
    # into a fabricated PASS.
    if($null -ne $valuePattern){
      $uiClear=$false
      for($uiRetry=0;$uiRetry -lt 40;$uiRetry++){
        $uiValue=([System.Windows.Automation.ValuePattern]$valuePattern).Current.Value
        if($uiValue -ceq 'No result selected.'){$uiClear=$true;break}
        Start-Sleep -Milliseconds 50
      }
      if(-not $uiClear){
        throw "Audit $($entry.Name) filter leaked a stale UIA ValuePattern result"
      }
      Write-Host ('PRODUCTION_AUDIT_HIDDEN_RESULT_UIA_CLEAR_'+$entry.Name.ToUpperInvariant()+'=PASS')
    }
    Write-Host ('PRODUCTION_AUDIT_HIDDEN_RESULT_MSAA_CLEAR_'+$entry.Name.ToUpperInvariant()+'=PASS')
  }
  Write-Host ('AUDIT_NATIVE_FILTER_'+$entry.Name.ToUpperInvariant()+'=PASS')
}
Write-Host 'PRODUCTION_AUDIT_NATIVE_FILTER_MATRIX=PASS'
Write-Host 'PRODUCTION_AUDIT_UIA_FILTER_STALE_MATRIX=PASS'
# Re-show a previously hidden row without silently reselecting it.
[MetadataIsolationWindowLocator]::SelectFilter($window,0)
$rows=-1
for($retry=0;$retry -lt 50;$retry++){
  $rows=[MetadataIsolationWindowLocator]::ItemCount($window)
  if($rows -eq 1){break}
  Start-Sleep -Milliseconds 100
}
if($rows -ne 1){throw 'Audit result failed to reappear'}
$list=[MetadataIsolationWindowLocator]::GetDlgItem($window,1203)
$selected=[MetadataIsolationWindowLocator]::SendMessage($list,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
if($selected -ne 0){throw 'Audit resurrected a hidden selection'}
$edit=[MetadataIsolationWindowLocator]::GetDlgItem($window,1206)
if($edit -eq [IntPtr]::Zero -or [MetadataIsolationWindowLocator]::IsWindowEnabled($edit)){
  throw 'Physical Edit enabled with no selected row'
}
$cleared=$false
for($retry=0;$retry -lt 40;$retry++){
  $value=[MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd)
  if($value -ceq 'No result selected.'){$cleared=$true;break}
  Start-Sleep -Milliseconds 50
}
if(-not $cleared){throw 'Audit accessible value resurrected hidden result'}
if($null -ne $valuePattern -and
   ([System.Windows.Automation.ValuePattern]$valuePattern).Current.Value -cne 'No result selected.'){
  throw 'Audit UIA ValuePattern resurrected the hidden result'
}
Write-Host 'PRODUCTION_AUDIT_HIDDEN_SELECTION_NOT_RESURRECTED=PASS'
# BM_CLICK is a real native button event, not a direct test callback.
[MetadataIsolationWindowLocator]::Rescan($window)
$scanObserved=$false
for($i=0;$i -lt 40;$i++){
  $pending=[MetadataIsolationWindowLocator]::Status($window)
  if($pending.StartsWith('Scanning physical metadata') -or
     $pending.StartsWith('Finding embedded-Cue physical sources')){ $scanObserved=$true;break }
  Start-Sleep -Milliseconds 50
}
if(-not $scanObserved){
  throw 'Native Rescan did not trigger an observable read-only scan'
}
# The synchronous BM_CLICK above enters production on_start_scan before the
# worker can publish a new batch. While scanning, no old physical row or
# selected accessible value may remain. A very fast completed scan is allowed.
if(([MetadataIsolationWindowLocator]::Status($window)).StartsWith('Scanning physical metadata')){
  $duringRows=[MetadataIsolationWindowLocator]::ItemCount($window)
  $duringStatus=[MetadataIsolationWindowLocator]::Status($window)
  if($duringStatus.StartsWith('Scanning physical metadata') -and $duringRows -ne 0){
    throw 'Native rescan retained stale physical results while scan is active'
  }
  if($duringStatus.StartsWith('Scanning physical metadata') -and
     [MetadataIsolationWindowLocator]::PhysicalEditEnabled($window)) {
    throw 'Physical Properties remained enabled while replacing audit results'
  }
  if($duringStatus.StartsWith('Scanning physical metadata')){
    $duringDetail=[MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd)
    $afterDetailStatus=[MetadataIsolationWindowLocator]::Status($window)
    if($afterDetailStatus.StartsWith('Scanning physical metadata') -and
       $duringDetail -cne 'No result selected.'){
      throw 'Native rescan retained stale accessible physical target'
    }
  }
}
Assert-CompletedAudit $window
Write-Host 'PRODUCTION_AUDIT_NATIVE_RESCAN=PASS'
[MetadataIsolationWindowLocator]::FailNextLibraryEnumeration($window)
$failureSeen=$false
for($i=0;$i -lt 80;$i++){
  if(([MetadataIsolationWindowLocator]::Status($window)) -eq
     'Media Library enumeration failed; no audit results are available.'){
    $failureSeen=$true;break
  }
  Start-Sleep -Milliseconds 50
}
if(-not $failureSeen){throw 'Native library enumeration exception was not observed'}
if([MetadataIsolationWindowLocator]::ItemCount($window) -ne 0 -or
   [MetadataIsolationWindowLocator]::PhysicalEditEnabled($window)){
  throw 'Library enumeration failure retained stale physical targets'
}
$failedDetail=[MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd)
if($failedDetail -cne 'No result selected.'){
  throw 'Library enumeration failure retained stale accessible selected-result value'
}
# The native ListView exposes non-row MSAA children (header and scrollbars)
# even with zero items. Assert row roles, not total accessible child count.
$failedMsaa=[IsolatedAuditMsaa]::ChildRoleSummary($ownedList)
if($failedMsaa[0] -ne 0 -or $failedMsaa[2] -ne 0 -or
   $failedMsaa[3] -ne 0 -or $failedMsaa[4] -ne 0){
  throw 'Library enumeration failure retained stale native MSAA result rows'
}
Write-Host 'PRODUCTION_AUDIT_LIBRARY_EXCEPTION_TARGET_INVALIDATION=PASS'
# Bind this request to real SDK handles for the disposable physical fixture.
$selectionReport = & $InvokeSelectionProbe $fixture
if ([IO.Path]::GetFullPath($selectionReport) -ne "$fixture.metadata-isolation-probe.txt" -or
    -not (Select-String -LiteralPath $selectionReport -Pattern '^audit_selection_dispatched=true$' -Quiet)) {
  throw 'Original host did not dispatch the audit command for the synthetic selection'
}
Remove-Item -LiteralPath $selectionReport
if((Find-Audit) -ne $window){throw 'Library failure recovery replaced the audit window'}
# Successful launcher exit alone does not establish a bound fixture selection.
$recoveryStatus=[MetadataIsolationWindowLocator]::Status($window)
$safeRecoveryStatus=($recoveryStatus -replace '[\r\n]', ' ')
if($safeRecoveryStatus.Length -gt 240){$safeRecoveryStatus=$safeRecoveryStatus.Substring(0,240)}
Write-Host ('PRODUCTION_AUDIT_RECOVERY_CONTEXT_STATUS=' + $safeRecoveryStatus)
Write-Host ('PRODUCTION_AUDIT_RECOVERY_CONTEXT_ROWS=' + [MetadataIsolationWindowLocator]::ItemCount($window))
Assert-CompletedAudit $window
if([MetadataIsolationWindowLocator]::ItemCount($window) -ne 1){
  throw 'Audit selection did not recover after library enumeration failure'
}
$recoveredMsaa=[IsolatedAuditMsaa]::ChildRoleSummary($ownedList)
if($recoveredMsaa[0] -ne 0 -or $recoveredMsaa[2] -ne 1 -or
   $recoveredMsaa[3] -ne 1 -or $recoveredMsaa[4] -ne 0){
  throw 'Native MSAA result row did not recover after library enumeration failure'
}
Write-Host 'PRODUCTION_AUDIT_LIBRARY_EXCEPTION_RECOVERY_MSAA=PASS'
$previousRows=Assert-AuditUiaRows $window $uiList 1 @('track-01.mp3')
$previousRow=$previousRows[0]
$previousPattern=$previousRow.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
$second = Join-Path ([IO.Path]::GetDirectoryName($fixture)) 'track-02.mp3'
[IO.File]::Copy($fixture, $second, $false)
$secondBeforeMtime=(Get-Item -LiteralPath $second).LastWriteTimeUtc.Ticks
foreach ($candidate in @($second, $fixture)) {
  $report = & $InvokeSelectionProbe $candidate
  if ([IO.Path]::GetFullPath($report) -ne "$candidate.metadata-isolation-probe.txt" -or
      -not (Select-String -LiteralPath $report -Pattern '^audit_selection_dispatched=true$' -Quiet)) {
    throw 'Second-selection audit was not dispatched to the original host'
  }
  Remove-Item -LiteralPath $report
  if ((Find-Audit) -ne $window) { throw 'Selection switch replaced the original audit window' }
  Assert-CompletedAudit $window
  & ./tests/assert_real_audit_keyboard_msaa.ps1 -FoobarPid $FoobarPid -AuditHwnd $window -ListHwnd $ownedList
  [void][MetadataIsolationWindowLocator]::SendMessage($window,0x0028,$detailHwnd,[IntPtr]::new(1))
  # Use the timeout-bounded cross-process EDIT oracle for every selection.
  # GetWindowTextW returns empty for an EDIT in the foobar process.
  $actual = [MetadataIsolationWindowLocator]::ReadEditText($detailHwnd)
  $expectedLeaf = [IO.Path]::GetFileName($candidate)
  $otherLeaf = if ($candidate -eq $fixture) { 'track-02.mp3' } else { 'track-01.mp3' }
  Assert-AuditUiaStale $previousRow $previousPattern
  $replacementRows=Assert-AuditUiaRows $window $uiList 1 @('track-01.mp3','track-02.mp3')
  $previousRow=$replacementRows[0]
  if(-not $previousRow.Current.Name.Contains($expectedLeaf) -or $previousRow.Current.Name.Contains($otherLeaf)){
    throw 'UIA result identity followed a stale index during physical scope replacement'
  }
  Assert-AuditUiaSelection $window $previousRow $expectedLeaf
  $previousPattern=$previousRow.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  if (-not $actual.Contains($expectedLeaf) -or $actual.Contains($otherLeaf) -or
      [MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detailHwnd) -cne $actual) {
    throw "Stale native or MSAA selected value for $expectedLeaf"
  }
  $pattern = $null
  if ($detailElement.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern,[ref]$pattern)) {
    if (-not $pattern.Current.IsReadOnly -or $pattern.Current.Value -cne $actual) {
      throw "Stale UI Automation selected value for $expectedLeaf"
    }
  } else { throw "Missing UI Automation value for $expectedLeaf" }
}
if ((Get-FileHash -LiteralPath $second -Algorithm SHA256).Hash -ne $before) {
  throw 'Selection switch modified second disposable fixture'
}
Write-Host 'PRODUCTION_AUDIT_TWO_FILE_SELECTION_ROUNDTRIP_MSAA=PASS'
Write-Host 'PRODUCTION_AUDIT_UIA_PHYSICAL_SCOPE_REPLACEMENT=PASS'
# Both originals enter the same production audit at once. Sorting must keep
# physical selection attached to its file while invalidating old UIA indices.
$pairReport = & $InvokePairProbe $fixture
if([IO.Path]::GetFullPath($pairReport) -ne "$fixture.metadata-isolation-probe.txt" -or
   -not (Select-String -LiteralPath $pairReport -Pattern '^audit_selection_dispatched=true$' -Quiet)){
  throw 'Original SDK did not dispatch the disposable two-file audit selection'
}
Remove-Item -LiteralPath $pairReport
Assert-CompletedAudit $window 2
$pair=Assert-AuditUiaRows $window $uiList 2 @('track-01.mp3','track-02.mp3')
$target=@($pair | Where-Object { $_.Current.Name.Contains('track-02.mp3') })[0]
Assert-AuditUiaSelection $window $target 'track-02.mp3'
foreach($sort in 1..2){
  $old=$pair[0]
  $oldPattern=$old.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $beforeOrder=@($pair | ForEach-Object {$_.Current.Name})
  [MetadataIsolationWindowLocator]::SortFirstColumn($window)
  Assert-AuditUiaStale $old $oldPattern
  $pair=Assert-AuditUiaRows $window $uiList 2 @('track-01.mp3','track-02.mp3')
  if($pair[0].Current.Name -cne $beforeOrder[1] -or $pair[1].Current.Name -cne $beforeOrder[0]){
    throw 'Native header sort did not reverse the two actual physical UIA rows'
  }
  $target=@($pair | Where-Object { $_.Current.Name.Contains('track-02.mp3') })[0]
  $targetPattern=$target.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  if(-not $targetPattern.Current.IsSelected -or
     -not ([MetadataIsolationWindowLocator]::ReadEditText($detailHwnd)).Contains('track-02.mp3')){
    throw 'Sorting retargeted the selected physical file or its actual detail'
  }
}
Write-Host 'PRODUCTION_AUDIT_UIA_TWO_PHYSICAL_ROWS_SORT_IDENTITY=PASS'
# Force an original native notification to reenter the production sort while
# the real UIA action is still on the stack. The cached index now names a
# different physical file; it must not be used by the interrupted operation.
$baselineNames=@($pair | ForEach-Object {$_.Current.Name})
$baselineFirst=$pair[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
$baselineFirst.Select()
$interruptedSelection=$pair[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
[MetadataIsolationWindowLocator]::ArmActionReentry($window,1)
Assert-AuditUiaInterruptedAction { $interruptedSelection.Select() }
$pair=Assert-AuditUiaRows $window $uiList 2 @('track-01.mp3','track-02.mp3')
if($pair[0].Current.Name -cne $baselineNames[1] -or $pair[1].Current.Name -cne $baselineNames[0] -or
   [MetadataIsolationWindowLocator]::SendMessage($ownedList,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 0 -or
   [MetadataIsolationWindowLocator]::ReadEditText($detailHwnd) -cne 'No result selected.' -or
   [MetadataIsolationWindowLocator]::PhysicalEditEnabled($window)){
  throw 'Interrupted UIA Select retargeted the replacement row after native deselection reentry'
}
Assert-AuditUiaSelection $window $pair[0] ([regex]::Match($pair[0].Current.Name,'track-0[12]\.mp3').Value)
Write-Host 'PRODUCTION_AUDIT_UIA_SELECTION_REENTRY_TARGET_FENCE=PASS'
$baselineNames=@($pair | ForEach-Object {$_.Current.Name})
$selectedLeaf=[regex]::Match($pair[0].Current.Name,'track-0[12]\.mp3').Value
$pair[0].SetFocus()
if(-not $pair[0].Current.HasKeyboardFocus -or
   [MetadataIsolationAuditKeyboard]::FocusedControl($window) -ne $ownedList){
  throw 'Normal original UIA row focus did not reach the native Audit ListView'
}
$interruptedFocus=$pair[1]
[MetadataIsolationWindowLocator]::ArmActionReentry($window,2)
Assert-AuditUiaInterruptedAction { $interruptedFocus.SetFocus() }
$pair=Assert-AuditUiaRows $window $uiList 2 @('track-01.mp3','track-02.mp3')
if($pair[0].Current.Name -cne $baselineNames[1] -or $pair[1].Current.Name -cne $baselineNames[0] -or
   [MetadataIsolationWindowLocator]::SendMessage($ownedList,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
   -not ([MetadataIsolationWindowLocator]::ReadEditText($detailHwnd)).Contains($selectedLeaf)){
  throw 'Interrupted UIA focus changed the selected physical target during native reentry'
}
$recoveredFocus=@($pair | Where-Object {$_.Current.Name.Contains($selectedLeaf)})[0]
$recoveredFocus.SetFocus()
if(-not $recoveredFocus.Current.HasKeyboardFocus){throw 'Fresh UIA focus did not recover after row replacement'}
Assert-AuditUiaSelection $window $recoveredFocus $selectedLeaf
Write-Host 'PRODUCTION_AUDIT_UIA_FOCUS_REENTRY_RECOVERY=PASS'
Assert-AuditUiaDisabledActions $window $uiList $pair
Assert-AuditUiaHiddenActions $window $uiList $pair
Assert-AuditUiaEligibilityReentry $window $uiList $pair
Assert-AuditSelectionIntentReentry $window $uiList $pair $FoobarPid
Assert-AuditFocusPostimage $window $uiList $pair $FoobarPid
Assert-AuditNativeDetailIdentity $window $uiList $pair $FoobarPid
$pair=Assert-AuditRebuildSelectionIdentity $window $uiList $FoobarPid
Assert-AuditNativeInputEligibility $window $uiList $pair $FoobarPid
Assert-AuditUiaSelectionSnapshot $window $uiList $pair $FoobarPid
Assert-AuditUiaRootVisibility $window $uiList $pair $FoobarPid
Assert-AuditPhysicalSelectionIdentity $window $uiList $pair $FoobarPid
Assert-AuditClipboardSnapshot $window $uiList $pair $FoobarPid
Assert-AuditUiaHitTesting $window $uiList $pair
$firstPattern=$pair[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
$otherPattern=$pair[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
$firstPattern.Select()
$otherPattern.AddToSelection()
if([MetadataIsolationWindowLocator]::ReadEditText($detailHwnd) -cne
   '2 results selected. Select one to read its details.'){
  throw 'UIA multi-selection does not match the actual native detail'
}
$container=$firstPattern.Current.SelectionContainer
$containerPattern=$container.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
if(-not $containerPattern.Current.CanSelectMultiple -or $containerPattern.Current.GetSelection().Count -ne 2){
  throw 'Actual UIA Audit container lost one of its two selected physical rows'
}
Write-Host 'PRODUCTION_AUDIT_UIA_MULTISELECTION=PASS'
# Hold client COM proxies through actual native close and reopen. Both the
# element read and the already acquired SelectionItem action must be rejected.
$closedScanToken=Get-AuditScanToken $window
$closedRootSelection=$containerPattern
$detachBefore=[MetadataIsolationWindowLocator]::SendMessage(
  $window,0x8000+0x69,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
if($detachBefore -lt 1 -or $detachBefore -ge 0x10000){
  throw 'Original native provider teardown checkpoint unavailable'
}
$assertClosedRoot={
  $rejected=$false
  try {
    $oldSelection=@($closedRootSelection.Current.GetSelection())
    # UIA may project a disconnected root as an empty default. It must
    # never return retained old children or children from a newly opened HWND.
    $rejected=$oldSelection.Count -eq 0
  } catch {
    $errorValue=$_.Exception
    while($null -ne $errorValue){
      if($errorValue -is [System.Windows.Automation.ElementNotAvailableException] -or
         $errorValue.HResult -eq -2147220991){$rejected=$true;break}
      $errorValue=$errorValue.InnerException
    }
    if(-not $rejected){throw}
  }
  if(-not $rejected){throw 'Retained closed root disclosed an old or reopened physical selection'}
}
$closedRow=$pair[0]
$closedPattern=$firstPattern
$closedIdentity=$closedRow.GetRuntimeId() -join ','
[void][MetadataIsolationWindowLocator]::SendMessage($window,0x0010,[IntPtr]::Zero,[IntPtr]::Zero)
for($i=0;$i -lt 50;$i++){
  if([MetadataIsolationWindowLocator]::FindOwned($FoobarPid,$title) -eq [IntPtr]::Zero){break}
  Start-Sleep -Milliseconds 50
}
if([MetadataIsolationWindowLocator]::FindOwned($FoobarPid,$title) -ne [IntPtr]::Zero){throw 'Native Audit close failed'}
Assert-AuditUiaStale $closedRow $closedPattern
& $assertClosedRoot
$reopenReport = & $InvokeSelectionProbe $fixture
if(-not (Select-String -LiteralPath $reopenReport -Pattern '^audit_selection_dispatched=true$' -Quiet)){
  throw 'Original Audit did not reopen for synthetic selection'
}
Remove-Item -LiteralPath $reopenReport
$window=Find-Audit
Assert-CompletedAudit $window
$uiList=[System.Windows.Automation.AutomationElement]::FromHandle(
  [MetadataIsolationWindowLocator]::GetDlgItem($window,1203))
$reopenedRows=Assert-AuditUiaRows $window $uiList 1 @('track-01.mp3')
if(($reopenedRows[0].GetRuntimeId() -join ',') -ceq $closedIdentity){throw 'Reopened Audit reused a dead result identity'}
Assert-AuditUiaSelection $window $reopenedRows[0] 'track-01.mp3'
Assert-AuditUiaStale $closedRow $closedPattern
& $assertClosedRoot
$detachAfter=[MetadataIsolationWindowLocator]::SendMessage(
  $window,0x8000+0x69,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
$detachPass=[MetadataIsolationWindowLocator]::SendMessage(
  $window,0x8000+0x69,[IntPtr]::new(1),[IntPtr]::Zero).ToInt64()
if($detachAfter -ne $detachBefore+1 -or $detachPass -ne 1 -or
   [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
  throw 'Original native teardown exposed provider data/actions before COM cleanup'
}
Write-Host 'PRODUCTION_AUDIT_UIA_DETACH_BEFORE_COM_CLEANUP=PASS'
Write-Host 'PRODUCTION_AUDIT_UIA_CLOSED_ROOT_REOPEN_SELECTION_REJECTED=PASS'
Write-Host 'PRODUCTION_AUDIT_UIA_TEARDOWN_REOPEN_LIFETIME=PASS'
Assert-AuditScanNotifications $window $uiList $FoobarPid $closedScanToken
. ./tests/assert_real_audit_scroll.ps1
Assert-AuditUiaScrolling $window $uiList $fixture $InvokeManyProbe $InvokeSelectionProbe $FoobarPid
if((Get-FileHash -LiteralPath $second -Algorithm SHA256).Hash -ne $before){throw 'Two-row UIA audit modified second MP3'}
if((Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash -ne $before){
  throw 'Real Audit UIA test modified synthetic MP3'
}
if((Get-Item -LiteralPath $fixture).LastWriteTimeUtc.Ticks -ne $beforeMtime -or
   (Get-Item -LiteralPath $second).LastWriteTimeUtc.Ticks -ne $secondBeforeMtime){
  throw 'Read-only UIA Audit changed a synthetic media timestamp'
}
Write-Host 'PRODUCTION_AUDIT_SYNTHETIC_MEDIA_UNCHANGED=PASS'
