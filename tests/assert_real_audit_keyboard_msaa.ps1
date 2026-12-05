#requires -Version 7.2
[CmdletBinding()]
param(
  [Parameter(Mandatory)][int]$FoobarPid,
  [Parameter(Mandatory)][IntPtr]$AuditHwnd,
  [Parameter(Mandatory)][IntPtr]$ListHwnd
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or -not $env:RUNNER_TEMP){
  throw 'Native Audit keyboard/MSAA test can run only in ephemeral Windows CI'
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class MetadataIsolationAuditKeyboard {
  const uint WM_NEXTDLGCTL=0x0028;
  const uint LVM_GETITEMCOUNT=0x1004;
  const uint LVM_GETITEMSTATE=0x102C;
  const int LVIS_FOCUSED=1, LVIS_SELECTED=2;
  const byte VK_HOME=0x24;
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT {
    public int left, top, right, bottom;
  }
  [StructLayout(LayoutKind.Sequential)]
  public struct GUITHREADINFO {
    public uint cbSize, flags;
    public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
    public RECT rcCaret;
  }
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint threadId,ref GUITHREADINFO info);
  [DllImport("user32.dll",EntryPoint="SendMessageTimeoutW",SetLastError=true)]
  static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,IntPtr wp,
    IntPtr lp,uint flags,uint timeout,out IntPtr result);
  [DllImport("user32.dll",EntryPoint="keybd_event")]
  static extern void KeybdEvent(byte key,byte scan,uint flags,IntPtr extraInfo);
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),
    InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleRole {
    [DispId(-5001)] int ChildCount { get; }
    [DispId(-5006)] object this[object child] { get; }
  }
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),
    InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleName {
    [DispId(-5003)] string this[object child] { get; }
  }
  [ComImport, Guid("618736e0-3c3d-11cf-810c-00aa00389b71"),
    InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
  public interface IAccessibleState {
    [DispId(-5007)] object this[object child] { get; }
  }
  [DllImport("oleacc.dll",ExactSpelling=true)]
  static extern int AccessibleObjectFromWindow(IntPtr hwnd,int objId,
    ref Guid iid,[MarshalAs(UnmanagedType.Interface)] out IAccessibleRole value);
  static IntPtr Send(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp) {
    IntPtr result;
    if(SendMessageTimeout(hwnd,msg,wp,lp,2,3500,out result)==IntPtr.Zero)
      throw new InvalidOperationException("Native Audit control timed out");
    return result;
  }
  static void RequireFoobar(IntPtr hwnd,uint pid) {
    if(hwnd==IntPtr.Zero || !IsWindowVisible(hwnd) || !IsWindowEnabled(hwnd))
      throw new InvalidOperationException("Expected real visible/enabled native Audit HWND");
    uint observed;
    if(GetWindowThreadProcessId(hwnd,out observed)==0 || observed!=pid)
      throw new InvalidOperationException("Native Audit owner PID does not match isolated foobar");
  }
  public static IntPtr FocusedControl(IntPtr window) {
    uint pid;
    uint thread=GetWindowThreadProcessId(window,out pid);
    GUITHREADINFO info=new GUITHREADINFO();
    info.cbSize=(uint)Marshal.SizeOf(typeof(GUITHREADINFO));
    if(thread==0 || !GetGUIThreadInfo(thread,ref info))
      throw new InvalidOperationException("Cannot read original Audit GUI focus");
    return info.hwndFocus;
  }
  [StructLayout(LayoutKind.Sequential)]
  struct SCROLLINFO {
    public uint cbSize, fMask;
    public int nMin, nMax;
    public uint nPage;
    public int nPos, nTrackPos;
  }
  [DllImport("user32.dll",SetLastError=true)]
  static extern bool GetScrollInfo(IntPtr hwnd,int bar,ref SCROLLINFO info);
  public static long[] VerticalScrollState(IntPtr window) {
    SCROLLINFO info=new SCROLLINFO();
    info.cbSize=(uint)Marshal.SizeOf(typeof(SCROLLINFO));
    info.fMask=0x17; // SIF_ALL: independent native scrollbar, not LVM emulation.
    if(!GetScrollInfo(window,1,ref info))
      throw new InvalidOperationException("Actual Audit GetScrollInfo failed: "+Marshal.GetLastWin32Error());
    return new long[] { info.nMin,info.nMax,info.nPage,info.nPos };
  }
  [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
  [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr owner);
  [DllImport("user32.dll")] static extern bool CloseClipboard();
  [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint format);
  [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr memory);
  [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr memory);
  [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr memory);
  public static uint ClipboardSequence() { return GetClipboardSequenceNumber(); }
  public static string ClipboardText() {
    bool opened=false;
    for(int attempt=0;attempt<25 && !opened;attempt++) {
      opened=OpenClipboard(IntPtr.Zero);
      if(!opened) Thread.Sleep(20);
    }
    if(!opened) throw new InvalidOperationException("Native clipboard read remained busy");
    try {
      IntPtr memory=GetClipboardData(13); // CF_UNICODETEXT, actual production output.
      ulong bytes=memory==IntPtr.Zero ? 0 : GlobalSize(memory).ToUInt64();
      if(bytes<2 || bytes>1048576 || bytes%2!=0)
        throw new InvalidOperationException("Expected bounded native Audit clipboard text");
      IntPtr value=GlobalLock(memory);
      if(value==IntPtr.Zero) throw new InvalidOperationException("Native clipboard text unavailable");
      try {
        string text=Marshal.PtrToStringUni(value,(int)(bytes/2));
        int end=text.IndexOf('\0');
        if(end<0) throw new InvalidOperationException("Native clipboard text has no terminator");
        return text.Substring(0,end);
      }
      finally { GlobalUnlock(memory); }
    } finally { CloseClipboard(); }
  }
  public static void FocusAndCopyPair(IntPtr audit,IntPtr list,uint expectedPid) {
    RequireFoobar(audit,expectedPid);
    RequireFoobar(list,expectedPid);
    if(Send(list,LVM_GETITEMCOUNT,IntPtr.Zero,IntPtr.Zero).ToInt64()!=2)
      throw new InvalidOperationException("Only the known two-file synthetic Audit is allowed");
    for(int attempt=0;attempt<12 && GetForegroundWindow()!=audit;attempt++) {
      SetForegroundWindow(audit); Thread.Sleep(120);
    }
    if(GetForegroundWindow()!=audit)
      throw new InvalidOperationException("Audit was not foreground before real Ctrl+C");
    Send(audit,WM_NEXTDLGCTL,list,new IntPtr(1));
    if(FocusedControl(audit)!=list)
      throw new InvalidOperationException("Audit list did not own native focus before real Ctrl+C");
    try {
      KeybdEvent(0x11,0,0,IntPtr.Zero); // VK_CONTROL down
      Thread.Sleep(40);
      if(GetForegroundWindow()!=audit || FocusedControl(audit)!=list)
        throw new InvalidOperationException("Audit lost native input before Ctrl+C");
      KeybdEvent(0x43,0,0,IntPtr.Zero);
      Thread.Sleep(40);
    } finally {
      KeybdEvent(0x43,0,2,IntPtr.Zero);
      KeybdEvent(0x11,0,2,IntPtr.Zero);
    }
  }
  public static void SelectAll48(IntPtr audit,IntPtr list,uint expectedPid) {
    RequireFoobar(audit,expectedPid);
    RequireFoobar(list,expectedPid);
    if(Send(list,LVM_GETITEMCOUNT,IntPtr.Zero,IntPtr.Zero).ToInt64()!=48 ||
       GetForegroundWindow()!=audit || FocusedControl(audit)!=list)
      throw new InvalidOperationException("Real Ctrl+A requires the focused 48-file synthetic Audit");
    try {
      KeybdEvent(0x11,0,0,IntPtr.Zero);
      Thread.Sleep(40);
      if(GetForegroundWindow()!=audit || FocusedControl(audit)!=list)
        throw new InvalidOperationException("Audit lost native input before Ctrl+A");
      KeybdEvent(0x41,0,0,IntPtr.Zero);
      Thread.Sleep(40);
    } finally {
      KeybdEvent(0x41,0,2,IntPtr.Zero);
      KeybdEvent(0x11,0,2,IntPtr.Zero);
    }
  }
  public static void FocusAndSelectOne(IntPtr audit,IntPtr list,uint expectedPid) {
    RequireFoobar(audit,expectedPid);
    RequireFoobar(list,expectedPid);
    uint listPid,auditPid;
    uint thread=GetWindowThreadProcessId(list,out listPid);
    GetWindowThreadProcessId(audit,out auditPid);
    if(Send(list,LVM_GETITEMCOUNT,IntPtr.Zero,IntPtr.Zero).ToInt64()!=1)
      throw new InvalidOperationException("Only the one known synthetic audit row is allowed");
    for(int i=0;i<12 && GetForegroundWindow()!=audit;i++){
      SetForegroundWindow(audit);
      Thread.Sleep(120);
    }
    if(GetForegroundWindow()!=audit)
      throw new InvalidOperationException("Cannot prove Audit dialog foreground before keyboard injection");
    // Ask the *native* dialog manager to transfer keyboard focus to the
    // ListView. No direct HWND subclass hooks or fake accessibility results.
    Send(audit,WM_NEXTDLGCTL,list,new IntPtr(1));
    GUITHREADINFO info=new GUITHREADINFO();
    info.cbSize=(uint)Marshal.SizeOf(typeof(GUITHREADINFO));
    if(!GetGUIThreadInfo(thread,ref info) || info.hwndFocus!=list)
      throw new InvalidOperationException("Native Audit ListView did not gain keyboard focus");
    KeybdEvent(VK_HOME,0,0,IntPtr.Zero);
    Thread.Sleep(70);
    KeybdEvent(VK_HOME,0,2,IntPtr.Zero);
    Thread.Sleep(170);
    long nativeState=Send(list,LVM_GETITEMSTATE,IntPtr.Zero,new IntPtr(3)).ToInt64();
    if((nativeState&(LVIS_FOCUSED|LVIS_SELECTED))!=(LVIS_FOCUSED|LVIS_SELECTED))
      throw new InvalidOperationException("Real HOME key did not focus/select synthetic Audit row");
    var iid=new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
    IAccessibleRole acc=null;
    int hr=AccessibleObjectFromWindow(list,-4,ref iid,out acc);
    if(hr!=0 || acc==null)
      throw new InvalidOperationException("Native Audit ListView MSAA object unavailable");
    try {
      int matched=0,selected=0,focused=0;
      IAccessibleName name=(IAccessibleName)acc;
      IAccessibleState state=(IAccessibleState)acc;
      for(int i=1;i<=Math.Min(acc.ChildCount,32);i++){
        object role=acc[i];
        if(role==null || Convert.ToInt32(role)!=34)continue;
        string label=name[i];
        if(label==null || label.IndexOf("Incomplete",StringComparison.OrdinalIgnoreCase)<0)
          throw new InvalidOperationException("Native Audit accessibility row has missing state/name");
        matched++;
        object bits=state[i];
        if(bits==null) throw new InvalidOperationException("MSAA row state unavailable");
        int flags=Convert.ToInt32(bits);
        if((flags&2)!=0)selected++; // STATE_SYSTEM_SELECTED
        if((flags&4)!=0)focused++;  // STATE_SYSTEM_FOCUSED
      }
      if(matched!=1 || selected!=1 || focused!=1)
        throw new InvalidOperationException("MSAA keyboard focus/selection differs from native list: "+
            "row="+matched+" selected="+selected+" focused="+focused);
    } finally { Marshal.ReleaseComObject(acc); }
  }
}
'@
[MetadataIsolationAuditKeyboard]::FocusAndSelectOne($AuditHwnd,$ListHwnd,[uint32]$FoobarPid)
Write-Host 'PRODUCTION_AUDIT_NATIVE_HOME_KEY_ROW_FOCUS_AND_SELECTION=PASS'
Write-Host 'PRODUCTION_AUDIT_MSAA_KEYBOARD_SELECTED_FOCUSED_NAMED_ROW=PASS'
Write-Host 'PRODUCTION_AUDIT_FULL_SCREENREADER_ACCEPTANCE=PENDING_OWNER_TEST'

