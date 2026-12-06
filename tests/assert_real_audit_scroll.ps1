function Invoke-AuditNativeSelectAll {
  param([IntPtr]$Dialog, [IntPtr]$NativeList, [int]$FoobarPid)
  $before=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x65,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($before -lt 1 -or $before -ge 0x10000){throw 'Original Ctrl+A key-up oracle unavailable'}
  [MetadataIsolationAuditKeyboard]::SelectAll48($Dialog,$NativeList,[uint32]$FoobarPid)
  # A real native A key-up must finish after the entire key-down handler,
  # including any synchronous selection callback. Never retry the action.
  for($attempt=0;$attempt -lt 80;$attempt++){
    $after=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x65,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
    if($after -eq $before+1){return}
    if($after -ne $before){throw 'Unexpected original Ctrl+A completion count'}
    Start-Sleep -Milliseconds 25
  }
  throw 'Real native Ctrl+A did not complete its key-up'
}

function Assert-AuditNativeSelectAll {
  param([IntPtr]$Dialog, $List, [int]$FoobarPid)
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  foreach($mode in @(5,6)){
    $rows=Get-AuditScrollRows $List
    if($rows.Count -ne 48){throw 'Original Ctrl+A fixture must contain all 48 physical files'}
    $rows.Item(0).SetFocus()
    foreach($row in @($selection.Current.GetSelection())){
      $row.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).RemoveFromSelection()
    }
    if([MetadataIsolationWindowLocator]::SendMessage(
        $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 0){
      throw 'Native Ctrl+A reentry fixture did not start with an empty selection'
    }
    $first=$rows.Item(0)
    $firstPattern=$first.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
    $firstId=$first.GetRuntimeId() -join ','
    $expected=if($mode -eq 5){$first.Current.Name}else{$rows.Item(47).Current.Name}
    $lastId=$rows.Item(47).GetRuntimeId() -join ','
    $leaf=[regex]::Match($expected,'track-[0-9]{2}\.mp3').Value
    if([string]::IsNullOrEmpty($leaf)){throw 'Ctrl+A callback fixture lost its physical filename'}
    [MetadataIsolationWindowLocator]::ArmActionReentry($Dialog,$mode)
    Invoke-AuditNativeSelectAll $Dialog $native $FoobarPid
    $after=@($selection.Current.GetSelection())
    if($after.Count -ne 1 -or $after[0].Current.Name -cne $expected -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
       -not ([MetadataIsolationWindowLocator]::ReadEditText($detail)).Contains($leaf) -or
       [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $native){
      throw "Original Ctrl+A continued onto another physical target after callback mode $mode"
    }
    if($mode -eq 5){
      if(($after[0].GetRuntimeId() -join ',') -ceq $firstId){
        throw 'Sort callback did not actually replace the native row generation'
      }
      Assert-AuditUiaStale $first $firstPattern
    } else {
      if(($after[0].GetRuntimeId() -join ',') -cne $lastId -or
         ($first.GetRuntimeId() -join ',') -cne $firstId -or $firstPattern.Current.IsSelected){
        throw 'Same-generation callback replacement lost the intended live physical identity'
      }
    }
    if([MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
       [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
      throw 'Interrupted native Ctrl+A copied data or opened physical Properties'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_CTRL_A_SORT_SELECTION_REENTRY_FENCE=PASS'

  $rows=Get-AuditScrollRows $List
  $rows.Item(0).SetFocus()
  foreach($row in @($selection.Current.GetSelection())){
    $row.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).RemoveFromSelection()
  }
  $ids=@($rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $focusItem=[MetadataIsolationWindowLocator]::SendMessage(
    $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
  foreach($pass in 1..2){
    $snapshots=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x65,[IntPtr]::new(13),[IntPtr]::Zero).ToInt64()
    $editors=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x65,[IntPtr]::new(14),[IntPtr]::Zero).ToInt64()
    if($snapshots -lt 1 -or $editors -lt 1){throw 'Bulk selection publication counters unavailable'}
    if($pass -eq 1){[MetadataIsolationWindowLocator]::ArmActionReentry($Dialog,12)}
    Invoke-AuditNativeSelectAll $Dialog $native $FoobarPid
    $afterSnapshots=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x65,[IntPtr]::new(13),[IntPtr]::Zero).ToInt64()
    $expectedSnapshots=if($pass -eq 1){2}else{0}
    if($afterSnapshots-$snapshots -ne $expectedSnapshots -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x65,[IntPtr]::new(14),[IntPtr]::Zero).ToInt64() -ne $editors -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x65,[IntPtr]::new(15),[IntPtr]::Zero).ToInt64() -ne 1){
      throw 'Native Ctrl+A repeated growing full snapshots or dispatched reentrant copy/Properties'
    }
    $selected=@($selection.Current.GetSelection())
    if($selected.Count -ne 48 -or [MetadataIsolationWindowLocator]::SendMessage(
         $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 48){
      throw 'Eligible native Ctrl+A did not select the complete original 48-file result set'
    }
    for($index=0;$index -lt 48;$index++){
      if(($selected[$index].GetRuntimeId() -join ',') -cne $ids[$index]){
        throw 'Native Ctrl+A changed a physical runtime identity'
      }
    }
    if([MetadataIsolationWindowLocator]::ReadEditText($detail) -cne
         '48 results selected. Select one to read its details.' -or
       [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $native -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusItem -or
       [MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
       [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
      throw 'Complete/repeated native Ctrl+A changed focus, detail, clipboard or physical editor state'
    }
  }
  foreach($row in @($selection.Current.GetSelection())){
    $row.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).RemoveFromSelection()
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_CTRL_A_48_COMPLETE_IDEMPOTENT=PASS'
  Write-Host 'PRODUCTION_AUDIT_NATIVE_CTRL_A_BOUNDED_SNAPSHOTS=PASS'
  Write-Host 'PRODUCTION_AUDIT_NATIVE_CTRL_A_REENTRANT_COMMANDS_REJECTED=PASS'
}

# Original-host continuation, dot-sourced after the Audit native/MSAA/UIA oracles.
function Assert-UnavailableAuditScroll {
  param($Pattern)
  $rejected=$false
  try {$Pattern.ScrollIntoView()}
  catch {
    $failure=$_.Exception
    while($null -ne $failure){
      if($failure -is [System.Windows.Automation.ElementNotAvailableException] -or
         $failure.HResult -eq -2147220991){$rejected=$true;break}
      $failure=$failure.InnerException
    }
    if(-not $rejected){throw}
  }
  if(-not $rejected){throw 'Retained ScrollItem acted on a hidden or replaced Audit result'}
}

function Get-AuditScrollRows {
  param($List)
  return ,($List.FindAll([System.Windows.Automation.TreeScope]::Children,
    [System.Windows.Automation.PropertyCondition]::new(
      [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
      [System.Windows.Automation.ControlType]::ListItem)))
}

function Assert-AuditUiaScrolling {
  param([IntPtr]$Dialog, $List, [string]$Fixture,
    [scriptblock]$InvokeMany, [scriptblock]$InvokeOne, [int]$FoobarPid)
  if($env:GITHUB_ACTIONS -cne 'true' -or -not $env:RUNNER_TEMP){
    throw 'Audit scroll regression requires disposable GitHub Windows runner'
  }
  $root=[IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')+'\'
  $canonical=[IO.Path]::GetFullPath($Fixture)
  if(-not $canonical.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or
     [IO.Path]::GetFileName($canonical) -cne 'track-01.mp3'){
    throw 'Refusing non-disposable Audit scroll fixture'
  }
  $directory=[IO.Path]::GetDirectoryName($canonical)
  $snapshots=@{}
  $created=@()
  for($number=1;$number -le 48;$number++){
    $file=Join-Path $directory ('track-{0:d2}.mp3' -f $number)
    if($number -gt 2){
      [IO.File]::Copy($canonical,$file,$false)
      $created+=,$file
    }
    $snapshots[$file]=@{
      Hash=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
      Ticks=(Get-Item -LiteralPath $file).LastWriteTimeUtc.Ticks
    }
  }
  $report=& $InvokeMany $canonical
  if([IO.Path]::GetFullPath($report) -ne "$canonical.metadata-isolation-probe.txt" -or
     -not (Select-String -LiteralPath $report -Pattern '^audit_selection_dispatched=true$' -Quiet)){
    throw 'Original SDK did not dispatch the 48-file read-only Audit'
  }
  Remove-Item -LiteralPath $report
  Assert-CompletedAudit $Dialog 48
  $nativeList=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $rows=Get-AuditScrollRows $List
  if($rows.Count -ne 48 -or [MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne 48){
    throw 'UIA and native Audit disagree on the actual 48-file result set'
  }
  $names=@{}
  for($i=0;$i -lt $rows.Count;$i++){
    $name=$rows.Item($i).Current.Name
    $match=[regex]::Match($name,'track-(0[1-9]|[1-3][0-9]|4[0-8])\.mp3')
    if(-not $match.Success -or
       $name -notmatch 'INCOMPLETE' -or $name -notmatch 'DATE'){
      throw 'Scrollable UIA row does not describe an original audited physical fixture'
    }
    $leaf=$match.Value
    if($names.ContainsKey($leaf)){throw 'Scrollable Audit duplicates a physical fixture identity'}
    $names[$leaf]=$true
  }
  # The pinned SDK replaces SysListView32 and implements only selected LVM
  # messages. Use the actual Windows scrollbar, not unsupported COUNTPERPAGE
  # or TOPINDEX emulation, as the independent native visibility oracle.
  $beforeScroll=[MetadataIsolationAuditKeyboard]::VerticalScrollState($nativeList)
  if($beforeScroll[2] -le 0 -or $beforeScroll[1]-$beforeScroll[0]+1 -le $beforeScroll[2]){
    throw ('48-file Audit must exceed native viewport; range/page/position='+($beforeScroll -join ','))
  }
  $first=$rows.Item(0)
  $last=$rows.Item(47)
  if(-not $last.Current.IsOffscreen -or -not $last.Current.BoundingRectangle.IsEmpty -and
     $last.Current.BoundingRectangle.Height -gt 0){
    throw 'Last physical Audit result should initially lie outside the native viewport'
  }
  $firstSelection=$first.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $firstSelection.Select()
  $selectedId=$first.GetRuntimeId() -join ','
  $lastId=$last.GetRuntimeId() -join ','
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
  $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
  if($focus -ne $detail){throw 'Native read-only detail did not obtain focus before scrolling'}
  $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
  $scroll=[System.Windows.Automation.ScrollItemPattern]$last.GetCurrentPattern(
    [System.Windows.Automation.ScrollItemPattern]::Pattern)
  $scroll.ScrollIntoView()
  $afterScroll=[MetadataIsolationAuditKeyboard]::VerticalScrollState($nativeList)
  $bounds=$last.Current.BoundingRectangle
  $overlap=[System.Windows.Rect]::Intersect($List.Current.BoundingRectangle,$bounds)
  if($afterScroll[3] -le $beforeScroll[3] -or $last.Current.IsOffscreen -or $bounds.IsEmpty -or $bounds.Height -lt 2 -or
     $overlap.IsEmpty){
    throw 'ScrollItem did not reveal the actual offscreen Audit row in the native ListView'
  }
  $scroll.ScrollIntoView()
  $againScroll=[MetadataIsolationAuditKeyboard]::VerticalScrollState($nativeList)
  if($againScroll[3] -ne $afterScroll[3]){
    throw 'Repeated ScrollItem request moved an already visible physical result'
  }
  Assert-AuditUiaHitTesting $Dialog $List $rows
  $selection=$firstSelection.Current.SelectionContainer.GetCurrentPattern(
    [System.Windows.Automation.SelectionPattern]::Pattern)
  $selected=$selection.Current.GetSelection()
  if($selected.Count -ne 1 -or ($selected[0].GetRuntimeId() -join ',') -cne $selectedId -or
     ($last.GetRuntimeId() -join ',') -cne $lastId -or
     -not $firstSelection.Current.IsSelected -or
     [MetadataIsolationWindowLocator]::SendMessage($nativeList,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
     [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text -or
     [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus){
    throw 'Scrolling changed the physical selection, identity, detail or native keyboard focus'
  }
  $back=$first.GetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern)
  $back.ScrollIntoView()
  if($first.Current.IsOffscreen -or
     [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus -or
     [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text){
    throw 'ScrollItem return navigation changed the selected physical result or focus'
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_OFFSCREEN_SCROLL_PRESERVES_SELECTION_FOCUS=PASS'
  [MetadataIsolationWindowLocator]::SelectFilter($Dialog,6)
  if([MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne 0 -or
     (Get-AuditScrollRows $List).Count -ne 0){throw 'OK filter did not hide all 48 original results'}
  Assert-UnavailableAuditScroll $scroll
  Assert-AuditUiaStale $first $firstSelection
  [MetadataIsolationWindowLocator]::SelectFilter($Dialog,0)
  if([MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne 48 -or
     (Get-AuditScrollRows $List).Count -ne 48){throw 'Physical Audit results did not reappear after filtering'}
  Assert-UnavailableAuditScroll $scroll
  if([MetadataIsolationWindowLocator]::SendMessage($nativeList,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 0 -or
     [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne 'No result selected.' -or
     [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)){
    throw 'Retained ScrollItem resurrected a hidden physical selection'
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_STALE_HIDDEN_SCROLL_REJECTED=PASS'
  Assert-AuditNativeSelectAll $Dialog $List $FoobarPid
  $report=& $InvokeOne $canonical
  if([IO.Path]::GetFullPath($report) -ne "$canonical.metadata-isolation-probe.txt" -or
     -not (Select-String -LiteralPath $report -Pattern '^audit_selection_dispatched=true$' -Quiet)){
    throw 'Original Audit did not restore the single physical fixture scope'
  }
  Remove-Item -LiteralPath $report
  Assert-CompletedAudit $Dialog
  foreach($file in $snapshots.Keys){
    if((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -cne $snapshots[$file].Hash -or
       (Get-Item -LiteralPath $file).LastWriteTimeUtc.Ticks -ne $snapshots[$file].Ticks){
      throw 'Read-only UIA scroll changed a synthetic physical file or modification timestamp'
    }
  }
  foreach($file in $created){Remove-Item -LiteralPath $file}
  Write-Host 'PRODUCTION_AUDIT_UIA_48_FILE_SCROLL_BYTES_MTIME_UNCHANGED=PASS'
}
