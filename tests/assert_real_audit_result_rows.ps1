function Assert-AuditClipboardSnapshot {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Original clipboard fixture editor counter unavailable'
  }
  $report=$null
  foreach($count in @(1,2)){
    $first.Select()
    if($count -eq 2){$other.AddToSelection()}
    $before=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    $sequence=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
    [MetadataIsolationAuditKeyboard]::FocusAndCopyPair($Dialog,$listHwnd,[uint32]$FoobarPid)
    $copied=$false
    for($attempt=0;$attempt -lt 40;$attempt++){
      if([MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $sequence){$copied=$true;break}
      Start-Sleep -Milliseconds 50
    }
    if(-not $copied){throw 'Real native Ctrl+C did not publish an Audit report'}
    $report=[MetadataIsolationAuditKeyboard]::ClipboardText()
    $lines=$report.Split([string[]]@("`r`n"),[StringSplitOptions]::None)
    if($lines.Count -ne $count+2 -or $lines[-1] -cne '' -or
       $lines[0].Split("`t").Count -ne 15 -or -not $lines[0].StartsWith("Status`tFile`tFolder`t")){
      throw 'Native clipboard Audit report is incomplete or has a different column structure'
    }
    for($index=0;$index -lt $count;$index++){
      $cells=$lines[$index+1].Split("`t")
      $leaf=[regex]::Match($Rows[$index].Current.Name,'track-0[12]\.mp3').Value
      if($cells.Count -ne 15 -or $cells[0] -cne 'INCOMPLETE' -or
         [string]::IsNullOrEmpty($leaf) -or $cells[1] -cne $leaf){
        throw 'Native clipboard report contains a missing, duplicate or wrong physical row'
      }
    }
    $selected=@($selection.Current.GetSelection())
    if($selected.Count -ne $count){throw 'Real Ctrl+C changed native/UIA selection cardinality'}
    for($index=0;$index -lt $count;$index++){
      if(($selected[$index].GetRuntimeId() -join ',') -cne $identities[$index]){
        throw 'Real Ctrl+C changed the selected physical identities'
      }
    }
    if([MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $before -or
       [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $listHwnd){
      throw 'Native Ctrl+C changed Audit detail or native list focus'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_CLIPBOARD_REAL_CTRL_C_SINGLE_MULTI=PASS'
  $sequence=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  $rejectCopy={
    # Directly invoke the same production handler to isolate its own guards
    # from native shortcut routing; clipboard bytes/sequence are independent.
    if([MetadataIsolationWindowLocator]::SendMessage(
        $Dialog,0x8000+0x68,[IntPtr]::new(8),[IntPtr]::Zero).ToInt64() -ne 1){
      throw 'Original production copy-handler probe unavailable'
    }
    if([MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $sequence -or
       [MetadataIsolationAuditKeyboard]::ClipboardText() -cne $report){
      throw 'Rejected Audit export cleared or replaced the original complete clipboard report'
    }
  }
  $first.RemoveFromSelection()
  $other.RemoveFromSelection()
  & $rejectCopy
  $first.Select()
  $other.AddToSelection()
  foreach($mode in @(3,7)){
    foreach($index in 0..1){
      try {
        if([MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x8000+0x68,[IntPtr]::new($mode),[IntPtr]::new($index)).ToInt64() -ne 1){
          throw 'Native clipboard model-key fixture unavailable'
        }
        & $rejectCopy
        if([MetadataIsolationWindowLocator]::SendMessage(
            $listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 2){
          throw 'Rejected Audit export changed the actual native selection'
        }
      } finally {
        if([MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x8000+0x68,[IntPtr]::new(4),[IntPtr]::new($index)).ToInt64() -ne 1){
          throw 'Native clipboard model-key fixture could not be restored'
        }
      }
      $recovered=@($selection.Current.GetSelection())
      if($recovered.Count -ne 2 -or
         ($recovered[0].GetRuntimeId() -join ',') -cne $identities[0] -or
         ($recovered[1].GetRuntimeId() -join ',') -cne $identities[1]){
        throw 'Rejected copy lost the original physical result identities'
      }
    }
  }
  Write-Host 'PRODUCTION_AUDIT_CLIPBOARD_INVALID_SELECTION_PRESERVED=PASS'
  foreach($state in @(
      @{Window=$listHwnd;Mode='hide'},@{Window=$Dialog;Mode='hide'},
      @{Window=$listHwnd;Mode='disable'},@{Window=$Dialog;Mode='disable'},
      @{Window=$Dialog;Mode='minimize'})){
    # Keep focus outside a child that will be hidden. Capture the post-state
    # only after the synchronous native detail read, as in the visibility test.
    [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
    try {
      if($state.Mode -eq 'hide'){[void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,0)}
      elseif($state.Mode -eq 'minimize'){[void][MetadataIsolationWindowLocator]::ShowWindow($Dialog,6)}
      else {[void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$false)}
      if(($state.Mode -eq 'hide' -and [MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)) -or
         ($state.Mode -eq 'disable' -and [MetadataIsolationWindowLocator]::IsWindowEnabled($state.Window)) -or
         ($state.Mode -eq 'minimize' -and -not [MetadataIsolationWindowLocator]::IsIconic($Dialog))){
        throw 'Native clipboard eligibility fixture did not enter its required state'
      }
      $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
      $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
      $foreground=[MetadataIsolationWindowLocator]::GetForegroundWindow()
      $focusedItem=[MetadataIsolationWindowLocator]::SendMessage(
        $listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
      & $rejectCopy
      $afterText=[MetadataIsolationWindowLocator]::ReadEditText($detail)
      $focusChanged=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus
      $focusInvalid=$focusChanged
      if($state.Mode -eq 'minimize'){
        # Windows can finish transferring global focus after ShowWindow.
        # Reject any restored/activated Audit input, while independently
        # requiring exact native row focus, selection and clipboard no-op.
        $focusInvalid=-not [MetadataIsolationWindowLocator]::IsIconic($Dialog) -or
          $List.Current.HasKeyboardFocus -or $Rows[0].Current.HasKeyboardFocus -or
          $Rows[1].Current.HasKeyboardFocus -or
          ([MetadataIsolationWindowLocator]::GetForegroundWindow() -eq $Dialog -and $foreground -ne $Dialog)
      }
      $itemChanged=[MetadataIsolationWindowLocator]::SendMessage(
        $listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem
      $selectionChanged=[MetadataIsolationWindowLocator]::SendMessage(
        $listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 2
      $detailChanged=$afterText -cne $text
      if($focusInvalid -or $itemChanged -or $selectionChanged -or $detailChanged){
        throw ("Ineligible copy postimage: mode=" + $state.Mode +
          "; dialog_scope=" + ($state.Window -eq $Dialog) +
          "; focus_invalid=" + $focusInvalid + "; item_changed=" + $itemChanged +
          "; selection_changed=" + $selectionChanged + "; detail_changed=" + $detailChanged)
      }
    } finally {
      if($state.Mode -eq 'hide'){[void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,8)}
      elseif($state.Mode -eq 'minimize'){[void][MetadataIsolationWindowLocator]::ShowWindow($Dialog,9)}
      else {[void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$true)}
    }
  }
  if([MetadataIsolationWindowLocator]::SendMessage(
       $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
     [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Read-only clipboard export dispatched a physical editor'
  }
  Write-Host 'PRODUCTION_AUDIT_CLIPBOARD_INELIGIBLE_NO_EFFECT=PASS'
  $first.Select()
  $Rows[0].SetFocus()
}

function Assert-AuditPhysicalSelectionIdentity {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $button=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1206)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $count=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($count -lt 0 -or $count -ge 0x10000 -or
     [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Physical selection identity fixture has an existing editor or invalid counter'
  }
  $first.Select()
  $other.AddToSelection()
  foreach($changedIndex in 0..1){
    $beforeDetail=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    $beforeFocus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
    try {
      # Both keys remain in range and name real physical subsong-0 targets.
      # Only the binding between displayed row and actual model is wrong.
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(7),[IntPtr]::new($changedIndex)).ToInt64() -ne 1){
        throw 'Original fixture could not retarget a native row to another valid physical model'
      }
      [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x111,[IntPtr]::new(1206),$button)
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count -or
         [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero -or
         [MetadataIsolationWindowLocator]::SendMessage(
           $listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 2 -or
         [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $beforeDetail -or
         [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $beforeFocus){
        throw 'Mismatched valid native row opened a wrong physical target or changed selection/detail/focus'
      }
    } finally {
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(4),[IntPtr]::new($changedIndex)).ToInt64() -ne 1){
        throw 'Original physical model binding could not be restored'
      }
    }
    $recovered=@($selection.Current.GetSelection())
    if($recovered.Count -ne 2 -or
       ($recovered[0].GetRuntimeId() -join ',') -cne $identities[0] -or
       ($recovered[1].GetRuntimeId() -join ',') -cne $identities[1]){
      throw 'Native physical binding restoration lost exact selected row identities'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_PHYSICAL_EDITOR_VALID_MODEL_RETARGET_REJECTED=PASS'

  # Positive complete multi-selection: the actual production command must
  # open a new target-titled native editor and receive both physical handles.
  try {
    if(-not [MetadataIsolationWindowLocator]::PostMessage($Dialog,0x111,[IntPtr]::new(1206),$button)){
      throw 'Complete physical multi-selection command could not be posted'
    }
    $properties=[IntPtr]::Zero
    for($attempt=0;$attempt -lt 60;$attempt++){
      $properties=[MetadataIsolationWindowLocator]::FindProperties($FoobarPid,$false,$true)
      if($properties -ne [IntPtr]::Zero){break}
      Start-Sleep -Milliseconds 100
    }
    if($properties -eq [IntPtr]::Zero){throw 'Real multi-file physical Properties frame did not appear'}
    if([MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count+1 -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x68,[IntPtr]::new(1),[IntPtr]::Zero).ToInt64() -ne 2 -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x68,[IntPtr]::new(2),[IntPtr]::Zero).ToInt64() -ne 0){
      throw 'Actual multi-file editor dispatch did not contain both selected physical subsong-0 targets'
    }
  } finally {
    # Cancel every editor created by this command, never apply changes.
    for($attempt=0;$attempt -lt 40;$attempt++){
      $remaining=[MetadataIsolationWindowLocator]::FindProperties($FoobarPid)
      if($remaining -eq [IntPtr]::Zero){break}
      $cancel=[MetadataIsolationWindowLocator]::GetDlgItem($remaining,2)
      if($cancel -eq [IntPtr]::Zero -or
         -not [MetadataIsolationWindowLocator]::PostMessage($remaining,0x111,[IntPtr]::new(2),$cancel)){
        throw 'Original multi-file Properties Cancel command could not be posted'
      }
      Start-Sleep -Milliseconds 50
    }
  }
  if([MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Original multi-file Properties did not close completely'
  }
  $after=@($selection.Current.GetSelection())
  if($after.Count -ne 2 -or
     ($after[0].GetRuntimeId() -join ',') -cne $identities[0] -or
     ($after[1].GetRuntimeId() -join ',') -cne $identities[1]){
    throw 'Read-only multi-file Properties inspection changed the selected physical identities'
  }
  Write-Host 'PRODUCTION_AUDIT_PHYSICAL_EDITOR_REAL_MULTI_OPEN_CANCEL=PASS'
  $first.Select()
  $Rows[0].SetFocus()
}

function Assert-AuditUiaRootVisibility {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $button=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1206)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Original visibility fixture physical editor counter unavailable'
  }
  foreach($state in @(
      @{Window=$listHwnd;Mode='hide';Offscreen=$true},
      @{Window=$Dialog;Mode='hide';Offscreen=$true},
      @{Window=$Dialog;Mode='minimize';Offscreen=$true},
      @{Window=$listHwnd;Mode='disable';Offscreen=$false},
      @{Window=$Dialog;Mode='disable';Offscreen=$false})){
    [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
    try {
      if($state.Mode -eq 'hide'){
        [void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,0)
        if([MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)){
          throw 'Original root geometry hide fixture remained visible'
        }
      } elseif($state.Mode -eq 'minimize'){
        [void][MetadataIsolationWindowLocator]::ShowWindow($Dialog,6)
        if(-not [MetadataIsolationWindowLocator]::IsIconic($Dialog) -or
           -not [MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)){
          throw 'Original minimized fixture did not retain visible native child styles'
        }
      } else {
        [void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$false)
      }
      # Hiding/minimizing/disabling can legitimately change native focus.
      # Only the subsequent read queries and rejected inputs must be no-ops.
      $beforeSelection=@($selection.Current.GetSelection() | ForEach-Object {$_.GetRuntimeId() -join ','}) -join ';'
      $beforeDetail=[MetadataIsolationWindowLocator]::ReadEditText($detail)
      $beforeFocus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
      $beforeItem=[MetadataIsolationWindowLocator]::SendMessage(
        $listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
      $beforeScroll=[MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ','
      $expected=if($state.Offscreen){3}else{0}
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(6),[IntPtr]::Zero).ToInt64() -ne $expected){
        throw "Production COM root visibility/bounds disagree: $($state.Mode)"
      }
      $bounds=$List.Current.BoundingRectangle
      $nativeRect=[MetadataIsolationWindowLocator]::NativeRectangle($listHwnd)
      $empty=$bounds.Width -le 0 -and $bounds.Height -le 0
      $nativeBounds=$bounds.Left -eq $nativeRect[0] -and $bounds.Top -eq $nativeRect[1] -and
        $bounds.Width -eq $nativeRect[2] -and $bounds.Height -eq $nativeRect[3]
      # The HWND router retains native window bounds even when this provider's
      # fragment/property rectangles are empty. Require the exact native HWND
      # identity/geometry plus offscreen=true; never accept arbitrary bounds.
      if($List.Current.IsOffscreen -ne $state.Offscreen -or
         ($state.Offscreen -and -not ($empty -or $nativeBounds)) -or
         (-not $state.Offscreen -and (-not $nativeBounds -or $empty))){
        throw ("Managed UIA root visibility/bounds disagree: mode=" + $state.Mode +
          "; expected_offscreen=" + $state.Offscreen + "; actual_offscreen=" + $List.Current.IsOffscreen +
          "; width=" + $bounds.Width + "; height=" + $bounds.Height)
      }
      if($state.Offscreen -and
         [MetadataIsolationWindowLocator]::SendMessage(
           $Dialog,0x8000+0x66,[IntPtr]::new($nativeRect[0]),
           [IntPtr]::new($nativeRect[1])).ToInt64() -ne 0){
        throw 'Offscreen root/native geometry exposed an actionable fragment hit'
      }
      foreach($row in $Rows){
        $rect=$row.Current.BoundingRectangle
        if($row.Current.IsOffscreen -ne $state.Offscreen -or
           ($state.Offscreen -and ($rect.Width -gt 0 -or $rect.Height -gt 0)) -or
           (-not $state.Offscreen -and ($rect.Width -le 0 -or $rect.Height -le 0))){
          throw "Original physical row visibility/bounds disagree: $($state.Mode)"
        }
      }
      if($state.Mode -eq 'minimize'){
        # All six actual COM actions must reject before native activation,
        # scrolling, selection or focus; no managed focus router is involved.
        foreach($action in 0..5){
          if([MetadataIsolationWindowLocator]::SendMessage(
              $Dialog,0x8000+0x67,[IntPtr]::new($action),[IntPtr]::new(1)).ToInt64() -ne 1){
            throw "Minimized original Audit accepted COM input: $action"
          }
        }
        foreach($key in @(0x23,0x0d)){
          [void][MetadataIsolationWindowLocator]::SendMessage(
            $listHwnd,0x100,[IntPtr]::new($key),[IntPtr]::new(1))
          [void][MetadataIsolationWindowLocator]::SendMessage(
            $listHwnd,0x101,[IntPtr]::new($key),[IntPtr]::new(1))
        }
        [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x111,[IntPtr]::new(1206),$button)
        if(-not [MetadataIsolationWindowLocator]::IsIconic($Dialog) -or
           $List.Current.HasKeyboardFocus -or $Rows[0].Current.HasKeyboardFocus -or
           $Rows[1].Current.HasKeyboardFocus){
          throw 'Minimized original Audit input activated or advertised focused results'
        }
        Write-Host 'PRODUCTION_AUDIT_MINIMIZED_COM_NATIVE_INPUT_AND_PROPERTIES_REJECTED=PASS'
      }
      $afterSelection=@($selection.Current.GetSelection() | ForEach-Object {$_.GetRuntimeId() -join ','}) -join ';'
      if($afterSelection -cne $beforeSelection -or
         [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $beforeDetail -or
         [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $beforeFocus -or
         [MetadataIsolationWindowLocator]::SendMessage(
           $listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $beforeItem -or
         ([MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ',') -cne $beforeScroll -or
         [MetadataIsolationWindowLocator]::SendMessage(
           $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
         [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
        throw "Original visibility queries/input changed physical selection, detail, focus, scroll or editor: $($state.Mode)"
      }
    } finally {
      if($state.Mode -eq 'hide'){[void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,8)}
      elseif($state.Mode -eq 'minimize'){[void][MetadataIsolationWindowLocator]::ShowWindow($Dialog,9)}
      else {[void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$true)}
    }
    $recovered=$false
    for($attempt=0;$attempt -lt 40;$attempt++){
      $bounds=$List.Current.BoundingRectangle
      if(-not $List.Current.IsOffscreen -and $bounds.Width -gt 0 -and $bounds.Height -gt 0){
        $recovered=$true;break
      }
      Start-Sleep -Milliseconds 25
    }
    if(-not $recovered -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x68,[IntPtr]::new(6),[IntPtr]::Zero).ToInt64() -ne 0){
      throw 'Original root did not recover visible native/UIA geometry'
    }
    foreach($index in 0..1){
      $rect=$Rows[$index].Current.BoundingRectangle
      if(($Rows[$index].GetRuntimeId() -join ',') -cne $identities[$index] -or
         $Rows[$index].Current.IsOffscreen -or $rect.Width -le 0 -or $rect.Height -le 0){
        throw 'Restored original row lost visible geometry or physical identity'
      }
    }
  }
  Write-Host 'PRODUCTION_AUDIT_ROOT_ROW_VISIBILITY_GEOMETRY_RECOVERY=PASS'
}

function Assert-AuditUiaSelectionSnapshot {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Original selection snapshot editor counter unavailable'
  }
  # The same real root must expose exactly empty, one-row and two-row arrays,
  # preserving the original native physical identities in display order.
  foreach($count in @(0,1,2)){
    $first.Select()
    if($count -eq 0){$first.RemoveFromSelection()}
    elseif($count -eq 2){$other.AddToSelection()}
    $actual=@($selection.Current.GetSelection())
    $native=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x68,[IntPtr]::new(5),[IntPtr]::Zero).ToInt64()
    if($native -ne $count -or $actual.Count -ne $count){
      throw 'Original COM/UIA selection snapshot cardinality differs from native selection'
    }
    for($i=0;$i -lt $count;$i++){
      if(($actual[$i].GetRuntimeId() -join ',') -cne $identities[$i]){
        throw 'Original selection snapshot returned a different physical row'
      }
    }
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_SELECTION_SNAPSHOT_EMPTY_SINGLE_MULTI=PASS'

  foreach($corruptIndex in @(0,1)){
    $first.Select()
    $other.AddToSelection()
    $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
    try {
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(3),[IntPtr]::new($corruptIndex)).ToInt64() -ne 1){
        throw 'Original snapshot fixture could not replace native row identity'
      }
      # Actual production COM must return ELEMENTNOTAVAILABLE and a null
      # SAFEARRAY. The managed boundary may map rejection to an empty default,
      # but it must never disclose a partial or mismatched physical selection.
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(5),[IntPtr]::Zero).ToInt64() -ne 0x10001){
        throw 'Production COM exposed an incomplete or mismatched selection snapshot'
      }
      $rejected=$false
      try {
        $invalid=@($selection.Current.GetSelection())
        $rejected=$invalid.Count -eq 0
      } catch {
        $errorValue=$_.Exception
        while($null -ne $errorValue){
          if($errorValue -is [System.Windows.Automation.ElementNotAvailableException] -or
             $errorValue.HResult -eq -2147220991){$rejected=$true;break}
          $errorValue=$errorValue.InnerException
        }
        if(-not $rejected){throw}
      }
      if(-not $rejected){throw 'Managed UIA exposed an invalid physical selection snapshot'}
      if([MetadataIsolationWindowLocator]::SendMessage(
          $listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 2 -or
         [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text -or
         [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus -or
         [MetadataIsolationWindowLocator]::SendMessage(
           $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
         [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
        throw 'Read-only rejected snapshot changed selection, details, focus or editor dispatch'
      }
    } finally {
      if([MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x8000+0x68,[IntPtr]::new(4),[IntPtr]::new($corruptIndex)).ToInt64() -ne 1){
        throw 'Original snapshot fixture could not restore native row identity'
      }
    }
    $recovered=@($selection.Current.GetSelection())
    if($recovered.Count -ne 2 -or
       ($recovered[0].GetRuntimeId() -join ',') -cne $identities[0] -or
       ($recovered[1].GetRuntimeId() -join ',') -cne $identities[1]){
      throw 'Restored native selection did not recover its exact physical identities'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_SELECTION_SNAPSHOT_INVALID_ROW_ATOMIC_RECOVERY=PASS'
  $first.Select()
}

# Dot-sourced by the original real-host Audit test after its independent
# native EDIT/MSAA oracles have been loaded. Never mock UIA or application rows.
function Assert-AuditUiaHitTesting {
  param([IntPtr]$Dialog, $List, $Rows)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  # Keep native focus outside the child that this fixture will hide. Hiding a
  # focused HWND legitimately clears focus before any provider query occurs.
  [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
  if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail){
    throw 'Original Audit hit-test fixture could not focus the native detail'
  }
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $selectedBefore=@($selection.Current.GetSelection() | ForEach-Object {$_.GetRuntimeId() -join ','}) -join ';'
  $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
  $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
  $scroll=[MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ','
  $bounds=$List.Current.BoundingRectangle
  $points=@()
  foreach($row in $Rows){
    $rect=$row.Current.BoundingRectangle
    if($row.Current.IsOffscreen -or $rect.Width -lt 2 -or $rect.Height -lt 2){continue}
    $identity=$row.GetRuntimeId()
    $points+=,[pscustomobject]@{
      X=[int][Math]::Floor($rect.Left+$rect.Width/2)
      Y=[int][Math]::Floor($rect.Top+$rect.Height/2)
      Expected=1+$identity[$identity.Length-1]
    }
  }
  if($points.Count -lt 2){throw 'Original Audit hit test requires multiple actually visible physical rows'}
  foreach($point in $points){
    $actual=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x66,
      [IntPtr]::new($point.X),[IntPtr]::new($point.Y)).ToInt64()
    if($actual -ne $point.Expected){throw "Original fragment hit resolved a different physical row: expected=$($point.Expected), actual=$actual"}
  }
  # The native border/header belongs to the container, never a physical row.
  $containerHit=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x66,
      [IntPtr]::new([int]$bounds.Left+1),[IntPtr]::new([int]$bounds.Top+1)).ToInt64()
  if($containerHit -ne 0x10000){
    throw "Original Audit container border/header did not resolve as root: actual=$containerHit"
  }
  # Directly query the original fragment: global AutomationElement.FromPoint
  # routes outside HWNDs elsewhere and cannot detect an overreaching provider.
  foreach($point in @(
      [pscustomobject]@{X=[int]$bounds.Left-1;Y=$points[0].Y},
      [pscustomobject]@{X=[int]$bounds.Right;Y=$points[0].Y},
      [pscustomobject]@{X=$points[0].X;Y=[int]$bounds.Top-1},
      [pscustomobject]@{X=$points[0].X;Y=[int]$bounds.Bottom})){
    if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x66,
        [IntPtr]::new($point.X),[IntPtr]::new($point.Y)).ToInt64() -ne 0){
      throw 'Original fragment exposed a result or root outside its native bounds'
    }
  }
  try {
    [void][MetadataIsolationWindowLocator]::ShowWindow($listHwnd,0)
    if([MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)){throw 'Original Audit list did not hide'}
    if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x66,
        [IntPtr]::new($points[0].X),[IntPtr]::new($points[0].Y)).ToInt64() -ne 0){
      throw 'Hidden original Audit fragment disclosed a physical hit target'
    }
    foreach($row in $Rows){
      $hidden=$row.Current.BoundingRectangle
      if(-not $row.Current.IsOffscreen -or $hidden.Width -gt 0 -or $hidden.Height -gt 0){
        throw 'Hidden original result still exposes visible UIA geometry'
      }
    }
  } finally {
    [void][MetadataIsolationWindowLocator]::ShowWindow($listHwnd,8) # SW_SHOWNA
  }
  foreach($point in $points){
    if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x66,
        [IntPtr]::new($point.X),[IntPtr]::new($point.Y)).ToInt64() -ne $point.Expected){
      throw 'Re-shown original fragment lost its physical hit identity'
    }
  }
  $selectedAfter=@($selection.Current.GetSelection() | ForEach-Object {$_.GetRuntimeId() -join ','}) -join ';'
  if($selectedAfter -cne $selectedBefore -or
     [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text -or
     [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus -or
     ([MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ',') -cne $scroll){
    throw 'Original fragment hit/visibility queries changed selection, detail, focus or scroll'
  }
  Write-Host ('PRODUCTION_AUDIT_UIA_VISIBLE_HIT_IDENTITY_'+$Rows.Count+'=PASS')
}

function Assert-AuditUiaDisabledActions {
  param([IntPtr]$Dialog, $List, $Rows)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $scroll=$Rows[1].GetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $leaf=[regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value
  foreach($disabledWindow in @($listHwnd,$Dialog)){
    $first.Select()
    $Rows[0].SetFocus()
    $nativeDetail=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    try {
      [void][MetadataIsolationWindowLocator]::EnableWindow($disabledWindow,$false)
      if([MetadataIsolationWindowLocator]::IsWindowEnabled($disabledWindow)){
        throw 'Original native Audit window did not enter the disabled state'
      }
      # Disabling the dialog must leave the child's own enabled style intact;
      # otherwise this would only retest the direct-control guard.
      if($disabledWindow -eq $Dialog -and
         -not [MetadataIsolationWindowLocator]::IsWindowEnabled($listHwnd)){
        throw 'Ancestor-disable fixture unexpectedly disabled the child itself'
      }
      if($List.Current.IsEnabled -or $Rows[0].Current.IsEnabled -or $Rows[1].Current.IsEnabled){
        throw 'UIA Audit results advertise enabled input through a disabled native ancestor'
      }
      $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
      $focusedItem=[MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
      $scrollState=[MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ','
      $containerFocus={ $List.SetFocus() }
      foreach($action in @(
          { $other.Select() }, { $other.AddToSelection() }, { $first.RemoveFromSelection() },
          { $Rows[1].SetFocus() }, $containerFocus, { $scroll.ScrollIntoView() })){
        $rejected=$false
        try {& $action}
        catch {
          $failure=$_.Exception
          while($null -ne $failure){
            if($failure -is [System.Windows.Automation.ElementNotEnabledException]){$rejected=$true;break}
            $failure=$failure.InnerException
          }
          if(-not $rejected){throw}
        }
        # UIA's HWND-root SetFocus can acknowledge a disabled native HWND
        # without calling the fragment provider. Its independent native oracle
        # below must still prove no effect. Virtual row/pattern calls must throw.
        if(-not $rejected -and -not [object]::ReferenceEquals($action,$containerFocus)){
          throw "Disabled original Audit action did not reject: $($action.ToString().Trim())"
        }
        if(-not $first.Current.IsSelected -or $other.Current.IsSelected -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
           [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $nativeDetail -or
           [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem -or
           ([MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ',') -cne $scrollState){
          throw 'Rejected disabled UIA action changed native physical selection, detail, focus or scroll'
        }
      }
    } finally {
      [void][MetadataIsolationWindowLocator]::EnableWindow($disabledWindow,$true)
    }
    if(-not $List.Current.IsEnabled -or -not $Rows[0].Current.IsEnabled -or
       -not $Rows[1].Current.IsEnabled -or
       ($Rows[0].GetRuntimeId() -join ',') -cne $identities[0] -or
       ($Rows[1].GetRuntimeId() -join ',') -cne $identities[1]){
      throw 'Native Audit enable recovery lost the original UIA result identities'
    }
    $List.SetFocus()
    if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $listHwnd){
      throw 'Re-enabled UIA container focus did not reach the actual native Audit list'
    }
    $Rows[1].SetFocus()
    if(-not $Rows[1].Current.HasKeyboardFocus){throw 'Re-enabled original row focus failed'}
    $scroll.ScrollIntoView()
    Assert-AuditUiaSelection $Dialog $Rows[0] $leaf
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_DISABLED_ANCESTOR_ACTIONS_RECOVERY=PASS'
}

function Assert-AuditUiaInactiveAction {
  param([scriptblock]$Action, [string]$State, [bool]$AllowRootAcknowledgement=$false)
  $rejected=$false
  try {& $Action}
  catch {
    $failure=$_.Exception
    while($null -ne $failure){
      if(($State -eq 'Hidden' -and
          ($failure -is [InvalidOperationException] -or $failure.HResult -eq -2146233079)) -or
         ($State -eq 'Disabled' -and
          $failure -is [System.Windows.Automation.ElementNotEnabledException])){
        $rejected=$true;break
      }
      $failure=$failure.InnerException
    }
    if(-not $rejected){throw}
  }
  # UIA may route an HWND-root SetFocus through its native proxy. No effect is
  # allowed in that case; virtual row/pattern requests must explicitly reject.
  if(-not $rejected -and -not $AllowRootAcknowledgement){
    throw "$State original Audit action did not reject: $($Action.ToString().Trim())"
  }
}

function Test-AuditUiaNativeFocusAgreement {
  param([IntPtr]$Dialog, $List, $Rows)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $listHwnd -or
     [MetadataIsolationWindowLocator]::GetForegroundWindow() -ne $Dialog){return $false}
  $focused=[MetadataIsolationWindowLocator]::SendMessage(
    $listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)).ToInt64() -band 0xffffffffL
  if($focused -ge 0x80000000L){$focused-=0x100000000L}
  if($focused -lt -1 -or $focused -ge $Rows.Count){return $false}
  if($List.Current.HasKeyboardFocus -ne ($focused -eq -1)){return $false}
  for($index=0;$index -lt $Rows.Count;$index++){
    if($Rows[$index].Current.HasKeyboardFocus -ne ($index -eq $focused)){return $false}
  }
  return $true
}

function Assert-AuditUiaHiddenActions {
  param([IntPtr]$Dialog, $List, $Rows)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $scroll=$Rows[1].GetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $leaf=[regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value
  foreach($hiddenWindow in @($listHwnd,$Dialog)){
    $first.Select()
    [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
    $nativeDetail=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    if($hiddenWindow -eq $Dialog){
      # Keep the active focus outside the entire top-level window to be
      # hidden, just as the child-list case keeps it in the visible detail.
      $owner=[MetadataIsolationWindowLocator]::GetWindow($Dialog,4) # GW_OWNER
      if($owner -eq [IntPtr]::Zero -or
         -not [MetadataIsolationWindowLocator]::IsWindowVisible($owner)){
        throw 'Hidden-dialog fixture has no visible original foobar owner'
      }
      [void][MetadataIsolationWindowLocator]::SetForegroundWindow($owner)
      for($attempt=0;$attempt -lt 40;$attempt++){
        $ownerFocus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
        if($ownerFocus -ne [IntPtr]::Zero -and $ownerFocus -ne $Dialog -and
           -not [MetadataIsolationWindowLocator]::IsChild($Dialog,$ownerFocus) -and
           [MetadataIsolationWindowLocator]::IsWindowVisible($ownerFocus)){break}
        Start-Sleep -Milliseconds 25
      }
      if($ownerFocus -eq [IntPtr]::Zero -or $ownerFocus -eq $Dialog -or
         [MetadataIsolationWindowLocator]::IsChild($Dialog,$ownerFocus) -or
         -not [MetadataIsolationWindowLocator]::IsWindowVisible($ownerFocus)){
        throw 'Original foobar owner did not obtain focus outside the hidden-dialog fixture'
      }
    }
    try {
      [void][MetadataIsolationWindowLocator]::ShowWindow($hiddenWindow,0)
      if([MetadataIsolationWindowLocator]::IsWindowVisible($hiddenWindow) -or
         [MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)){
        throw 'Original Audit input target did not become effectively hidden'
      }
      # Hiding does not disable or invalidate the native HWND/result identity.
      if(-not $List.Current.IsEnabled -or -not $Rows[0].Current.IsEnabled -or
         -not $Rows[0].Current.IsOffscreen -or -not $Rows[1].Current.IsOffscreen){
        throw 'Hidden Audit fixture lost enabled state or still exposes onscreen rows'
      }
      # Cross-process SW_HIDE can return before the GUI thread processes
      # top-level deactivation. A still-focused hidden detail is a transient
      # fixture state, not the baseline of any rejected UIA operation.
      if($hiddenWindow -eq $Dialog){
        for($attempt=0;$attempt -lt 40;$attempt++){
          $settledFocus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
          if($settledFocus -eq [IntPtr]::Zero -or
             [MetadataIsolationWindowLocator]::IsWindowVisible($settledFocus)){break}
          Start-Sleep -Milliseconds 25
        }
        if($settledFocus -ne [IntPtr]::Zero -and
           -not [MetadataIsolationWindowLocator]::IsWindowVisible($settledFocus)){
          throw 'Hidden Audit dialog did not finish native focus deactivation'
        }
      }
      $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
      $focusedItem=[MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
      $scrollState=[MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ','
      $editEnabled=[MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)
      # Direct COM calls on the actual live production providers must
      # preserve every native field, including external owner keyboard focus.
      foreach($direct in @(
          @{Action=0;Row=0},@{Action=1;Row=1},@{Action=2;Row=1},
          @{Action=3;Row=0},@{Action=4;Row=1},@{Action=5;Row=1})){
        if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x67,
            [IntPtr]::new($direct.Action),[IntPtr]::new($direct.Row)).ToInt64() -ne 1){
          throw 'Hidden original COM provider action did not return UIA_E_INVALIDOPERATION'
        }
        if([MetadataIsolationWindowLocator]::IsWindowVisible($hiddenWindow) -or
           -not $first.Current.IsSelected -or $other.Current.IsSelected -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
           [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $nativeDetail -or
           [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog) -ne $editEnabled -or
           [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $focus -or
           $List.Current.HasKeyboardFocus -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem -or
           ([MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ',') -cne $scrollState){
          throw 'Rejected hidden production COM action changed a native postimage'
        }
      }
      $containerFocus={ $List.SetFocus() }
      foreach($action in @(
          { $other.Select() }, { $other.AddToSelection() }, { $first.RemoveFromSelection() },
          { $Rows[1].SetFocus() }, $containerFocus, { $scroll.ScrollIntoView() })){
        Assert-AuditUiaInactiveAction $action 'Hidden' ([object]::ReferenceEquals($action,$containerFocus))
        $changes=@()
        if([MetadataIsolationWindowLocator]::IsWindowVisible($hiddenWindow)){$changes+='visibility'}
        if(-not $first.Current.IsSelected -or $other.Current.IsSelected){$changes+='selected identity'}
        if([MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1){$changes+='selected count'}
        if([MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $nativeDetail){$changes+='detail'}
        if([MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog) -ne $editEnabled){$changes+='Properties eligibility'}
        $actualFocus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
        if($hiddenWindow -eq $Dialog){
          # The external UIA HWND router may clear its foreground focus before
          # COM dispatch. It must never give focus to this hidden dialog/tree.
          # The direct COM matrix above separately enforces exact focus no-op.
          if($actualFocus -eq $Dialog -or
             [MetadataIsolationWindowLocator]::IsChild($Dialog,$actualFocus)){
            $changes+='hidden keyboard focus'
          }
        } elseif($actualFocus -ne $focus){$changes+='keyboard focus'}
        if($List.Current.HasKeyboardFocus){$changes+='UIA root focus'}
        if([MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem){$changes+='focused row'}
        if(([MetadataIsolationAuditKeyboard]::VerticalScrollState($listHwnd) -join ',') -cne $scrollState){$changes+='scroll'}
        if($changes.Count){
          $scope=if($hiddenWindow -eq $Dialog){'dialog'}else{'list'}
          throw "Hidden native invariants changed: scope=$scope; action=$($action.ToString().Trim()); fields=$($changes -join ', '); expected_focus=$focus; actual_focus=$([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)); list=$listHwnd; detail=$detail"
        }
      }
    } finally {
      [void][MetadataIsolationWindowLocator]::ShowWindow($hiddenWindow,8) # SW_SHOWNA
    }
    if(-not [MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd) -or
       ($Rows[0].GetRuntimeId() -join ',') -cne $identities[0] -or
       ($Rows[1].GetRuntimeId() -join ',') -cne $identities[1]){
      throw 'Native Audit show recovery lost the original UIA result identities'
    }
    if($List.Current.HasKeyboardFocus){
      throw 'Re-shown Audit root retained a transient hidden focus identity'
    }
    $callsBefore=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x67,[IntPtr]::new(6),[IntPtr]::Zero).ToInt64()
    $focusError=$null
    try {$List.SetFocus()} catch {$focusError=$_}
    # UIA/native activation notifications can complete after the single call.
    # Require the exact native focus index and all UIA root/row focus flags to
    # converge; never repeat the action or accept a different target.
    $focusReady=$false
    if($null -eq $focusError){
      for($attempt=0;$attempt -lt 40;$attempt++){
        $focusReady=Test-AuditUiaNativeFocusAgreement $Dialog $List $Rows
        if($focusReady){break}
        Start-Sleep -Milliseconds 25
      }
    }
    if($null -ne $focusError -or -not $focusReady){
      $callsAfter=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x67,[IntPtr]::new(6),[IntPtr]::Zero).ToInt64()
      $actual=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
      $foreground=[MetadataIsolationWindowLocator]::GetForegroundWindow()
      # Diagnose, never waive, a managed positive failure with the very same
      # actual production root method called through the restricted GUI probe.
      $direct=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x67,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
      $scope=if($hiddenWindow -eq $Dialog){'dialog'}else{'list'}
      throw "Re-shown Audit focus failed: scope=$scope; actual=$actual; foreground=$foreground; expected_list=$listHwnd; expected_dialog=$Dialog; provider_calls=$callsBefore/$callsAfter; direct_result=$direct; direct_focus=$([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)); direct_foreground=$([MetadataIsolationWindowLocator]::GetForegroundWindow()); error=$focusError"
    }
    $Rows[1].SetFocus()
    if(-not $Rows[1].Current.HasKeyboardFocus){throw 'Re-shown Audit row focus failed'}
    $scroll.ScrollIntoView()
    Assert-AuditUiaSelection $Dialog $Rows[0] $leaf
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_HIDDEN_ANCESTOR_ACTIONS_RECOVERY=PASS'
}

function Assert-AuditUiaEligibilityReentry {
  param([IntPtr]$Dialog, $List, $Rows)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $leaf=[regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value
  foreach($mode in @(3,4)){
    foreach($route in @('COM','UIA')){
      $first.Select()
      [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
      if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail){
        throw 'Original eligibility reentry fixture could not focus read-only detail'
      }
      try {
        [MetadataIsolationWindowLocator]::ArmActionReentry($Dialog,$mode)
        $state=if($mode -eq 3){'Hidden'}else{'Disabled'}
        if($route -eq 'COM'){
          $expected=if($mode -eq 3){1}else{2}
          $actual=[MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x8000+0x67,[IntPtr]::new(1),[IntPtr]::new(1)).ToInt64()
          if($actual -ne $expected){throw "Original COM eligibility reentry returned $actual instead of $expected"}
        } else {
          Assert-AuditUiaInactiveAction { $other.Select() } $state
        }
        if(($mode -eq 3 -and [MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)) -or
           ($mode -eq 4 -and [MetadataIsolationWindowLocator]::IsWindowEnabled($listHwnd))){
          throw 'Original notification did not change Audit input eligibility'
        }
        # The valid clear precedes the callback. Neither route may continue
        # onto the second physical target or retain its actionable metadata.
        $changes=@()
        $firstSelected=$first.Current.IsSelected
        $otherSelected=$other.Current.IsSelected
        if($firstSelected -or $otherSelected){$changes+='selected identity'}
        $selected=[MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
        if($selected -ne 0){$changes+='selected count'}
        $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
        if($text -cne 'No result selected.'){$changes+='detail'}
        $editEnabled=[MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)
        if($editEnabled){$changes+='Properties eligibility'}
        $focus=[MetadataIsolationAuditKeyboard]::FocusedControl($Dialog)
        if($route -eq 'COM'){
          if($focus -ne $detail){$changes+='COM keyboard focus'}
        } else {
          # The outer UIA HWND router may change foreground/focus before COM
          # dispatch. It may not capture native input in an actually hidden
          # result tree, nor advertise focus on disabled/hidden UIA results.
          if($mode -eq 3 -and ($focus -eq $listHwnd -or
             [MetadataIsolationWindowLocator]::IsChild($listHwnd,$focus))){
            $changes+='hidden native input focus'
          }
          if($List.Current.HasKeyboardFocus -or $Rows[0].Current.HasKeyboardFocus -or
             $Rows[1].Current.HasKeyboardFocus){$changes+='ineligible UIA focus'}
        }
        if($changes.Count){
          throw "Original eligibility reentry postimage failed: mode=$mode; route=$route; fields=$($changes -join ', '); first=$firstSelected; other=$otherSelected; selected=$selected; edit=$editEnabled; focus=$focus; list=$listHwnd; dialog=$Dialog; expected_detail=$detail; text=$text"
        }
      } finally {
        [void][MetadataIsolationWindowLocator]::ShowWindow($listHwnd,8)
        [void][MetadataIsolationWindowLocator]::EnableWindow($listHwnd,$true)
      }
      if(($Rows[0].GetRuntimeId() -join ',') -cne $identities[0] -or
         ($Rows[1].GetRuntimeId() -join ',') -cne $identities[1]){
        throw 'Input eligibility reentry unexpectedly replaced physical result identities'
      }
      Assert-AuditUiaSelection $Dialog $Rows[0] $leaf
      Write-Host ("PRODUCTION_AUDIT_UIA_ELIGIBILITY_REENTRY_"+$mode+"_"+$route+"=PASS")
    }
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_ELIGIBILITY_REENTRY_RECOVERY=PASS'
}

function Assert-AuditNativeInputEligibility {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $listHwnd=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $button=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1206)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $identities=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $count=[MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($count -lt 0 -or $count -ge 0x10000 -or
     [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Original physical-editor fixture has a stale counter or existing Properties window'
  }
  foreach($state in @(
      @{Window=$listHwnd;Hide=$true},@{Window=$Dialog;Hide=$true},
      @{Window=$listHwnd;Hide=$false},@{Window=$Dialog;Hide=$false})){
    $first.Select()
    [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x0028,$detail,[IntPtr]::new(1))
    $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    $focusedItem=[MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
    try {
      if($state.Hide){
        [void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,0)
        if([MetadataIsolationWindowLocator]::IsWindowVisible($listHwnd)){
          throw 'Native input fixture did not become effectively hidden'
        }
      } else {
        [void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$false)
        if($List.Current.IsEnabled){throw 'Native input fixture did not become effectively disabled'}
      }
      # Actual native HWND input, not a call to the UIA action guard. END must
      # not select the other physical source, and Enter must not open an editor.
      foreach($message in @(
          @{Id=0x100;Key=0x23},@{Id=0x101;Key=0x23},
          @{Id=0x104;Key=0x23},@{Id=0x105;Key=0x23},
          @{Id=0x102;Key=0x20},@{Id=0x106;Key=0x20},
          @{Id=0x100;Key=0x0d},@{Id=0x101;Key=0x0d})){
        [void][MetadataIsolationWindowLocator]::SendMessage($listHwnd,
          [uint32]$message.Id,[IntPtr]::new($message.Key),[IntPtr]::new(1))
        if(-not $first.Current.IsSelected -or $other.Current.IsSelected -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
           [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text -or
           [MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem -or
           [MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count -or
           [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
          throw 'Ineligible native key input changed a physical target, details, focus item or editor dispatch'
        }
      }
      # Exercise the shared production command as well, bypassing native
      # button/input delivery. UI eligibility must still protect Properties.
      [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x111,[IntPtr]::new(1206),$button)
      if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count -or
         [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
        throw 'Ineligible physical Properties command reached the real editor'
      }
    } finally {
      if($state.Hide){[void][MetadataIsolationWindowLocator]::ShowWindow($state.Window,8)}
      else {[void][MetadataIsolationWindowLocator]::EnableWindow($state.Window,$true)}
    }
    if(($Rows[0].GetRuntimeId() -join ',') -cne $identities[0] -or
       ($Rows[1].GetRuntimeId() -join ',') -cne $identities[1]){
      throw 'Native input eligibility unexpectedly replaced physical result identities'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_INELIGIBLE_KEYS_AND_PROPERTIES=PASS'

  # A mixed valid/invalid selected native model key must abort the whole
  # command, rather than silently opening Properties for the surviving subset.
  $first.Select()
  $other.AddToSelection()
  try {
    if([MetadataIsolationWindowLocator]::SendMessage(
        $Dialog,0x8000+0x68,[IntPtr]::new(3),[IntPtr]::Zero).ToInt64() -ne 1){
      throw 'Original invalid-row fixture could not replace the native model key'
    }
    [void][MetadataIsolationWindowLocator]::SendMessage($Dialog,0x111,[IntPtr]::new(1206),$button)
    if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count -or
       [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
      throw 'Partially valid physical selection opened a subset in Properties'
    }
  } finally {
    if([MetadataIsolationWindowLocator]::SendMessage(
        $Dialog,0x8000+0x68,[IntPtr]::new(4),[IntPtr]::Zero).ToInt64() -ne 1){
      throw 'Original invalid-row fixture could not restore the native model key'
    }
  }
  Write-Host 'PRODUCTION_AUDIT_PHYSICAL_EDITOR_INVALID_SELECTION_ATOMIC=PASS'

  # Positive native keyboard recovery uses the same original control handler.
  $first.Select()
  $Rows[0].SetFocus()
  [void][MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x100,[IntPtr]::new(0x23),[IntPtr]::new(1))
  [void][MetadataIsolationWindowLocator]::SendMessage($listHwnd,0x101,[IntPtr]::new(0x23),[IntPtr]::new(1))
  $leaf=[regex]::Match($Rows[1].Current.Name,'track-0[12]\.mp3').Value
  if($first.Current.IsSelected -or -not $other.Current.IsSelected -or
     -not ([MetadataIsolationWindowLocator]::ReadEditText($detail)).Contains($leaf)){
    throw 'Eligible native END input did not recover physical selection and detail'
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_END_RECOVERY=PASS'

  # Real foobar Properties, with one actual physical subsong-0 target. Close
  # without editing; the enclosing original host byte/mtime oracles still apply.
  $properties=[IntPtr]::Zero
  try {
    if(-not [MetadataIsolationWindowLocator]::PostMessage($Dialog,0x111,[IntPtr]::new(1206),$button)){
      throw 'Visible physical Properties command could not be posted'
    }
    for($attempt=0;$attempt -lt 60;$attempt++){
      $properties=[MetadataIsolationWindowLocator]::FindProperties($FoobarPid,$true)
      if($properties -ne [IntPtr]::Zero){break}
      Start-Sleep -Milliseconds 100
    }
    if($properties -eq [IntPtr]::Zero){throw 'Real physical Properties window did not appear'}
    if([MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count+1 -or
       [MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::new(1),[IntPtr]::Zero).ToInt64() -ne 1 -or
       [MetadataIsolationWindowLocator]::SendMessage($Dialog,0x8000+0x68,[IntPtr]::new(2),[IntPtr]::Zero).ToInt64() -ne 0){
      throw 'Actual Properties dispatch did not contain exactly the chosen physical target'
    }
  } finally {
    # The original host exposes a target-titled frame and a generic Properties
    # dialog; cancelling the frame alone leaves the second native dialog open.
    # Baseline was empty. Cancel every new process-owned native editor, never
    # OK/Apply, and require the complete original Properties UI to disappear.
    for($attempt=0;$attempt -lt 40;$attempt++){
      $remaining=[MetadataIsolationWindowLocator]::FindProperties($FoobarPid)
      if($remaining -eq [IntPtr]::Zero){break}
      $cancel=[MetadataIsolationWindowLocator]::GetDlgItem($remaining,2)
      if($cancel -eq [IntPtr]::Zero -or
         -not [MetadataIsolationWindowLocator]::PostMessage($remaining,0x111,[IntPtr]::new(2),$cancel)){
        throw 'Original physical Properties Cancel command could not be posted'
      }
      Start-Sleep -Milliseconds 50
    }
  }
  if([MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Read-only Properties inspection did not close cleanly'
  }
  Write-Host 'PRODUCTION_AUDIT_PHYSICAL_EDITOR_REAL_OPEN_CLOSE=PASS'
  $first.Select()
  $Rows[0].SetFocus()
}

function Assert-AuditUiaInterruptedAction {
  param([scriptblock]$Action)
  $rejected=$false
  try {& $Action}
  catch {
    $failure=$_.Exception
    while($null -ne $failure){
      if($failure -is [System.Windows.Automation.ElementNotAvailableException] -or
         $failure.HResult -eq -2147220991){$rejected=$true;break}
      $failure=$failure.InnerException
    }
    if(-not $rejected){throw}
  }
  if(-not $rejected){throw 'UIA action reported success after synchronous result identity replacement'}
}

function Assert-AuditUiaRows {
  param([IntPtr]$Dialog, $List, [int]$Expected, [string[]]$Leaves)
  $found=$List.FindAll([System.Windows.Automation.TreeScope]::Children,
    [System.Windows.Automation.OrCondition]::new(
      [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::ListItem),
      [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::DataItem)))
  if($found.Count -ne $Expected -or
     [MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne $Expected){
    throw "Actual UIA/native Audit row count differs: expected $Expected, UIA $($found.Count)"
  }
  $rows=@()
  $identities=@{}
  $seenLeaves=@{}
  for($i=0;$i -lt $found.Count;$i++){
    $row=$found.Item($i)
    $name=$row.Current.Name
    $leaf=@($Leaves | Where-Object { $name.Contains($_) })
    if($leaf.Count -ne 1 -or $name -notmatch 'INCOMPLETE' -or $name -notmatch 'DATE'){
      throw 'UIA result name does not identify exactly one original physical fixture and its actual assessment'
    }
    if($seenLeaves.ContainsKey($leaf[0])){throw 'UIA exposes duplicate physical fixture rows'}
    $seenLeaves[$leaf[0]]=$true
    $identity=($row.GetRuntimeId() -join ',')
    if(-not $identity -or $identities.ContainsKey($identity)){throw 'UIA Audit runtime identity collision'}
    $identities[$identity]=$true
    $bounds=$row.Current.BoundingRectangle
    if($row.Current.IsOffscreen -or $bounds.IsEmpty -or $bounds.Width -lt 2 -or $bounds.Height -lt 2){
      throw 'Actual UIA Audit row has no visible native bounds'
    }
    $overlap=[System.Windows.Rect]::Intersect($List.Current.BoundingRectangle,$bounds)
    if($overlap.IsEmpty){throw 'UIA row bounds lie outside the actual ListView'}
    $unexpected=$null
    if($row.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern,[ref]$unexpected) -or
       $row.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern,[ref]$unexpected)){
      throw 'Read-only result row unexpectedly exposes value mutation or a Properties invocation'
    }
    $rows+=,$row
  }
  return ,$rows
}

function Assert-AuditUiaStale {
  param($Row, $RetainedPattern)
  # Hold both a real client element and pattern across invalidation. Stale
  # actions must fail; property reads must expose no old or replacement data.
  # Managed UIA may translate a failed property query to its empty default.
  foreach($operation in @('Select','Name')){
    $rejected=$false
    # Selection is atomic: even the first stale action must be rejected.
    # Property disconnection is queued outside SendMessage by the pinned SDK;
    # allow bounded delivery of that cleanup, never a successful stale action.
    $attempts=if($operation -eq 'Select'){1}else{40}
    for($attempt=0;$attempt -lt $attempts -and -not $rejected;$attempt++){
      try {
        if($operation -eq 'Name'){
          $staleName=$Row.Current.Name
          if([string]::IsNullOrEmpty($staleName)){$rejected=$true}
        }
        else {$RetainedPattern.Select()}
      } catch {
        $errorValue=$_.Exception
        while($null -ne $errorValue){
          if($errorValue -is [System.Windows.Automation.ElementNotAvailableException] -or
             $errorValue.HResult -eq -2147220991){$rejected=$true;break}
          $errorValue=$errorValue.InnerException
        }
        if(-not $rejected){throw}
      }
      if(-not $rejected -and $operation -eq 'Name'){Start-Sleep -Milliseconds 50}
    }
    if(-not $rejected){
      $length=if($operation -eq 'Name'){$staleName.Length}else{-1}
      throw "Stale Audit UIA row still allows $operation; returned_name_length=$length"
    }
  }
}

function Assert-AuditUiaSelection {
  param([IntPtr]$Dialog, $Row, [string]$Leaf)
  $pattern=[System.Windows.Automation.SelectionItemPattern]$Row.GetCurrentPattern(
    [System.Windows.Automation.SelectionItemPattern]::Pattern)
  $pattern.Select()
  $list=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  if(-not $pattern.Current.IsSelected -or
     [MetadataIsolationWindowLocator]::SendMessage($list,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1){
    throw 'UIA selection did not select exactly one actual native Audit row'
  }
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $native=[MetadataIsolationWindowLocator]::ReadEditText($detail)
  if(-not $native.Contains($Leaf) -or $native -notmatch 'INCOMPLETE' -or $native -notmatch 'DATE' -or
     [MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detail) -cne $native){
    throw 'UIA selection did not update the actual original native/MSAA detail'
  }
  $root=$pattern.Current.SelectionContainer
  $selection=[System.Windows.Automation.SelectionPattern]$root.GetCurrentPattern(
    [System.Windows.Automation.SelectionPattern]::Pattern)
  $selected=$selection.Current.GetSelection()
  if($selected.Count -ne 1 -or
     ($selected[0].GetRuntimeId() -join ',') -cne ($Row.GetRuntimeId() -join ',')){
    throw 'UIA Selection container returns a different physical result identity'
  }
  $pattern.RemoveFromSelection()
  if($pattern.Current.IsSelected -or $selection.Current.GetSelection().Count -ne 0 -or
     [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne 'No result selected.' -or
     [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)){
    throw 'UIA deselection retained stale native details or an actionable physical target'
  }
  $pattern.AddToSelection()
  if(-not $pattern.Current.IsSelected -or
     -not ([MetadataIsolationWindowLocator]::ReadEditText($detail)).Contains($Leaf)){
    throw 'UIA AddToSelection failed on the actual native Audit row'
  }
}

function Assert-AuditSelectionIntentReentry {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $ids=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $otherLeaf=[regex]::Match($Rows[1].Current.Name,'track-0[12]\.mp3').Value
  if([string]::IsNullOrEmpty($otherLeaf)){throw 'Selection intent fixture lost physical identity'}
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Selection intent fixture has no physical-editor counter'
  }
  foreach($route in @('COM','UIA')){
    foreach($case in @(
        @{Name='SelectReplacement';Action=1;Mode=7;Empty=$false},
        @{Name='SelectEmpty';Action=1;Mode=9;Empty=$true},
        @{Name='AddReplacement';Action=2;Mode=8;Empty=$false},
        @{Name='RemoveReplacement';Action=3;Mode=7;Empty=$false})){
      # Exercise the unchanged positive action and the synchronous interrupted
      # action separately, with exactly one dispatch and no action retries.
      foreach($interrupt in @($false,$true)){
        if($case.Action -eq 1){$other.Select()}
        elseif($case.Action -eq 2){
          $first.Select()
          $first.RemoveFromSelection()
        } else {$first.Select()}
        [void][MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x0028,$detail,[IntPtr]::new(1))
        if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail){
          throw 'Selection intent fixture could not focus read-only detail'
        }
        $focusedItem=[MetadataIsolationWindowLocator]::SendMessage(
          $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1))
        if($interrupt){[MetadataIsolationWindowLocator]::ArmActionReentry($Dialog,$case.Mode)}
        if($route -eq 'COM'){
          $actual=[MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x8000+0x67,[IntPtr]::new($case.Action),[IntPtr]::Zero).ToInt64()
          $expected=if($interrupt){1}else{0}
          if($actual -ne $expected){
            throw "Original COM selection intent result differs: case=$($case.Name); actual=$actual; expected=$expected"
          }
        } else {
          $rejected=$false
          try {
            if($case.Action -eq 1){$first.Select()}
            elseif($case.Action -eq 2){$first.AddToSelection()}
            else {$first.RemoveFromSelection()}
          } catch {
            if(-not $interrupt){throw}
            $errorValue=$_.Exception
            while($null -ne $errorValue){
              if($errorValue.HResult -eq -2146233079){$rejected=$true;break}
              $errorValue=$errorValue.InnerException
            }
            if(-not $rejected){throw}
          }
          if($rejected -ne $interrupt){
            throw 'Managed UIA reported success after newer native selection intent'
          }
        }
        $empty=if($interrupt){$case.Empty}else{$case.Action -eq 3}
        $selected=@($selection.Current.GetSelection())
        $count=if($empty){0}else{1}
        if($selected.Count -ne $count -or [MetadataIsolationWindowLocator]::SendMessage(
             $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $count){
          throw "Original selection intent cardinality differs: case=$($case.Name); route=$route; interrupted=$interrupt"
        }
        if($empty){
          if($first.Current.IsSelected -or $other.Current.IsSelected -or
             [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne 'No result selected.' -or
             [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)){
            throw 'Superseded selection resurrected an empty native selection or stale detail'
          }
        } else {
          $index=if($interrupt){1}else{0}
          $leaf=if($interrupt){$otherLeaf}else{
            [regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value}
          if(($selected[0].GetRuntimeId() -join ',') -cne $ids[$index] -or
             $first.Current.IsSelected -ne ($index -eq 0) -or
             $other.Current.IsSelected -ne ($index -eq 1) -or
             -not ([MetadataIsolationWindowLocator]::ReadEditText($detail)).Contains($leaf)){
            throw 'Selection intent did not preserve the exact latest physical target/detail'
          }
        }
        for($index=0;$index -lt 2;$index++){
          if(($Rows[$index].GetRuntimeId() -join ',') -cne $ids[$index]){
            throw 'Same-generation selection callback unexpectedly replaced row identities'
          }
        }
        if(($route -eq 'COM' -and (
             [MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail -or
             [MetadataIsolationWindowLocator]::SendMessage(
               $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)) -ne $focusedItem)) -or
           [MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
           [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
          throw 'Selection command changed clipboard, physical editor dispatch or COM input focus'
        }
      }
    }
    Write-Host ("PRODUCTION_AUDIT_UIA_SELECTION_LATEST_INTENT_"+$route+"=PASS")
  }
  $leaf=[regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value
  Assert-AuditUiaSelection $Dialog $Rows[0] $leaf
  Write-Host 'PRODUCTION_AUDIT_UIA_SELECTION_LATEST_INTENT_RECOVERY=PASS'
}

function Assert-AuditFocusPostimage {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $ids=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Original focus postimage fixture has no physical-editor counter'
  }
  foreach($route in @('COM','UIA')){
    foreach($mode in @(10,11)){
      foreach($interrupt in @($false,$true)){
        $first.Select()
        $Rows[1].SetFocus()
        [void][MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,0x0028,$detail,[IntPtr]::new(1))
        $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
        if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)).ToInt64() -ne 1){
          throw 'Native focus fixture did not prepare a distinct focused row/control'
        }
        if($interrupt){[MetadataIsolationWindowLocator]::ArmActionReentry($Dialog,$mode)}
        if($route -eq 'COM'){
          $actual=[MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x8000+0x67,[IntPtr]::new(4),[IntPtr]::Zero).ToInt64()
          $expected=if($interrupt){1}else{0}
          if($actual -ne $expected){
            throw "Original COM focus result differs: mode=$mode; actual=$actual; expected=$expected"
          }
        } elseif($interrupt){
          $rejected=$false
          try {$Rows[0].SetFocus()}
          catch {
            $errorValue=$_.Exception
            while($null -ne $errorValue){
              if($errorValue.HResult -eq -2146233079){$rejected=$true;break}
              $errorValue=$errorValue.InnerException
            }
            if(-not $rejected){throw}
          }
          if(-not $rejected){throw 'UIA reported success after native focus was superseded'}
        } else {$Rows[0].SetFocus()}
        $expectedItem=if($interrupt -and $mode -eq 10){1}else{0}
        $expectedWindow=if($interrupt -and $mode -eq 11){$detail}else{$native}
        if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $expectedWindow -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $native,0x100C,[IntPtr]::new(-1),[IntPtr]::new(1)).ToInt64() -ne $expectedItem){
          throw 'Focus command continued after a callback moved the actual native focus'
        }
        if($expectedWindow -eq $native){
          if(-not (Test-AuditUiaNativeFocusAgreement $Dialog $List $Rows) -or
             -not $Rows[$expectedItem].Current.HasKeyboardFocus){
            throw 'UIA focus disagrees with the exact native physical row after callback'
          }
        } elseif($List.Current.HasKeyboardFocus -or $Rows[0].Current.HasKeyboardFocus -or
                 $Rows[1].Current.HasKeyboardFocus){
          throw 'Interrupted focus retained an input claim after focus moved to native detail'
        }
        $selected=@($selection.Current.GetSelection())
        if($selected.Count -ne 1 -or
           ($selected[0].GetRuntimeId() -join ',') -cne $ids[0] -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne 1 -or
           [MetadataIsolationWindowLocator]::ReadEditText($detail) -cne $text){
          throw 'Read-only focus changed the selected physical target or native detail'
        }
        for($index=0;$index -lt 2;$index++){
          if(($Rows[$index].GetRuntimeId() -join ',') -cne $ids[$index]){
            throw 'Same-generation focus callback unexpectedly rebuilt a physical row'
          }
        }
        if([MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
           [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
          throw 'Focus callback copied data or dispatched a physical editor'
        }
      }
    }
    Write-Host ("PRODUCTION_AUDIT_UIA_FOCUS_POSTIMAGE_"+$route+"=PASS")
  }
  $Rows[0].SetFocus()
  if(-not (Test-AuditUiaNativeFocusAgreement $Dialog $List $Rows) -or
     -not $Rows[0].Current.HasKeyboardFocus){
    throw 'Fresh explicit UIA row focus failed to recover after interrupted callbacks'
  }
  Write-Host 'PRODUCTION_AUDIT_UIA_FOCUS_POSTIMAGE_RECOVERY=PASS'
}

function Assert-AuditRebuildSelectionIdentity {
  param([IntPtr]$Dialog, $List, [int]$FoobarPid)
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Original rebuild fixture has no physical-editor counter'
  }
  foreach($action in @('Sort','Filter')){
    foreach($count in @(1,2)){
      foreach($mode in @(0,3,7)){
        $indices=if($mode -eq 0){@(0)}else{@(0,1)}
        foreach($corruptIndex in $indices){
          [MetadataIsolationWindowLocator]::SelectFilter($Dialog,0)
          $rows=Assert-AuditUiaRows $Dialog $List 2 @('track-01.mp3','track-02.mp3')
          $first=$rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
          $other=$rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
          $first.Select()
          if($count -eq 2){$other.AddToSelection()}
          $names=@($rows | ForEach-Object {$_.Current.Name})
          $old=$rows[0]
          $oldPattern=$first
          $oldId=$old.GetRuntimeId() -join ','
          [void][MetadataIsolationWindowLocator]::SendMessage(
            $Dialog,0x0028,$detail,[IntPtr]::new(1))
          if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail){
            throw 'Rebuild fixture could not focus read-only native detail'
          }
          if($mode -ne 0){
            if([MetadataIsolationWindowLocator]::SendMessage(
                $Dialog,0x8000+0x68,[IntPtr]::new($mode),[IntPtr]::new($corruptIndex)).ToInt64() -ne 1){
              throw 'Original rebuild fixture could not replace the native model key'
            }
          }
          # Real native header/filter control paths; never repair the key
          # before rebuilding, or the test would hide a promoted wrong target.
          if($action -eq 'Sort'){[MetadataIsolationWindowLocator]::SortFirstColumn($Dialog)}
          else {[MetadataIsolationWindowLocator]::SelectFilter($Dialog,1)}
          $fresh=Assert-AuditUiaRows $Dialog $List 2 @('track-01.mp3','track-02.mp3')
          $actual=@($selection.Current.GetSelection())
          $poisoned=$mode -ne 0 -and $corruptIndex -lt $count
          $expected=if($poisoned){0}else{$count}
          if($actual.Count -ne $expected -or [MetadataIsolationWindowLocator]::SendMessage(
               $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $expected){
            throw "Rebuild retained an untrusted or partial physical selection: action=$action; mode=$mode; count=$count; index=$corruptIndex"
          }
          if($expected -eq 0){
            if([MetadataIsolationWindowLocator]::ReadEditText($detail) -cne 'No result selected.' -or
               [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)){
              throw 'Rejected rebuild retained stale detail or an actionable physical target'
            }
          } else {
            $selectedNames=@($actual | ForEach-Object {$_.Current.Name} | Sort-Object)
            $expectedNames=@($names[0..($count-1)] | Sort-Object)
            if(($selectedNames -join ';') -cne ($expectedNames -join ';')){
              throw 'Native rebuild selected a different physical source'
            }
            if($expected -eq 1){
              $leaf=[regex]::Match($expectedNames[0],'track-0[12]\.mp3').Value
              if([string]::IsNullOrEmpty($leaf) -or
                 -not ([MetadataIsolationWindowLocator]::ReadEditText($detail)).Contains($leaf)){
                throw 'Trusted single selection did not restore its exact native detail'
              }
            } elseif([MetadataIsolationWindowLocator]::ReadEditText($detail) -cne
                     '2 results selected. Select one to read its details.'){
              throw 'Trusted complete selection did not restore native multi-selection detail'
            }
          }
          foreach($row in $fresh){
            if(($row.GetRuntimeId() -join ',') -ceq $oldId){
              throw 'Original rebuild failed to replace the retained row generation'
            }
          }
          if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail -or
             [MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
             [MetadataIsolationWindowLocator]::SendMessage(
               $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
             [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
            throw 'Read-only rebuild changed input focus, clipboard or physical-editor dispatch'
          }
          Assert-AuditUiaStale $old $oldPattern
        }
      }
    }
    Write-Host ("PRODUCTION_AUDIT_REBUILD_TRUSTED_SELECTION_"+$action.ToUpperInvariant()+"=PASS")
  }
  [MetadataIsolationWindowLocator]::SelectFilter($Dialog,0)
  $rows=Assert-AuditUiaRows $Dialog $List 2 @('track-01.mp3','track-02.mp3')
  $leaf=[regex]::Match($rows[0].Current.Name,'track-0[12]\.mp3').Value
  Assert-AuditUiaSelection $Dialog $rows[0] $leaf
  Write-Host 'PRODUCTION_AUDIT_REBUILD_TRUSTED_SELECTION_RECOVERY=PASS'
  return ,$rows
}

function Assert-AuditNativeDetailIdentity {
  param([IntPtr]$Dialog, $List, $Rows, [int]$FoobarPid)
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $detail=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1212)
  $rescan=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1204)
  $first=$Rows[0].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $other=$Rows[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $selection=$List.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern)
  $ids=@($Rows | ForEach-Object {$_.GetRuntimeId() -join ','})
  $leaf=[regex]::Match($Rows[0].Current.Name,'track-0[12]\.mp3').Value
  if([string]::IsNullOrEmpty($leaf)){throw 'Native detail fixture lost physical identity'}
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  $dispatches=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  if($dispatches -lt 0 -or $dispatches -ge 0x10000){
    throw 'Native detail fixture has no physical-editor counter'
  }
  $refreshDetail={
    # Actual native focus notifications, without selecting another row or
    # directly calling the detail formatter. Never click the Rescan button.
    [void][MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x0028,$rescan,[IntPtr]::new(1))
    [void][MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x0028,$detail,[IntPtr]::new(1))
    if([MetadataIsolationAuditKeyboard]::FocusedControl($Dialog) -ne $detail){
      throw 'Native detail control did not receive actual keyboard focus'
    }
  }
  $assertDetail={
    param([int]$Count,[bool]$Unavailable)
    $text=[MetadataIsolationWindowLocator]::ReadEditText($detail)
    $expected=if($Unavailable){
      if($Count -gt 1){'Selected results are unavailable.'}else{'Selected result is unavailable.'}
    } elseif($Count -eq 0){'No result selected.'}
      elseif($Count -eq 2){'2 results selected. Select one to read its details.'}
      else {$null}
    if(($null -ne $expected -and $text -cne $expected) -or
       ($null -eq $expected -and (-not $text.Contains($leaf) -or $text -notmatch 'INCOMPLETE')) -or
       [MetadataIsolationAuditDetailAccessibility]::GetNativeAccessibleValue($detail) -cne $text -or
       [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog) -ne ($Count -gt 0 -and -not $Unavailable)){
      throw 'Native/MSAA detail or physical-editor eligibility trusts a mismatched physical selection'
    }
    if([MetadataIsolationWindowLocator]::SendMessage(
         $native,0x1032,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $Count -or
       [MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
       [MetadataIsolationWindowLocator]::SendMessage(
         $Dialog,0x8000+0x68,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64() -ne $dispatches -or
       [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
      throw 'Read-only detail refresh changed native selection, clipboard or physical-editor dispatch'
    }
  }
  foreach($count in @(0,1,2)){
    $first.Select()
    if($count -eq 0){$first.RemoveFromSelection()}
    elseif($count -eq 2){$other.AddToSelection()}
    & $refreshDetail
    & $assertDetail $count $false
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_DETAIL_TRUSTED_SELECTION=PASS'
  foreach($count in @(1,2)){
    foreach($mode in @(3,7)){
      foreach($index in 0..1){
        $first.Select()
        if($count -eq 2){$other.AddToSelection()}
        try {
          if([MetadataIsolationWindowLocator]::SendMessage(
              $Dialog,0x8000+0x68,[IntPtr]::new($mode),[IntPtr]::new($index)).ToInt64() -ne 1){
            throw 'Native detail fixture could not replace the physical model key'
          }
          foreach($tipIndex in 0..1){
            $tip=[MetadataIsolationWindowLocator]::SendMessage(
              $Dialog,0x8000+0x68,[IntPtr]::new(9),[IntPtr]::new($tipIndex)).ToInt64()
            $expectedTip=if($tipIndex -eq $index){0}else{1}
            if($tip -ne $expectedTip){throw 'Native information tip exposed a mismatched physical identity'}
          }
          & $refreshDetail
          & $assertDetail $count ($index -lt $count)
        } finally {
          if([MetadataIsolationWindowLocator]::SendMessage(
              $Dialog,0x8000+0x68,[IntPtr]::new(4),[IntPtr]::new($index)).ToInt64() -ne 1){
            throw 'Native detail fixture could not restore the physical model binding'
          }
        }
        & $refreshDetail
        & $assertDetail $count $false
        foreach($tipIndex in 0..1){
          if([MetadataIsolationWindowLocator]::SendMessage(
              $Dialog,0x8000+0x68,[IntPtr]::new(9),[IntPtr]::new($tipIndex)).ToInt64() -ne 1){
            throw 'Restored native information tip did not match its displayed physical row'
          }
        }
        $selected=@($selection.Current.GetSelection())
        if($selected.Count -ne $count){throw 'Restored detail lost a selected physical result'}
        for($position=0;$position -lt $count;$position++){
          if(($selected[$position].GetRuntimeId() -join ',') -cne $ids[$position]){
            throw 'Native detail refresh changed a selected physical identity'
          }
        }
        for($position=0;$position -lt 2;$position++){
          if(($Rows[$position].GetRuntimeId() -join ',') -cne $ids[$position]){
            throw 'Native detail refresh unexpectedly rebuilt the result generation'
          }
        }
      }
    }
  }
  Write-Host 'PRODUCTION_AUDIT_NATIVE_DETAIL_INVALID_IDENTITY_REJECTED=PASS'
  $first.Select()
  & $refreshDetail
  & $assertDetail 1 $false
  Write-Host 'PRODUCTION_AUDIT_NATIVE_DETAIL_IDENTITY_RECOVERY=PASS'
  Write-Host 'PRODUCTION_AUDIT_NATIVE_INFORMATION_TIP_IDENTITY_RECOVERY=PASS'
}

function Get-AuditScanToken {
  param([IntPtr]$Dialog)
  $low=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x6a,[IntPtr]::Zero,[IntPtr]::Zero).ToInt64()
  $high=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x6a,[IntPtr]::new(1),[IntPtr]::Zero).ToInt64()
  if($low -lt 1 -or $low -ge 0x10000 -or $high -lt 1 -or $high -ge 0x10000){
    throw 'Original scan-token fixture unavailable'
  }
  return [pscustomobject]@{Low=$low-1;High=$high-1}
}

function Assert-AuditScanNotifications {
  param([IntPtr]$Dialog, $List, [int]$FoobarPid, $ClosedToken)
  $token=Get-AuditScanToken $Dialog
  if($token.Low -eq $ClosedToken.Low -and $token.High -eq $ClosedToken.High){
    throw 'Reopened Audit reused the closed scan identity'
  }
  $native=[MetadataIsolationWindowLocator]::GetDlgItem($Dialog,1203)
  $rows=Assert-AuditUiaRows $Dialog $List 1 @('track-01.mp3')
  $old=$rows[0]
  $oldPattern=$old.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
  $clipboard=[MetadataIsolationAuditKeyboard]::ClipboardSequence()
  if([MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x6a,[IntPtr]::new(2),[IntPtr]::Zero).ToInt64() -ne 1){
    throw 'Disposable scan completion hold could not be armed'
  }
  [MetadataIsolationWindowLocator]::Rescan($Dialog)
  $held=0
  for($attempt=0;$attempt -lt 200;$attempt++){
    $held=[MetadataIsolationWindowLocator]::SendMessage(
      $Dialog,0x8000+0x6a,[IntPtr]::new(3),[IntPtr]::Zero).ToInt64()
    if($held -eq 1){break}
    if($held -ne 0){throw 'Premature completion was accepted before the actual scan worker completed'}
    Start-Sleep -Milliseconds 25
  }
  if($held -ne 1 -or [MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne 0 -or
     [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog)){
    throw 'Actual replacement scan was not held before publication'
  }
  $current=Get-AuditScanToken $Dialog
  $progress=[MetadataIsolationWindowLocator]::SendMessage(
    $Dialog,0x8000+0x6a,[IntPtr]::new(4),[IntPtr]::Zero).ToInt64()
  try {
    # Deliver the closed dialog's real token to the reopened HWND, regardless
    # of whether this Windows run happened to reuse the numeric HWND value.
    # Also vary only the high half to prove the full token on Win32 and x64.
    foreach($stale in @($ClosedToken,
        [pscustomobject]@{Low=$current.Low;High=$current.High+1})){
      foreach($message in @((0x8000+0x62),(0x8000+0x63))){
        [void][MetadataIsolationWindowLocator]::SendMessage(
          $Dialog,[uint32]$message,[IntPtr]::new($stale.Low),[IntPtr]::new($stale.High))
        if([MetadataIsolationWindowLocator]::SendMessage(
             $Dialog,0x8000+0x6a,[IntPtr]::new(3),[IntPtr]::Zero).ToInt64() -ne 1 -or
           [MetadataIsolationWindowLocator]::SendMessage(
             $Dialog,0x8000+0x6a,[IntPtr]::new(4),[IntPtr]::Zero).ToInt64() -ne $progress -or
           [MetadataIsolationWindowLocator]::ItemCount($Dialog) -ne 0 -or
           [MetadataIsolationWindowLocator]::PhysicalEditEnabled($Dialog) -or
           [MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
           [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
          throw 'Stale scan notification changed the current scan or published a physical result'
        }
      }
    }
  } finally {
    if([MetadataIsolationWindowLocator]::SendMessage(
        $Dialog,0x8000+0x6a,[IntPtr]::new(5),[IntPtr]::Zero).ToInt64() -ne 1){
      throw 'Held original scan could not resume its genuine completion'
    }
  }
  Assert-CompletedAudit $Dialog
  $fresh=Assert-AuditUiaRows $Dialog $List 1 @('track-01.mp3')
  Assert-AuditUiaStale $old $oldPattern
  Assert-AuditUiaSelection $Dialog $fresh[0] 'track-01.mp3'
  if([MetadataIsolationAuditKeyboard]::ClipboardSequence() -ne $clipboard -or
     [MetadataIsolationWindowLocator]::FindProperties($FoobarPid) -ne [IntPtr]::Zero){
    throw 'Recovered replacement scan copied data or opened physical Properties'
  }
  Write-Host 'PRODUCTION_AUDIT_SCAN_STALE_TOKEN_AND_PREMATURE_COMPLETION_REJECTED=PASS'
  Write-Host 'PRODUCTION_AUDIT_SCAN_CURRENT_COMPLETION_RECOVERY=PASS'
}
