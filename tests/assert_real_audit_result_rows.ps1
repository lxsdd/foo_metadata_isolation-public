# Dot-sourced by the original real-host Audit test after its independent
# native EDIT/MSAA oracles have been loaded. Never mock UIA or application rows.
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
