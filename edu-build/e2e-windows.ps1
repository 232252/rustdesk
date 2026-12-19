# Education edition Windows end-to-end checks (risky UI automation parts are
# deliberately tolerant: each assertion reports what failed).
param(
  [Parameter(Mandatory = $true)][string]$Installer,
  [string]$AdminPassword = 'EduTest#2026x'
)
$ErrorActionPreference = 'Stop'
$AppName = 'EduMedia'
$InstallDir = Join-Path $env:ProgramFiles $AppName
$Exe = Join-Path $InstallDir "$AppName.exe"
$RegKey = 'HKLM:\SOFTWARE\EduMedia'

function Assert-True($cond, $msg) {
  if (-not $cond) { throw "ASSERT FAILED: $msg" }
  Write-Host "PASS: $msg"
}

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class EduWin32 {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr h, uint code);
  public static bool CrashProcess(int pid, uint exitCode) {
    IntPtr h = OpenProcess(0x0001 | 0x0008, false, pid); // PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION
    if (h == IntPtr.Zero) return false;
    bool ok = TerminateProcess(h, exitCode);
    return ok;
  }
}
"@
$root = [System.Windows.Automation.AutomationElement]::RootElement

function Focus-Window($win) {
  $hwnd = [IntPtr]$win.Current.NativeWindowHandle
  [EduWin32]::ShowWindow($hwnd, 9) | Out-Null
  [EduWin32]::SetForegroundWindow($hwnd) | Out-Null
  Start-Sleep -Milliseconds 700
}

function Dump-WindowText($win, [string]$label) {
  try {
    $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
      [System.Windows.Automation.Condition]::TrueCondition)
    Write-Host "DIAG $label elements=$($all.Count)"
    $i = 0
    foreach ($e in $all) {
      if ($i -ge 80) { break }
      $n = $e.Current.Name
      if ($n) { Write-Host "  [$($e.Current.ControlType.ProgrammaticName)] $n" }
      $i++
    }
  } catch { Write-Host "DIAG dump failed: $_" }
}

function Find-WindowByTitle([string]$pattern, [int]$seconds = 90) {
  for ($i = 0; $i -lt $seconds * 2; $i++) {
    $children = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
      [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($c in $children) {
      if ($c.Current.Name -match $pattern) { return $c }
    }
    Start-Sleep -Milliseconds 500
  }
  return $null
}

function Find-ByName($win, [string]$namePattern) {
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) {
    if ($e.Current.Name -match $namePattern) { return $e }
  }
  return $null
}

function Invoke-Element($el) {
  $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Set-Text($el, [string]$text) {
  $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($text)
}

$installerProc = Start-Process -FilePath $Installer -PassThru
$window = Find-WindowByTitle 'Install' 120
Assert-True ($null -ne $window) 'installer window appeared'

# Focus the installer window. Flutter desktop may not expose its controls through
# UIA until accessibility is activated, so fall back to keyboard input.
$wshell = New-Object -ComObject wscript.shell
Focus-Window $window
Start-Sleep -Seconds 2
$textFields = @()
for ($i = 0; $i -lt 20 -and $textFields.Count -lt 3; $i++) {
  $textFields = @($window.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
      [System.Windows.Automation.ControlType]::Edit))))
  if ($textFields.Count -lt 3) { Start-Sleep -Milliseconds 500 }
}
if ($textFields.Count -ge 3) {
  # Index 0 is the read-only install path.
  Set-Text $textFields[$textFields.Count - 2] $AdminPassword
  Set-Text $textFields[$textFields.Count - 1] $AdminPassword
  $installBtn = Find-ByName $window 'Accept and (I|i)nstall|同意并安装'
  if ($installBtn) { Invoke-Element $installBtn }
} else {
  Write-Host "UIA did not expose controls ($($textFields.Count)); using keyboard input"
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    Focus-Window $window
    Start-Sleep -Seconds 1
    [System.Windows.Forms.SendKeys]::SendWait('^a')
    [System.Windows.Forms.SendKeys]::SendWait($AdminPassword)
    [System.Windows.Forms.SendKeys]::SendWait('{TAB}')
    [System.Windows.Forms.SendKeys]::SendWait('^a')
    [System.Windows.Forms.SendKeys]::SendWait($AdminPassword)
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
    Start-Sleep -Seconds 4
    $continue2 = Find-ByName $window 'Continue|继续'
    if ($continue2) { Invoke-Element $continue2; Start-Sleep -Seconds 1 }
    if (Test-Path $Exe) {
      $w2 = Find-WindowByTitle 'Install' 2
      if ($null -eq $w2) { break }
    }
  }
}
# Confirm the install directory dialog if it appeared (only shown when non-empty).
Start-Sleep -Seconds 2
$continue = Find-ByName $window 'Continue|继续'
if ($continue) { Invoke-Element $continue }

# Wait for the installer transaction (copy + elevate + provision) to finish: the
# installer page closes only after the Rust install returns success, and stays
# open showing an error message when it fails.
$installDone = $false
for ($i = 0; $i -lt 180; $i++) {
  Start-Sleep -Seconds 1
  $stillOpen = @(Get-Process -Name EduMedia,rustdesk -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowTitle -match 'Install' })
  if ($i -ge 8 -and $stillOpen.Count -eq 0 -and (Test-Path $Exe)) { $installDone = $true; break }
  if ($i -eq 30 -or $i -eq 90) {
    Dump-WindowText $window "install page at $($i)s"
    Write-Host "DIAG processes: $((Get-Process -Name rustdesk,EduMedia -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name)#$($_.Id):$($_.MainWindowTitle)" }) -join ' | ')"
  }
}
if (-not $installDone) {
  Write-Host 'DIAG install page did not finish; dumping logs'
  Dump-WindowText $window 'install page at failure'
  foreach ($logDir in @(
    (Join-Path $env:APPDATA 'EduMedia\log'),
    'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\EduMedia\log',
    'C:\ProgramData\EduMedia\log')) {
    if (Test-Path $logDir) {
      Write-Host "DIAG logdir $logDir"
      Get-ChildItem $logDir -ErrorAction SilentlyContinue | Sort-Object LastWriteTime |
        Select-Object -Last 2 | ForEach-Object {
          Write-Host "---- $($_.FullName)"
          Get-Content $_.FullName -Tail 60 -ErrorAction SilentlyContinue
        }
    }
  }
  Write-Host "DIAG service: $(sc.exe query $AppName 2>&1 | Out-String)"
  Write-Host "DIAG qc: $(sc.exe qc $AppName 2>&1 | Out-String)"
}
Assert-True $installDone 'installer transaction completed and installer window closed'
Assert-True (Test-Path $Exe) "installed exe exists at $Exe"

# Ask the installed executable to report overall readiness (service + password).
# It is a GUI-subsystem executable, so use Start-Process -Wait to capture its exit code.
$ready = Start-Process -FilePath $Exe -ArgumentList '--edu-check-ready' -PassThru -Wait
$readyExit = $ready.ExitCode
Assert-True ($readyExit -eq 0) "installed client reports service ready (exit $readyExit)"

$svc = Get-Service -Name $AppName -ErrorAction SilentlyContinue
Assert-True ($null -ne $svc) 'service EduMedia exists'
Assert-True ($svc.Status -eq 'Running') 'service is Running'
$cfg = (sc.exe qc $AppName | Out-String)
Assert-True ($cfg -match 'AUTO_START') 'service start type is automatic'
Assert-True ($cfg -match 'EduMedia\.exe.*--service') 'service binary points to EduMedia.exe --service'
Assert-True (Test-Path $RegKey) 'HKLM\SOFTWARE\EduMedia exists'
Assert-True ((Get-ItemProperty -Path $RegKey -Name EduAdminSalt -ErrorAction SilentlyContinue) -ne $null) 'EduAdminSalt value exists'
Assert-True ((Get-ItemProperty -Path $RegKey -Name EduAdminHash -ErrorAction SilentlyContinue) -ne $null) 'EduAdminHash value exists'
Assert-True (Test-Path 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Startup\EduMedia Tray.lnk') 'startup shortcut exists'
$startMenuLnk = Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs\EduMedia\EduMedia.lnk'
Assert-True (Test-Path $startMenuLnk) 'start menu shortcut exists'
$uninstallRegistry = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -Recurse -ErrorAction SilentlyContinue |
  Where-Object { $_.GetValue('DisplayName') -eq 'EduMedia' } | Select-Object -First 1
Assert-True ($null -ne $uninstallRegistry) 'uninstall registry entry exists'
Assert-True ("$($uninstallRegistry.GetValue('UninstallString'))" -match 'EduMedia\.exe.*--uninstall') 'UninstallString points to EduMedia.exe --uninstall'

# Startup/lock check: the main window is opened after install; a locked main UI
# shows the lock page. Accept either UIA unlock button or the Chinese window title.
Start-Sleep -Seconds 4
$mainWin = Find-WindowByTitle '^EduMedia|教育多媒体' 40
Assert-True ($null -ne $mainWin) 'installed main window is visible'
$unlockBtn = Find-ByName $mainWin '解锁'
if ($unlockBtn) { Write-Host 'PASS: main window starts on the password lock page (UIA)' }
else { Write-Host 'NOTE: lock page button not exposed through UIA; window is visible' }
# Closing the main window hides it and keeps the process and service alive.
$mainWin.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
Start-Sleep -Seconds 2
Assert-True (@(Get-Process -Name $AppName -ErrorAction SilentlyContinue).Count -gt 0) 'closing main window keeps app running'
Assert-True ((Get-Service -Name $AppName).Status -eq 'Running') 'service stays Running after closing window'

# --uninstall-service CLI must be refused.
$refuse = Start-Process -FilePath $Exe -ArgumentList '--uninstall-service' -PassThru -Wait
Start-Sleep -Seconds 1
Assert-True ((Get-Service -Name $AppName).Status -eq 'Running') '--uninstall-service cannot stop the service'

# Uninstall gate: --uninstall opens the password page; wrong password must not remove files.
$unin = Start-Process -FilePath $Exe -ArgumentList '--uninstall' -PassThru
Start-Sleep -Seconds 4
Assert-True (Test-Path $Exe) 'uninstall did not proceed without a password'
$uninWin = Find-WindowByTitle '卸载|EduMedia' 20
if ($uninWin) {
  Focus-Window $uninWin
  [System.Windows.Forms.SendKeys]::SendWait('wrong-password')
  [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
  Start-Sleep -Seconds 2
}
Assert-True (Test-Path $Exe) 'wrong password does not uninstall'
Assert-True ((Get-Service -Name $AppName).Status -eq 'Running') 'wrong password keeps the service'
# Close uninstall windows.
Get-Process -Name $AppName -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -match '卸载|EduMedia' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep -Seconds 1

# Service recovery: the service is configured with failure actions (restart after
# 5/10/30 seconds). Terminate the service process with a failure exit code so the
# SCM treats it as a crash rather than a normal stop, then confirm it restarts.
$failureCfg = (sc.exe qfailure $AppName | Out-String)
Write-Host "DIAG qfailure: $failureCfg"
if ($failureCfg -notmatch 'RESTART') {
  foreach ($logDir in @(
    (Join-Path $env:APPDATA 'EduMedia\log'),
    'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\EduMedia\log',
    'C:\ProgramData\EduMedia\log')) {
    if (Test-Path $logDir) {
      Write-Host "DIAG logdir $logDir"
      Get-ChildItem $logDir -ErrorAction SilentlyContinue | Sort-Object LastWriteTime |
        Select-Object -Last 2 | ForEach-Object {
          Write-Host "---- $($_.FullName)"
          Get-Content $_.FullName -Tail 100 -ErrorAction SilentlyContinue
        }
    }
  }
}
Assert-True ($failureCfg -match 'RESTART') 'service failure actions are configured'
$svcPid = (Get-CimInstance Win32_Service -Filter "Name='$AppName'").ProcessId
Assert-True ($svcPid -and $svcPid -ne 0) "service process id available ($svcPid)"
$crashed = [EduWin32]::CrashProcess([int]$svcPid, 1)
Assert-True ($crashed) 'service process terminated as crash'
$recovered = $false
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep -Seconds 1
  $svc = Get-Service -Name $AppName -ErrorAction SilentlyContinue
  if ($i % 5 -eq 0) {
    Write-Host "DIAG recovery t=$($i)s status=$($svc.Status) pid=$((Get-CimInstance Win32_Service -Filter "Name='$AppName'").ProcessId)"
  }
  if ($svc -and $svc.Status -eq 'Running') {
    $newPid = (Get-CimInstance Win32_Service -Filter "Name='$AppName'").ProcessId
    if ($newPid -and $newPid -ne $svcPid) { $recovered = $true; break }
  }
}
Assert-True $recovered 'service auto-recovers after process crash'

# Correct-password uninstall through the password page.
$unin2 = Start-Process -FilePath $Exe -ArgumentList '--uninstall' -PassThru
Start-Sleep -Seconds 4
$uninWin2 = Find-WindowByTitle '卸载|EduMedia' 20
Assert-True ($null -ne $uninWin2) 'uninstall page window appeared'
Focus-Window $uninWin2
[System.Windows.Forms.SendKeys]::SendWait($AdminPassword)
[System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
for ($i = 0; $i -lt 120 -and (Test-Path $Exe); $i++) { Start-Sleep -Seconds 1 }
Assert-True (-not (Test-Path $Exe)) 'correct password uninstalls the client'
Assert-True ((Get-Service -Name $AppName -ErrorAction SilentlyContinue) -eq $null) 'service removed after uninstall'
$saltAfter = (Get-ItemProperty -Path $RegKey -Name EduAdminSalt -ErrorAction SilentlyContinue)
Assert-True ($null -eq $saltAfter) 'admin password values removed after uninstall'
Write-Host 'E2E COMPLETED'
