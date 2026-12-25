#Requires -Version 5.1
<#
.SYNOPSIS
    Fully automated AI development environment setup: Git, GitHub CLI, PowerShell 7, Node.js LTS, Python 3.14
    (official Python Install Manager, with markdown, pypdf and PySide6), uv, VS Code, Claude Desktop, Tailscale, WSL + Ubuntu, Claude Code CLI, OpenAI Codex CLI, Google Antigravity CLI (agy), Meta Muse Code (muse) and xAI Grok Build (grok), with automatic PATH setup.
    It also configures the context7, playwright and github MCP servers for Claude Code, Codex, Antigravity, Muse Code and Grok Build.

.DESCRIPTION
    - Run as the current user; administrator rights are not required (winget shows a UAC prompt by itself
      when Git / gh / PowerShell 7 / Node.js / Tailscale need elevation).
    - Tools that are already installed are skipped; use -Update to reinstall / update them to the latest version.
    - If another Python version is already installed it is left alone; -Update switches to 3.14 (the old version is kept,
      but its packages are not carried over).
    - Install folders are added to the user PATH (keeping %VAR% entries intact) and the system is notified.
    - Log file: %TEMP%\DevEnvSetup-<timestamp>.log

.EXAMPLE
    .\Setup-DevEnv.ps1
    .\Setup-DevEnv.ps1 -Update
    .\Setup-DevEnv.ps1 -SkipAntigravity -NoPause
#>
[CmdletBinding()]
param(
    [switch]$Update,          # Also reinstall / update tools that are already installed
    [switch]$SkipGit,
    [switch]$SkipGh,
    [switch]$SkipPwsh,
    [switch]$SkipNode,
    [switch]$SkipPython,
    [switch]$SkipUv,
    [switch]$SkipVSCode,
    [switch]$SkipPyPackages,
    [switch]$SkipClaudeDesktop,
    [switch]$SkipTailscale,
    [switch]$SkipWsl,
    [switch]$SkipClaude,
    [switch]$SkipCodex,
    [switch]$SkipAntigravity,
    [switch]$SkipMuse,
    [switch]$SkipGrok,
    [switch]$SkipMcp,
    [switch]$NoPause,         # Do not wait for Enter at the end (for automation)
    [string]$LogDir = $env:TEMP,  # Folder for the log file
    [ValidateRange(1, 240)]
    [int]$TimeoutMinutes = 15     # Timeout per install step (minutes); the step is aborted and skipped after that
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------- Basic settings
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
# When started from a PowerShell 7 window, the PowerShell 7 module paths are inherited and fail to load
# in Windows PowerShell 5.1 (e.g. Get-ExecutionPolicy), so remove them first
if ($PSVersionTable.PSEdition -ne 'Core') {
    $psPaths = @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -notmatch '\\PowerShell\\(7\\|Modules)|\\microsoft\.powershell_' })
    $userMods = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\Modules'
    if ($psPaths -notcontains $userMods) { $psPaths = @($userMods) + $psPaths }
    $env:PSModulePath = $psPaths -join ';'
}
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

if (-not (Test-Path -LiteralPath $LogDir)) { try { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null } catch { $LogDir = $env:TEMP } }
$script:LogFile  = Join-Path $LogDir ("DevEnvSetup-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$script:Results  = New-Object System.Collections.Generic.List[object]
$script:PathAdded = $false

$InstallerUrls = @{
    Claude      = 'https://claude.ai/install.ps1'
    Codex       = 'https://chatgpt.com/codex/install.ps1'
    Antigravity = 'https://antigravity.google/cli/install.ps1'
    Muse        = 'https://dev.meta.ai/install.ps1'
    Grok        = 'https://x.ai/cli/install.ps1'
    Uv          = 'https://astral.sh/uv/install.ps1'
}
$PythonManagerId = 'Python.PythonInstallManager'   # official Python Install Manager (py install / py list)
$PythonVersion   = '3.14'
$PythonPackages  = @('markdown', 'pypdf', 'PySide6')  # markdown/pypdf: PDF conversion, PySide6: GUI apps
$UpdateLists = @{   # Lists each tool uses to look for newer versions; -Update checks that they are reachable
    Winget = 'https://cdn.winget.microsoft.com/cache/source2.msix'
    Python = 'https://www.python.org/ftp/python/index-windows.json'
    PyPI   = 'https://pypi.org/simple/pip/'
}

# Status labels shown in the result table
$StInstalled = 'Installed'
$StExisting  = 'Already installed'
$StFailed    = 'Failed'
$StTimedOut  = 'Timed out'

# ---------------------------------------------------------------- Output / logging
function Write-Log([string]$Text) {
    try { Add-Content -LiteralPath $script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Text) -Encoding UTF8 } catch { }
}
function Write-Step([string]$Text) { $script:LastTimedOut = $false; Write-Host "";Write-Host "==> $Text" -ForegroundColor Cyan; Write-Log "==> $Text" }
function Write-Info([string]$Text) { Write-Host "    $Text" -ForegroundColor Gray; Write-Log "    $Text" }
function Write-Ok([string]$Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green; Write-Log "[OK] $Text" }
function Write-Warn([string]$Text) { Write-Host "    [!]  $Text" -ForegroundColor Yellow; Write-Log "[WARN] $Text" }
function Write-Fail([string]$Text) { Write-Host "    [X]  $Text" -ForegroundColor Red; Write-Log "[FAIL] $Text" }

function Add-Result([string]$Name, [string]$Status, [string]$Version, [string]$Location) {
    $script:Results.Add([pscustomobject]@{ 'Tool' = $Name; 'Status' = $Status; 'Version' = $Version; 'Location' = $Location })
}

function Write-ToolVersion([string]$Status, [string]$Text) {
    # The install or update failed and only the existing version is left: do not show it as OK
    if ($Status -in @($StFailed, $StTimedOut)) { Write-Warn "Not installed or updated; current version: $Text" } else { Write-Ok $Text }
}

# ---------------------------------------------------------------- PATH handling
function Get-NormalizedPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    return ([Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))).TrimEnd('\').ToLowerInvariant()
}

function Update-SessionPath {
    # Rebuild the session PATH from the registry (Machine + User) while keeping extra entries of the current session
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $seen = @{}
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($p in (@($machine, $user, $env:Path) -join ';') -split ';') {
        $key = Get-NormalizedPath $p
        if ($key -and -not $seen.ContainsKey($key)) { $seen[$key] = $true; $list.Add($p.Trim()) }
    }
    $env:Path = $list -join ';'
}

function Add-UserPath([string]$Dir, [switch]$Prepend) {
    # -Prepend: put it at the front of the user PATH (Python must come before the Microsoft Store python.exe stub in WindowsApps)
    if ([string]::IsNullOrWhiteSpace($Dir)) { return }
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        Write-Warn "Folder does not exist, not adding it to PATH yet: $Dir"
        return
    }
    $target = Get-NormalizedPath $Dir
    $regKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $raw = [string]$regKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $entries = @($raw -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $exists = $false
        foreach ($e in $entries) { if ((Get-NormalizedPath $e) -eq $target) { $exists = $true; break } }
        # Already in the system PATH (e.g. written by the Git or Node.js installer): do not duplicate it in the user PATH
        $inMachine = $false
        foreach ($e in ([string][Environment]::GetEnvironmentVariable('Path', 'Machine')) -split ';') {
            if ((Get-NormalizedPath $e) -eq $target) { $inMachine = $true; break }
        }
        if ($inMachine -and -not $exists) {
            Write-Info "Already in system PATH: $Dir"
        } elseif ($exists) {
            Write-Info "Already in PATH: $Dir"
        } else {
            if ($Prepend) { $newValue = (@($Dir) + $entries) -join ';' } else { $newValue = (@($entries) + $Dir) -join ';' }
            # Write back as REG_EXPAND_SZ so existing %VAR% entries keep working
            $regKey.SetValue('Path', $newValue, [Microsoft.Win32.RegistryValueKind]::ExpandString)
            $script:PathAdded = $true
            Write-Ok "Added to user PATH: $Dir"
        }
    } finally {
        $regKey.Close()
    }
    # Make it effective in the current session right away
    $inSession = $false
    foreach ($p in $env:Path -split ';') { if ((Get-NormalizedPath $p) -eq $target) { $inSession = $true; break } }
    if (-not $inSession) { $env:Path = "$Dir;$env:Path" }
}

function Send-EnvironmentChange {
    # Broadcast WM_SETTINGCHANGE so Explorer and newly opened terminals pick up the new PATH
    try {
        if (-not ('DevEnvSetup.NativeMethods' -as [type])) {
            Add-Type -Namespace DevEnvSetup -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
        }
        $result = [UIntPtr]::Zero
        [void][DevEnvSetup.NativeMethods]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
        Write-Info "Notified the system that environment variables changed"
    } catch {
        Write-Warn "Could not broadcast the environment change (sign out and back in to apply it): $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------- Helpers
function Find-Tool([string]$Name, [string[]]$Candidates = @()) {
    # Prefer .exe / .cmd so .ps1 shims are not affected by the execution policy
    foreach ($c in $Candidates) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c } }
    $cmd = Get-Command "$Name.exe", "$Name.cmd" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-ToolVersion([string]$Exe) {
    if (-not $Exe) { return '' }
    try {
        $out = & $Exe --version 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Trim() } | Select-Object -First 1
        return ([string]$out).Trim()
    } catch { return '' }
}

function Get-VerifiedCliVersion([string]$Exe, [string]$ProductPattern, [hashtable]$Environment = @{}) {
    if (-not $Exe) { return '' }
    # Keep the installation timeout even if the old CLI still responds.
    $installTimedOut = $script:LastTimedOut
    $probe = Invoke-CapturedCommand $Exe @('--version') 30 'Version' $Environment
    $script:LastTimedOut = $installTimedOut -or $script:LastTimedOut
    if ($probe.Code -ne 0) { return '' }
    foreach ($line in ($probe.Output -split '\r?\n')) {
        if ($line.Trim() -match "^$ProductPattern([ -]cli)?\s+v?\d+\.\d+") { return $line.Trim() }
    }
    return ''
}

function Test-PathWinner([string]$Name, [string]$ExpectedDir) {
    # Check that a new terminal will run the copy we just installed: the machine PATH comes before the user PATH, so another copy may win
    Update-SessionPath
    $first = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($first -and (Get-NormalizedPath (Split-Path $first.Source -Parent)) -ne (Get-NormalizedPath $ExpectedDir)) {
        Write-Warn "Typing $Name runs another copy first: $($first.Source)"
        Add-Hint "Another copy of $Name comes first in PATH ($($first.Source)). Uninstall it, or move $ExpectedDir in front of it."
    }
}

$script:LastTimedOut = $false
$script:TimeoutExitCode = 258   # WAIT_TIMEOUT

function Invoke-WithTimeout {
    # Run an external program and wait; after $TimeoutMinutes kill the whole process tree (including installers it started) and return 258
    param([string]$FilePath, [string[]]$ArgumentList = @(), [string]$Label)
    $script:LastTimedOut = $false
    $argLine = (@($ArgumentList) | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
    Write-Log ("RUN ({0} min timeout): {1} {2}" -f $TimeoutMinutes, $FilePath, ($argLine -replace '-EncodedCommand \S+', '-EncodedCommand <...>'))
    try {
        if ($argLine) { $p = Start-Process -FilePath $FilePath -ArgumentList $argLine -NoNewWindow -PassThru -ErrorAction Stop }
        else          { $p = Start-Process -FilePath $FilePath -NoNewWindow -PassThru -ErrorAction Stop }
    } catch {
        Write-Fail "Could not start ${Label}: $($_.Exception.Message)"
        return -1
    }
    [void]$p.Handle   # Grab the handle first so ExitCode is readable after exit
    if (-not $p.WaitForExit($TimeoutMinutes * 60 * 1000)) {
        $script:LastTimedOut = $true
        & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
        Write-Fail "$Label did not finish within $TimeoutMinutes minutes; aborted and skipped (common cause: a UAC prompt or installer window waiting for a response)"
        return $script:TimeoutExitCode
    }
    $p.WaitForExit()
    return [int]$p.ExitCode
}

function Invoke-PowerShellChild([string]$Command, [string]$Label, [switch]$PreferPwsh) {
    # Run in a separate PowerShell process (-EncodedCommand avoids quoting issues; an 'exit' in the script cannot end this program)
    # -PreferPwsh: use PowerShell 7 when available (e.g. Codex's install.ps1 can fail to read OSArchitecture under 5.1 StrictMode)
    Write-Log "CMD: $Command"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $shell = 'powershell.exe'
    if ($PreferPwsh) { $pw = Find-Tool 'pwsh' @("$env:ProgramFiles\PowerShell\7\pwsh.exe"); if ($pw) { $shell = $pw } }
    return (Invoke-WithTimeout $shell @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) $Label)
}

function Get-FailStatus {
    if ($script:LastTimedOut) { return $StTimedOut } else { return $StFailed }
}

function Test-UpdateSource([string]$Url) {
    # When winget, pymanager and pip cannot reach their update list, they use old data, say "already up to date" and report success, so check it here
    try { [void](Invoke-WebRequest -UseBasicParsing -Method Head -Uri $Url -TimeoutSec 30 -ErrorAction Stop); return $true }
    catch { Write-Fail "Cannot reach the update list, so it is unknown whether this is the latest version: $Url"; Write-Log $_.Exception.Message; return $false }
}

# Suggestions listed at the end (each one only once)
$script:Hints = New-Object System.Collections.Generic.List[string]
function Add-Hint([string]$Text) { if (-not $script:Hints.Contains($Text)) { $script:Hints.Add($Text) } }

$script:HintUac     = 'The installers show "User Account Control (UAC)" prompts. Stay at the computer and click "Yes"; clicking "No" or not responding in time cancels that item.'
$script:HintMsiBusy = 'Another installer is stuck in the background (common cause: a previous install was aborted while waiting for UAC). Restart the computer and run this again; installed items are skipped.'
$script:HintReboot  = 'An installed item needs a restart to finish. Restart the computer and run this again.'
$script:HintTech    = 'A newer version uses a different installer format and cannot upgrade the old one in place. Remove the old version in Settings > Apps > Installed apps, then run this again.'
$script:HintToken   = 'GitHub MCP has no token yet. When you need it, run this again and enter Y when asked (requires a GitHub account). Other MCP servers are unaffected.'

function Get-WingetErrorText([int]$Code) {
    # Common winget exit codes (https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md)
    switch ($Code) {
        -1978334974 { Add-Hint $script:HintMsiBusy; return 'another installation is already in progress (0x8A150102)' }
        -1978334964 { Add-Hint $script:HintUac;     return 'installation was cancelled, usually because the UAC prompt was declined or not answered (0x8A15010C)' }
        -1978334967 { Add-Hint $script:HintReboot;  return 'a restart is required to finish (0x8A150109)' }
        -1978334966 { Add-Hint $script:HintReboot;  return 'a restart is required before installing (0x8A15010A)' }
        -1978334975 { return 'the application is in use; close it first (0x8A150101)' }
        -1978334973 { return 'a file is in use; close related programs (0x8A150103)' }
        -1978334971 { return 'not enough disk space (0x8A150105)' }
        -1978334969 { return 'network connection failed (0x8A150107)' }
        -1978334961 { return 'blocked by system policy (0x8A15010F)' }
        -1978335215 { return 'installer hash mismatch; try again later (0x8A150011)' }
        -1978335212 { return 'no installer applicable to this computer (0x8A150014)' }
        -1978335090 { Add-Hint $script:HintTech;    return 'the new version uses a different installer format and cannot upgrade in place (0x8A15008E)' }
        default     { return ('code {0} / 0x{1:X8}' -f $Code, $Code) }
    }
}

function Test-MsiBusy {
    # Windows Installer holds Global\_MSIExecute while installing; if it exists (or cannot be opened) an MSI install is running
    try {
        $m = [Threading.Mutex]::OpenExisting('Global\_MSIExecute')
        $m.Dispose()
        return $true
    } catch [Threading.WaitHandleCannotBeOpenedException] {
        return $false
    } catch [UnauthorizedAccessException] {
        return $true
    } catch {
        return $false
    }
}

function Wait-MsiIdle([int]$MaxMinutes = 5) {
    if (-not (Test-MsiBusy)) { return $true }
    Write-Warn "Another installer is running; waiting up to $MaxMinutes minutes..."
    $deadline = (Get-Date).AddMinutes($MaxMinutes)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 10
        if (-not (Test-MsiBusy)) { Write-Info "The other installer has finished; continuing"; return $true }
    }
    Write-Warn "The other installer is still running"
    Add-Hint $script:HintMsiBusy
    return $false
}

function Invoke-RemoteInstaller([string]$Url, [string]$Arguments = '', [switch]$PreferPwsh) {
    $cmd = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; " +
           "`$ProgressPreference = 'SilentlyContinue'; " +
           "& ([scriptblock]::Create((Invoke-RestMethod -UseBasicParsing '$Url'))) $Arguments"
    Write-Info "Running official installer: $Url"
    $code = Invoke-PowerShellChild $cmd $Url -PreferPwsh:$PreferPwsh
    Write-Log "Exit code: $code"
    return $code
}

function Find-ManagedPython([string]$Version = '') {
    # python.exe installed by the Python Install Manager: %LOCALAPPDATA%\Python\pythoncore-3.xx-64 (-arm64 on ARM computers)
    # With a version, only that version is accepted; without one, the newest is returned
    $root = Join-Path $env:LOCALAPPDATA 'Python'
    if (-not (Test-Path -LiteralPath $root)) { return $null }
    $ver = if ($Version) { [regex]::Escape($Version) } else { '3\.\d+' }
    return Get-ChildItem -LiteralPath $root -Directory -Filter 'pythoncore-3*' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "^pythoncore-$ver-(64|arm64)$" } |
        Sort-Object { [int]($_.Name -replace '^pythoncore-3\.(\d+)-.*$', '$1') } -Descending |
        ForEach-Object { Join-Path $_.FullName 'python.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function Find-LegacyPythonDirs {
    # Classic installs (winget Python.Python.3.xx / python.org installer): %LOCALAPPDATA%\Programs\Python\Python3xx
    $root = Join-Path $env:LOCALAPPDATA 'Programs\Python'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    return @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^Python3\d+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'python.exe')) })
}

function Find-Python {
    # Find a real python.exe: Install Manager first, then the classic install folders (newest version first), then PATH;
    # skip the Microsoft Store python.exe stub under WindowsApps (it only opens the Store)
    $managed = Find-ManagedPython
    if ($managed) { return $managed }
    $found = @()
    foreach ($root in @((Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles)) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $found += Get-ChildItem -LiteralPath $root -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^Python3\d+$' } |
            Sort-Object { [int]($_.Name -replace '\D', '') } -Descending |
            ForEach-Object { Join-Path $_.FullName 'python.exe' } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
    }
    if ($found.Count -gt 0) { return $found[0] }
    $cmd = Get-Command python.exe -CommandType Application -All -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notmatch '\\WindowsApps\\' } | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Test-Winget {
    return [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
}

function Install-WingetIfMissing {
    # Windows Sandbox, LTSC and stripped-down Windows editions have no winget: install it with Microsoft's Microsoft.WinGet.Client module
    if (Test-Winget) { return $true }
    Write-Step "Installing winget (not found on this computer; using Microsoft's Microsoft.WinGet.Client module)"
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $repair = if ($isAdmin) { 'Repair-WinGetPackageManager -Latest -Force -AllUsers' } else { 'Repair-WinGetPackageManager -Latest -Force' }
    $cmd = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; " +
           "`$ProgressPreference = 'SilentlyContinue'; `$ErrorActionPreference = 'Stop'; " +
           "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null; " +
           "Install-Module -Name Microsoft.WinGet.Client -Scope CurrentUser -Repository PSGallery -Force -AllowClobber; " +
           "Import-Module Microsoft.WinGet.Client; $repair"
    $code = Invoke-PowerShellChild $cmd 'winget bootstrap'
    Write-Log "winget bootstrap exit code: $code"
    # The winget execution alias lives in %LOCALAPPDATA%\Microsoft\WindowsApps
    $aliasDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if (($env:Path -split ';') -notcontains $aliasDir) { $env:Path = "$env:Path;$aliasDir" }
    Update-SessionPath
    if (Test-Winget) {
        $v = (& winget.exe --version 2>$null | Select-Object -First 1)
        Write-Ok "winget $v"
        return $true
    }
    Write-Fail "winget installation failed; items that need winget (Git, gh, PowerShell 7, Node.js, Python, VS Code, Tailscale) cannot be installed"
    return $false
}

function Install-WingetPackage([string]$Id, [string]$DisplayName, [string]$Scope = '') {
    if (-not (Test-Winget)) {
        Write-Fail "winget not found, cannot install $DisplayName automatically. Install 'App Installer' from the Microsoft Store and run this again."
        return $false
    }
    $wingetArgs = @('install', '--exact', '--id', $Id, '--source', 'winget', '--silent',
                    '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($Scope) { $wingetArgs += @('--scope', $Scope) }
    Write-Info ("winget " + ($wingetArgs -join ' '))
    [void](Wait-MsiIdle 5)
    $code = Invoke-WithTimeout 'winget.exe' $wingetArgs "winget install $DisplayName"
    Write-Log "winget $Id exit code: $code"
    if ($code -eq -1978334974 -and -not $script:LastTimedOut) {
        # Another installation is in progress: wait for it to end, then retry once
        Write-Warn "Another installer is running; waiting, then retrying once"
        if (Wait-MsiIdle 10) {
            $code = Invoke-WithTimeout 'winget.exe' $wingetArgs "winget install $DisplayName (retry)"
            Write-Log "winget $Id retry exit code: $code"
        }
    }
    if ($code -eq -1978335189 -and $Update -and -not (Test-UpdateSource $UpdateLists.Winget)) { return $false }
    # 0 = success; -1978335189 (0x8A15002B) = already up to date / no applicable update; -1978334962 (0x8A15010E) = a newer version is already installed
    if ($code -in @(0, -1978335189, -1978334962)) { Update-SessionPath; return $true }
    if ($code -eq -1978335128) { Write-Warn "$DisplayName is pinned (winget pin); keeping the current version"; return $true }
    # Restart required to finish, but the program is usually usable already
    if ($code -eq -1978334967) { Write-Warn "$DisplayName is installed but needs a restart to finish"; Add-Hint $script:HintReboot; Update-SessionPath; return $true }
    Update-SessionPath
    if ($script:LastTimedOut) {
        Add-Hint $script:HintUac
        Add-Hint $script:HintMsiBusy
    } else {
        Write-Fail "winget install $DisplayName failed: $(Get-WingetErrorText $code)"
    }
    return $false
}

function Install-WingetTool {
    # Common flow: detect -> (missing or -Update) winget install -> add to PATH -> show version -> record result
    param(
        [string]$Name, [string]$Title, [string]$Id, [string]$Command,
        [string[]]$Candidates = @(), [string]$Scope = ''
    )
    Write-Step $Title
    $toolStatus = $StExisting
    $exe = Find-Tool $Command $Candidates
    if ($exe -and -not $Update) {
        Write-Ok "Already installed, skipping"
    } else {
        # When already installed (-Update), do not pass a scope so a second copy is not installed in another scope
        $useScope = if ($exe) { '' } else { $Scope }
        $toolStatus = if (Install-WingetPackage $Id $Name $useScope) { $StInstalled } else { Get-FailStatus }
        $exe = Find-Tool $Command $Candidates
    }
    if ($exe) {
        Add-UserPath (Split-Path $exe -Parent)
        $v = Get-ToolVersion $exe; Write-ToolVersion $toolStatus "$Name $v"
        Add-Result $Name $toolStatus $v $exe
    } else {
        Write-Fail "$Command not found"
        Add-Result $Name (Get-FailStatus) '' ''
    }
}

function Get-PyPackageVersion([string]$Python, [string]$Package) {
    try { return [string](& $Python -c "import importlib.metadata as m; print(m.version('$Package'))" 2>$null | Select-Object -First 1) } catch { return '' }
}

function Find-ClaudeDesktop {
    $exe = Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe'
    if (Test-Path -LiteralPath $exe) { return [pscustomobject]@{ Version = ''; Location = $exe } }
    try {
        $pkg = Get-AppxPackage -Name '*Claude*' -ErrorAction Stop | Where-Object { $_.Name -match '^(AnthropicPBC\.)?Claude$' } | Select-Object -First 1
        if ($pkg) { return [pscustomobject]@{ Version = "$($pkg.Version)"; Location = $pkg.InstallLocation } }
    } catch { Write-Log "Get-AppxPackage: $($_.Exception.Message)" }
    return $null
}

function Find-UbuntuDistro {
    Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
        ForEach-Object { (Get-ItemProperty -LiteralPath $_.PSPath).DistributionName } |
        Where-Object { $_ -match '^Ubuntu' } | Select-Object -First 1
}

# ---------------------------------------------------------------- MCP (adds only what is missing; existing settings are left alone)
$McpNames          = @('context7', 'playwright', 'github')
$McpTokenVar       = 'GITHUB_PERSONAL_ACCESS_TOKEN'
$McpTimeoutSeconds = 180

function Hide-Secret([string]$Text) {
    # Mask anything that looks like a token before it is written to the log, so a shared log does not leak it
    $t = $Text -replace '\b(gh[pousr]_|github_pat_|ctx7sk-|sk-)[A-Za-z0-9_\-]{8,}', '<redacted>'
    $t = $t -replace '(?i)(bearer\s+)(?!\$\{)[^\s"'']+', '$1<redacted>'
    return ($t -replace '(?i)((?:token|secret|password|passwd|api[_-]?key)\w*["'']?\s*[=:]\s*["'']?)(?!\$\{)[^\s"'',]+', '$1<redacted>')
}

function Invoke-McpCommand([string]$Exe, [string[]]$ArgumentList, [hashtable]$Environment = @{}, [string]$WorkingDirectory = '') {
    Invoke-CapturedCommand $Exe $ArgumentList $McpTimeoutSeconds 'MCP' $Environment $WorkingDirectory
}

function Invoke-CapturedCommand([string]$Exe, [string[]]$ArgumentList, [int]$TimeoutSeconds, [string]$Label, [hashtable]$Environment = @{}, [string]$WorkingDirectory = '') {
    # Close stdin and limit the wait so an interactive prompt cannot stall setup.
    $script:LastTimedOut = $false
    $argLine = (@($ArgumentList) | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    Write-Log "${Label}: $Exe $argLine"
    $psi = New-Object Diagnostics.ProcessStartInfo
    foreach ($key in $Environment.Keys) {
        if ($null -eq $Environment[$key]) { $psi.EnvironmentVariables.Remove($key) }
        else { $psi.EnvironmentVariables[$key] = $Environment[$key] }
    }
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    $psi.FileName = $Exe; $psi.Arguments = $argLine
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    try { $p = [Diagnostics.Process]::Start($psi) } catch { Write-Log "${Label}: $($_.Exception.Message)"; return [pscustomobject]@{ Code = -1; Output = '' } }
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        $script:LastTimedOut = $true
        & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
        Write-Log "${Label}: timed out after $TimeoutSeconds s"
        return [pscustomobject]@{ Code = $script:TimeoutExitCode; Output = '' }
    }
    # A background process started by the tool may still hold the output pipe, so reading the output is time-limited too
    $text = if ($out.Wait(5000)) { [string]$out.Result } else { '' }
    $errText = if ($err.Wait(1000)) { [string]$err.Result } else { '' }
    Write-Log "${Label}: exit $($p.ExitCode)"
    # Output is not logged on success (list commands print the existing configuration); on failure it is logged with tokens masked
    if ($Label -eq 'MCP' -and $p.ExitCode -ne 0) { Write-Log ("MCP output: " + (Hide-Secret ("$text`n$errText").Trim())) }
    return [pscustomobject]@{ Code = [int]$p.ExitCode; Output = $text; Error = $errText }
}

function Add-McpResult([string]$Name, [string[]]$Todo, [string[]]$Bad, [string]$FailStatus) {
    # One row per tool in the result table; any server that was not added makes the row a failure and is listed
    if ($Bad.Count -gt 0) { Add-Result $Name $FailStatus ("Not added: " + ($Bad -join ', ')) '' }
    else { Add-Result $Name $StInstalled ($Todo -join ', ') '' }
}

function Add-ClaudeMcp {
    # Claude Code: use the plugins from the official marketplace, which install the MCP server together with the skills in the plugin
    $name = 'MCP (Claude Code)'
    $claude = Find-Tool 'claude' @((Join-Path $env:USERPROFILE '.local\bin\claude.exe'))
    if (-not $claude) { Write-Warn "Claude Code is not installed. Skipping."; Add-Result $name 'Skipped' '' ''; return }
    $list = Invoke-McpCommand $claude @('plugin', 'list')
    if ($list.Code -ne 0) { Write-Fail "Claude Code: could not read the plugin list"; Add-Result $name (Get-FailStatus) '' ''; return }
    $todo = @($McpNames | Where-Object { $list.Output -notmatch [regex]::Escape("$_@") })
    if ($todo.Count -eq 0) { Write-Ok "Claude Code already has $($McpNames -join ', ')"; Add-Result $name $StExisting ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    $market = Invoke-McpCommand $claude @('plugin', 'marketplace', 'list')
    if ($market.Output -notmatch 'claude-plugins-official') {
        [void](Invoke-McpCommand $claude @('plugin', 'marketplace', 'add', 'anthropics/claude-plugins-official'))
        if ($script:LastTimedOut) { $stop = $true; $failStatus = Get-FailStatus }
    }
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $r = Invoke-McpCommand $claude @('plugin', 'install', "$n@claude-plugins-official", '--scope', 'user')
        if ($r.Code -eq 0) { Write-Ok "Claude Code: added $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Claude Code: could not add $n" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-CodexMcp {
    $name = 'MCP (Codex)'
    $codex = Find-Tool 'codex' @((Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin\codex.exe'))
    if (-not $codex) { Write-Warn "Codex is not installed. Skipping."; Add-Result $name 'Skipped' '' ''; return }
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $file = Join-Path $codexHome 'config.toml'
    $text = if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllText($file) } else { '' }
    $block = @{
        context7   = "[mcp_servers.context7]`nurl = `"https://mcp.context7.com/mcp`"`n"
        playwright = "[mcp_servers.playwright]`ncommand = `"cmd`"`nargs = [`"/d`", `"/c`", `"npx`", `"-y`", `"@playwright/mcp@latest`", `"--browser`", `"msedge`", `"--isolated`", `"--headless`"]`n"
        github     = "[mcp_servers.github]`nurl = `"https://api.githubcopilot.com/mcp/`"`nbearer_token_env_var = `"$McpTokenVar`"`n"
    }
    if ($text) {
        # Make sure codex can read the existing file first; if it cannot, leave it alone and do not report it as already configured
        $pre = Invoke-McpCommand $codex @('mcp', 'list')
        if ($pre.Code -ne 0) { Write-Fail "Codex cannot read its existing configuration. Nothing was changed: $file"; Add-Result $name (Get-FailStatus) 'Configuration unreadable' ''; return }
    }
    $todo = @($McpNames | Where-Object { $text -notmatch ('(?m)^\s*\[mcp_servers\."?' + $_ + '"?\]') })
    if ($todo.Count -eq 0) { Write-Ok "Codex already has $($McpNames -join ', ')"; Add-Result $name $StExisting ($McpNames -join ', ') ''; return }
    try {
        New-Item -ItemType Directory -Path $codexHome -Force -ErrorAction Stop | Out-Null
        if ($text) { Copy-Item -LiteralPath $file -Destination ("{0}.bak-{1}" -f $file, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force -ErrorAction Stop }
        $new = $text
        if ($new -and -not $new.EndsWith("`n")) { $new += "`n" }
        foreach ($n in $todo) { $new += "`n" + $block[$n] }
        [IO.File]::WriteAllText($file, $new, (New-Object Text.UTF8Encoding $false))
        # Ask codex to read the new file once; restore the original if it cannot
        $check = Invoke-McpCommand $codex @('mcp', 'list')
        if ($check.Code -ne 0) {
            $failStatus = Get-FailStatus
            if ($text) { [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $false)) } else { Remove-Item -LiteralPath $file -Force }
            Write-Fail "Codex could not read the new configuration. Restored the original."
            Add-McpResult $name $todo $todo $failStatus
            return
        }
        Write-Ok "Codex: added $($todo -join ', ')"
        Add-McpResult $name $todo @() ''
    } catch {
        Write-Fail "Codex: could not write the configuration. $($_.Exception.Message)"
        Add-McpResult $name $todo $todo $StFailed
    }
}

function Add-AgyMcp {
    $name = 'MCP (Antigravity)'
    $agy = Find-Tool 'agy' @((Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'))
    if (-not $agy) { Write-Warn "Antigravity is not installed. Skipping."; Add-Result $name 'Skipped' '' ''; return }
    $list = Invoke-McpCommand $agy @('mcp', 'list')
    if ($list.Code -ne 0) { Write-Fail "Antigravity: could not read the MCP list"; Add-Result $name (Get-FailStatus) '' ''; return }
    $todo = @($McpNames | Where-Object { $list.Output -notmatch ('(?m)^\s*' + $_ + '\s') })
    if ($todo.Count -eq 0) { Write-Ok "Antigravity already has $($McpNames -join ', ')"; Add-Result $name $StExisting ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', 'context7', 'https://mcp.context7.com/mcp') }
            'playwright' { @('mcp', 'add', 'playwright', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', 'github', '--', 'cmd', '/d', '/c', 'npx', '-y', 'mcp-remote', 'https://api.githubcopilot.com/mcp/', '--header', ('Authorization:Bearer ${' + $McpTokenVar + '}')) }
        }
        $r = Invoke-McpCommand $agy $a
        if ($r.Code -eq 0) { Write-Ok "Antigravity: added $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Antigravity: could not add $n" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-MuseMcp {
    $name = 'MCP (Muse Code)'
    $muse = Find-Tool 'muse' @((Join-Path $env:LOCALAPPDATA 'Programs\muse\muse.cmd'))
    if (-not $muse) { Write-Warn "Muse Code is not installed. Skipping."; Add-Result $name 'Skipped' '' ''; return }
    $museEnv = @{ MUSE_NO_AUTO_UPDATE = '1'; MUSE_LOGIN = '0' }
    $list = Invoke-McpCommand $muse @('mcp', 'list', '--user', '--json') $museEnv
    if ($list.Code -ne 0) { Write-Fail "Muse Code: could not read the MCP list"; Add-Result $name (Get-FailStatus) '' ''; return }
    try {
        $parsed = $list.Output | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $parsed -or $null -eq $parsed.PSObject.Properties['servers']) { throw 'invalid' }
        $have = @($parsed.servers | ForEach-Object { $_.name })
    } catch {
        Write-Fail "Muse Code: could not read the MCP list"
        Add-Result $name $StFailed '' ''
        return
    }
    $todo = @($McpNames | Where-Object { $have -notcontains $_ })
    if ($todo.Count -eq 0) { Write-Ok "Muse Code already has $($McpNames -join ', ')"; Add-Result $name $StExisting ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', 'context7', '--url', 'https://mcp.context7.com/mcp', '--user') }
            'playwright' { @('mcp', 'add', 'playwright', '--user', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', 'github', '--url', 'https://api.githubcopilot.com/mcp/', '--bearer-token-env-var', $McpTokenVar, '--user') }
        }
        $r = Invoke-McpCommand $muse $a $museEnv
        if ($r.Code -eq 0) { Write-Ok "Muse Code: added $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Muse Code: could not add $n" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-GrokMcp {
    $name = 'MCP (Grok Build)'
    $grok = Find-Tool 'grok' @((Join-Path $env:USERPROFILE '.grok\bin\grok.exe'))
    if (-not $grok) { Write-Warn "Grok Build is not installed. Skipping."; Add-Result $name 'Skipped' '' ''; return }
    # Remove the token variable so grok mcp list --json does not expand the token into stdout; run from $env:USERPROFILE so a project .grok/config.toml cannot shadow user settings
    $grokEnv = @{ $McpTokenVar = $null }
    $grokCwd = $env:USERPROFILE
    $list = Invoke-McpCommand $grok @('mcp', 'list', '--json') $grokEnv $grokCwd
    if ($list.Code -ne 0 -or $list.Error -match 'syntax error|Failed to load config') { Write-Fail "Grok Build: could not read the MCP list"; Add-Result $name (Get-FailStatus) '' ''; return }
    try {
        $raw = $list.Output.Trim()
        if ($raw -eq '[]') {
            $have = @()
        } else {
            if (-not $raw.StartsWith('[')) { throw 'invalid' }
            $parsed = ConvertFrom-Json $raw -ErrorAction Stop
            $have = @($parsed | Where-Object { $_.scope -eq 'user' -and -not $_.source } | ForEach-Object { $_.name })
        }
    } catch {
        Write-Fail "Grok Build: could not read the MCP list"
        Add-Result $name $StFailed '' ''
        return
    }
    $todo = @($McpNames | Where-Object { $have -notcontains $_ })
    if ($todo.Count -eq 0) { Write-Ok "Grok Build already has $($McpNames -join ', ')"; Add-Result $name $StExisting ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', '--scope', 'user', '--transport', 'http', 'context7', 'https://mcp.context7.com/mcp') }
            'playwright' { @('mcp', 'add', '--scope', 'user', 'playwright', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', '--scope', 'user', '--transport', 'http', 'github', 'https://api.githubcopilot.com/mcp/', '-H', ('Authorization: Bearer ${' + $McpTokenVar + '}')) }
        }
        $r = Invoke-McpCommand $grok $a $grokEnv $grokCwd
        if ($r.Code -eq 0) { Write-Ok "Grok Build: added $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Grok Build: could not add $n" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Test-Interactive {
    # Ask questions only when someone is at the console; never with -NoPause or redirected input
    try { return (-not $NoPause -and -not [Console]::IsInputRedirected) } catch { return $false }
}

function Set-McpGitHubToken {
    # GitHub MCP reads its token from this environment variable; if it is missing, offer to save the GitHub CLI token (signing in first if needed)
    $name = 'GitHub MCP token'
    if ([Environment]::GetEnvironmentVariable($McpTokenVar, 'User') -or [Environment]::GetEnvironmentVariable($McpTokenVar, 'Machine')) {
        Write-Ok "GitHub MCP token is already configured"; Add-Result $name $StExisting '' ''; return
    }
    Write-Warn "GitHub MCP needs a token. None is configured."
    $gh = Find-Tool 'gh' @((Join-Path $env:ProgramFiles 'GitHub CLI\gh.exe'))
    if (-not $gh -or -not (Test-Interactive)) {
        Write-Info "Other MCP servers are unaffected. Run this file again later to configure the token."; Add-Hint $script:HintToken; Add-Result $name 'Skipped' '' ''; return
    }
    & $gh auth status --hostname github.com 2>$null | Out-Null
    $loggedIn = ($LASTEXITCODE -eq 0)
    Write-Info "You can save your GitHub CLI (gh) token in the user environment variable $McpTokenVar."
    Write-Info "Any program running under this Windows account could then use your GitHub permissions."
    if (-not $loggedIn) { Write-Info "GitHub CLI is not signed in on this computer. After you enter Y, a browser opens so you can sign in." }
    if ((Read-Host "    Enter Y to enable this or any other key to skip") -notmatch '^[Yy]') {
        Write-Info "Skipped. Other MCP servers are unaffected."; Add-Hint $script:HintToken; Add-Result $name 'Skipped' '' ''; return
    }
    if (-not $loggedIn) { & $gh auth login --hostname github.com --git-protocol https --web }
    $token = [string](& $gh auth token --hostname github.com 2>$null | Select-Object -First 1)
    if (-not $token) { Write-Fail "Token unavailable (the GitHub sign-in did not complete)"; Add-Hint $script:HintToken; Add-Result $name $StFailed '' ''; return }
    [Environment]::SetEnvironmentVariable($McpTokenVar, $token.Trim(), 'User')
    Write-Ok "Configured. Restart your terminal and AI tools."
    Add-Result $name $StInstalled '' ''
}

# ================================================================ Start
$Host.UI.RawUI.WindowTitle = 'AI Dev Environment Setup'
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  AI Development Environment Setup" -ForegroundColor Magenta
Write-Host "  Git / gh / pwsh / Node.js / Python / uv / VS Code" -ForegroundColor Magenta
Write-Host "  Claude Desktop / Claude Code / Codex / Antigravity" -ForegroundColor Magenta
Write-Host "  Muse Code / Grok Build / Tailscale / WSL Ubuntu" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
Write-Info "Log file: $script:LogFile"
if ($Update) { Write-Info "Mode: update (installed tools are reinstalled / updated)" } else { Write-Info "Mode: install (installed tools are skipped)" }

if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Fail "Claude Code and Codex require 64-bit Windows. Aborting."
    if (-not $NoPause) { [void](Read-Host "Press Enter to exit") }
    exit 1
}

Update-SessionPath

# ---------------------------------------------------------------- 0. winget
$needWinget = -not ($SkipGit -and $SkipGh -and $SkipPwsh -and $SkipNode -and $SkipPython -and $SkipVSCode -and $SkipClaudeDesktop -and $SkipTailscale)
if ($needWinget) { [void](Install-WingetIfMissing) }

# ---------------------------------------------------------------- 1. Git
if (-not $SkipGit) {
    Install-WingetTool -Name 'Git' -Title 'Git for Windows (Claude Code needs Git Bash)' -Id 'Git.Git' -Command 'git' `
        -Candidates @("$env:ProgramFiles\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe")
}

# ---------------------------------------------------------------- 2. GitHub CLI
if (-not $SkipGh) {
    Install-WingetTool -Name 'GitHub CLI' -Title 'GitHub CLI (gh) (pull requests, issues)' -Id 'GitHub.cli' -Command 'gh' `
        -Candidates @("$env:ProgramFiles\GitHub CLI\gh.exe", "$env:LOCALAPPDATA\Programs\GitHub CLI\gh.exe")
}

# ---------------------------------------------------------------- 3. PowerShell 7
if (-not $SkipPwsh) {
    Install-WingetTool -Name 'PowerShell 7' -Title 'PowerShell 7 (pwsh)' -Id 'Microsoft.PowerShell' -Command 'pwsh' `
        -Candidates @("$env:ProgramFiles\PowerShell\7\pwsh.exe")
}

# ---------------------------------------------------------------- 4. Node.js
if (-not $SkipNode) {
    Install-WingetTool -Name 'Node.js' -Title 'Node.js LTS' -Id 'OpenJS.NodeJS.LTS' -Command 'node' `
        -Candidates @("$env:ProgramFiles\nodejs\node.exe")
}

# npm global install folder (%APPDATA%\npm)
$npm = Find-Tool 'npm' @("$env:ProgramFiles\nodejs\npm.cmd")
if ($npm) {
    $npmPrefix = (& $npm config get prefix 2>$null | Select-Object -First 1)
    if (-not $npmPrefix) { $npmPrefix = Join-Path $env:APPDATA 'npm' }
    $npmPrefix = ([string]$npmPrefix).Trim()
    if (-not (Test-Path -LiteralPath $npmPrefix)) { New-Item -ItemType Directory -Path $npmPrefix -Force | Out-Null }
    Add-UserPath $npmPrefix
}

# ---------------------------------------------------------------- 5. Python
$python = $null
if (-not $SkipPython) {
    Write-Step "Python $PythonVersion (official Python Install Manager, installed for the current user)"
    $pyStatus = $StExisting
    $managed = Find-ManagedPython $PythonVersion
    $python = if ($managed) { $managed } else { Find-Python }
    if ($python -and -not $Update) {
        Write-Ok "Already installed, skipping"
        # Leave another Python version alone: packages added to it would not follow to the new version
        if (-not $managed) { Add-Hint "This computer already has another Python version ($python); it was left alone. To switch to $PythonVersion, run this again with -Update. Packages you added to the old version are not carried over." }
    } else {
        # 1) Install the Install Manager (provides pymanager and the new py)
        $aliasDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
        $pyMgr = Join-Path $aliasDir 'pymanager.exe'
        if ($Update -or -not (Test-Path -LiteralPath $pyMgr)) { [void](Install-WingetPackage $PythonManagerId 'Python Install Manager') }
        # 2) Install or update the wanted version; it only counts as success if both the exit code and the version reported by python.exe are right
        $code = -1
        $pyCmd = Find-Tool 'pymanager' @($pyMgr, (Join-Path $aliasDir 'py.exe'))
        if ($pyCmd) {
            $pyArgs = @('install', '--yes', '--update', $PythonVersion)
            Write-Info ("$(Split-Path $pyCmd -Leaf) " + ($pyArgs -join ' '))
            $code = Invoke-WithTimeout $pyCmd $pyArgs "Python $PythonVersion"
            Write-Log "py install exit code: $code"
        } else {
            Write-Fail "Python Install Manager not found, cannot install Python $PythonVersion"
        }
        $managed = Find-ManagedPython $PythonVersion
        if ($code -eq 0 -and (Get-ToolVersion $managed) -like "Python $PythonVersion.*") {
            $pyStatus = if (-not $Update -or (Test-UpdateSource $UpdateLists.Python)) { $StInstalled } else { Get-FailStatus }
            $python = $managed
            # 3) Only touch the old setup once the new one works. The old launcher takes over the py command; the official docs also advise removing it
            if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\Python\Launcher\py.exe')) {
                Write-Info "Removing the old Python Launcher (it overrides the Install Manager's py command)"
                [void](Invoke-WithTimeout 'winget.exe' @('uninstall', '--exact', '--id', 'Python.Launcher', '--silent', '--disable-interactivity', '--accept-source-agreements') 'Removing Python Launcher')
                Update-SessionPath
            }
            # Classic Python3xx installs are not removed automatically: they may hold your own packages or be used by virtual environments
            foreach ($d in @(Find-LegacyPythonDirs)) {
                $oldVer = $d.Name -replace '^Python3(\d+)$', '3.$1'
                Write-Warn "The old Python $oldVer is still there: $($d.FullName) ($PythonVersion is the default from now on)"
                $freeze = Join-Path $LogDir ("pip-freeze-{0}-{1}.txt" -f $d.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
                $pkgs = & (Join-Path $d.FullName 'python.exe') -m pip freeze 2>$null
                if ($LASTEXITCODE -eq 0) { Set-Content -LiteralPath $freeze -Value $pkgs -Encoding UTF8; Write-Info "Package list of the old version saved to: $freeze" }
                else { Write-Warn "Could not read the package list of the old version" }
                Add-Hint "The old Python $oldVer is still installed. Once no virtual environment or program uses it, you can remove it in Settings > Apps > Installed apps."
            }
        } else {
            $pyStatus = Get-FailStatus
            if ($pyCmd) { Write-Fail "Python $PythonVersion was not installed correctly (code $code)" }
            if ($python) { Write-Warn "Keeping the existing Python: $python" }
        }
    }
    if ($python) {
        $pyDir = Split-Path $python -Parent
        $pyScripts = Join-Path $pyDir 'Scripts'
        $pyBin = $pyDir
        $isManaged = (Split-Path $pyDir -Leaf) -like 'pythoncore-*'
        if ($isManaged) {
            # python / python3 / pip live in Python\bin; Scripts holds pip-installed commands and does not exist right after installing, so create it before adding it to PATH
            $mgrBin = Join-Path $env:LOCALAPPDATA 'Python\bin'
            if (Test-Path -LiteralPath $mgrBin) { $pyBin = $mgrBin }
            if (-not (Test-Path -LiteralPath $pyScripts)) { New-Item -ItemType Directory -Path $pyScripts -Force | Out-Null }
        }
        # Put them at the front of the user PATH, before classic Python3xx folders and the Store stub in WindowsApps
        Add-UserPath $pyScripts -Prepend
        Add-UserPath $pyBin -Prepend
        if ($isManaged) {
            Test-PathWinner 'python' $pyBin
            # winget mistakes the Install Manager version for Python.Python.3.13 and offers an upgrade; pin it so "winget upgrade --all" does not bring the classic version back
            if (Test-Winget) {
                $pins = (& winget.exe pin list --accept-source-agreements 2>$null) -join "`n"
                if ($pins -notmatch 'Python\.Python\.3\.13') {
                    & winget.exe pin add --exact --id Python.Python.3.13 --source winget --blocking --accept-source-agreements 2>&1 | Out-Null
                    Write-Log "winget pin add Python.Python.3.13 exit code: $LASTEXITCODE"
                }
            }
        }
        $v = Get-ToolVersion $python; Write-ToolVersion $pyStatus $v
        $pipV = ''
        try { $pipV = (& $python -m pip --version 2>$null | Select-Object -First 1) } catch { }
        if ($pipV) { Write-Ok ([string]$pipV -replace ' from .*$', '') } else { Write-Warn "pip could not be run" }
        Add-Result 'Python' $pyStatus $v $python
    } else {
        Write-Fail "python.exe not found"
        Add-Result 'Python' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 5b. Python packages
if (-not $SkipPyPackages) {
    Write-Step "Python packages ($($PythonPackages -join ', '))"
    if (-not $python) { $python = Find-Python }   # use the same Python as the previous step so packages do not end up in another version
    foreach ($pkg in $PythonPackages) {
        $script:LastTimedOut = $false
        if (-not $python) { Write-Fail "Python not found, cannot install packages"; Add-Result $pkg (Get-FailStatus) '' ''; continue }
        $status = $StExisting
        $v = Get-PyPackageVersion $python $pkg
        if ($v -and -not $Update) {
            Write-Ok "$pkg Already installed, skipping"
        } else {
            $code = Invoke-WithTimeout $python @('-m', 'pip', 'install', '--upgrade', '--disable-pip-version-check', $pkg) "pip install $pkg"
            $old = $v; $v = Get-PyPackageVersion $python $pkg
            if ($code -ne 0) { $status = Get-FailStatus; if (-not $script:LastTimedOut) { Write-Fail "pip install $pkg failed (code $code)" } }
            elseif ($old -and $v -eq $old -and -not (Test-UpdateSource $UpdateLists.PyPI)) { $status = Get-FailStatus }
            else { $status = $StInstalled }
        }
        if ($v) { Write-ToolVersion $status "$pkg $v"; Add-Result $pkg $status $v $python } else { Add-Result $pkg (Get-FailStatus) '' '' }
    }
}

# ---------------------------------------------------------------- 6. uv
if (-not $SkipUv) {
    Write-Step "uv (Python package / virtual environment manager; MCP servers often run via uvx)"
    $uvBin = Join-Path $env:USERPROFILE '.local\bin'
    $uv = Find-Tool 'uv' @((Join-Path $uvBin 'uv.exe'))
    $status = $StExisting
    if ($uv -and -not $Update) {
        Write-Ok "Already installed, skipping"
    } else {
        $code = Invoke-RemoteInstaller $InstallerUrls.Uv
        if ($code -eq 0) { $status = $StInstalled } else { $status = Get-FailStatus; Write-Warn "uv installer returned code $code" }
        Update-SessionPath
    }
    $uv = Find-Tool 'uv' @((Join-Path $uvBin 'uv.exe'))
    if ($uv) {
        Add-UserPath (Split-Path $uv -Parent)
        $v = Get-ToolVersion $uv; Write-ToolVersion $status $v
        Add-Result 'uv' $status $v $uv
    } else {
        Write-Fail "uv.exe not found"
        Add-Result 'uv' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 7. VS Code
if (-not $SkipVSCode) {
    Install-WingetTool -Name 'VS Code' -Title 'Visual Studio Code (installed for the current user)' -Id 'Microsoft.VisualStudioCode' -Command 'code' -Scope 'user' `
        -Candidates @("$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd", "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd")
}

# ---------------------------------------------------------------- 7b. Claude Desktop
if (-not $SkipClaudeDesktop) {
    Write-Step "Claude Desktop"
    $desktop = Find-ClaudeDesktop
    if ($desktop) {
        Write-Ok "Already installed, skipping (Claude Desktop updates itself)"
        Add-Result 'Claude Desktop' $StExisting $desktop.Version $desktop.Location
    } elseif (Install-WingetPackage 'Anthropic.Claude' 'Claude Desktop') {
        $desktop = Find-ClaudeDesktop
        if ($desktop) { Write-Ok "Claude Desktop $($desktop.Version)"; Add-Result 'Claude Desktop' $StInstalled $desktop.Version $desktop.Location }
        else { Write-Warn "The installer ran, but Claude Desktop is not detected yet"; Add-Result 'Claude Desktop' $StInstalled '' '' }
    } else {
        Add-Result 'Claude Desktop' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 7c. Tailscale
if (-not $SkipTailscale) {
    $hadTailscale = [bool](Find-Tool 'tailscale' @("$env:ProgramFiles\Tailscale\tailscale.exe"))
    Install-WingetTool -Name 'Tailscale' -Title 'Tailscale (needs UAC)' -Id 'Tailscale.Tailscale' -Command 'tailscale' `
        -Candidates @("$env:ProgramFiles\Tailscale\tailscale.exe")
    if (-not $hadTailscale -and (Find-Tool 'tailscale' @("$env:ProgramFiles\Tailscale\tailscale.exe"))) { Add-Hint "First time with Tailscale: open Tailscale from the Start menu, then sign in from its taskbar icon." }
}

# ---------------------------------------------------------------- 8. Claude Code
if (-not $SkipClaude) {
    Write-Step "Claude Code CLI"
    $claudeBin = Join-Path $env:USERPROFILE '.local\bin'
    $claude = Find-Tool 'claude' @((Join-Path $claudeBin 'claude.exe'))
    $status = $StExisting
    if ($claude -and -not $Update) {
        Write-Ok "Already installed, skipping"
    } else {
        $code = Invoke-RemoteInstaller $InstallerUrls.Claude 'latest'
        if ($code -eq 0) { $status = $StInstalled } else { $status = Get-FailStatus; Write-Warn "Claude Code installer returned code $code" }
    }
    Add-UserPath $claudeBin
    $claude = Find-Tool 'claude' @((Join-Path $claudeBin 'claude.exe'))
    if ($claude) {
        $v = Get-ToolVersion $claude; Write-ToolVersion $status "claude $v"
        Add-Result 'Claude Code' $status $v $claude
    } else {
        Write-Fail "claude.exe not found"
        Add-Result 'Claude Code' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 9. Codex
if (-not $SkipCodex) {
    Write-Step "OpenAI Codex CLI"
    $codexStandaloneBin = Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin'
    $codexExe = Join-Path $codexStandaloneBin 'codex.exe'
    $codex = Find-Tool 'codex' @($codexExe)
    $status = $StExisting
    if ($codex -and -not $Update) {
        Write-Ok "Already installed, skipping"
    } else {
        # Prefer the official standalone build: versions are kept side by side and switched via a junction, and "codex update" recognizes it.
        # npm is only a fallback; the winget package is not used (OpenAI.Codex gets mixed up with the ChatGPT desktop MSIX, and "codex update" does not recognize it)
        # CODEX_NON_INTERACTIVE: the official installer ends with "Start Codex now?"; in non-interactive mode Read-Host fails there and it returns 1 even though the install worked
        $env:CODEX_NON_INTERACTIVE = '1'
        $code = Invoke-RemoteInstaller $InstallerUrls.Codex -PreferPwsh
        Remove-Item Env:CODEX_NON_INTERACTIVE -ErrorAction SilentlyContinue
        if ($code -eq 0 -and (Get-ToolVersion $codexExe)) {
            $status = "$StInstalled (standalone)"
            Add-UserPath $codexStandaloneBin -Prepend
            Test-PathWinner 'codex' $codexStandaloneBin
            if ($npmPrefix -and (Test-Path -LiteralPath (Join-Path $npmPrefix 'codex.cmd'))) {
                Add-Hint "The npm version of Codex is still installed, but the standalone version is used now. To remove the old one, run: npm uninstall -g @openai/codex"
            }
        } else {
            $status = Get-FailStatus
            Write-Warn "The official Codex installer did not succeed (code $code)"
            if ($npm -and -not (Test-Path -LiteralPath $codexExe)) {
                Write-Info "Falling back to npm install -g @openai/codex@latest"
                $npmCode = Invoke-WithTimeout $npm @('install', '-g', '@openai/codex@latest') 'npm install Codex'
                if ($npmCode -eq 0) { $status = "$StInstalled (npm)" } else { $status = Get-FailStatus; Write-Warn "npm install failed (code $npmCode)" }
            }
            Update-SessionPath
        }
    }
    if (Test-Path -LiteralPath $codexStandaloneBin) { Add-UserPath $codexStandaloneBin }
    $codex = Find-Tool 'codex' @($codexExe)
    if ($codex) {
        $v = Get-ToolVersion $codex; Write-ToolVersion $status "codex $v"
        Add-Result 'Codex CLI' $status $v $codex
    } else {
        Write-Fail "codex not found"
        Add-Result 'Codex CLI' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 10. Antigravity CLI
if (-not $SkipAntigravity) {
    Write-Step "Google Antigravity CLI (agy)"
    $agyBin = Join-Path $env:LOCALAPPDATA 'agy\bin'
    $agyExe = Join-Path $agyBin 'agy.exe'
    $agy = Find-Tool 'agy' @($agyExe)
    $status = $StExisting
    if ($agy -and -not $Update) {
        Write-Ok "Already installed, skipping (agy updates itself in the background)"
    } else {
        # The official installer does not reinstall over an existing file, so rename the old one first (works even while it is running) and put it back if the install fails
        $agyOld = "$agyExe.old"; $moved = $false; $code = -1
        try {
            if (Test-Path -LiteralPath $agyExe) { Move-Item -LiteralPath $agyExe -Destination $agyOld -Force -ErrorAction Stop; $moved = $true }
            $code = Invoke-RemoteInstaller $InstallerUrls.Antigravity
            if ($code -ne 0) { Write-Warn "Antigravity CLI installer returned code $code" }
        } catch { Write-Warn "Cannot move the old agy.exe; close any running agy and try again: $($_.Exception.Message)" }
        if ($code -eq 0 -and (Test-Path -LiteralPath $agyExe)) {
            $status = $StInstalled
            Remove-Item -LiteralPath $agyOld -Force -ErrorAction SilentlyContinue   # cannot be deleted while still running; the next update cleans it up
        } else {
            $status = Get-FailStatus
            if ((Test-Path -LiteralPath $agyOld) -and ($moved -or -not (Test-Path -LiteralPath $agyExe))) { Move-Item -LiteralPath $agyOld -Destination $agyExe -Force -ErrorAction SilentlyContinue }
        }
    }
    Add-UserPath $agyBin
    $agy = Find-Tool 'agy' @($agyExe)
    if ($agy) {
        $v = Get-ToolVersion $agy; Write-ToolVersion $status "agy $v"
        Add-Result 'Antigravity CLI' $status $v $agy
    } else {
        Write-Fail "agy.exe not found"
        Add-Result 'Antigravity CLI' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 10a. Muse Code / Grok Build
if (-not $SkipMuse) {
    Write-Step "Meta Muse Code CLI (muse)"
    $museBin = Join-Path $env:LOCALAPPDATA 'Programs\muse'
    $museCmd = Join-Path $museBin 'muse.cmd'
    $muse = Find-Tool 'muse' @($museCmd)
    $status = $StExisting
    if (-not $muse -or $Update) {
        # MUSE_LOGIN=0: if the download is refused, report a failure instead of waiting for a sign-in
        # MUSE_NO_MODIFY_PATH: Add-UserPath writes PATH; the official installer would expand existing %VAR% entries
        $prevLogin = $env:MUSE_LOGIN; $prevModifyPath = $env:MUSE_NO_MODIFY_PATH
        try {
            $env:MUSE_LOGIN = '0'; $env:MUSE_NO_MODIFY_PATH = '1'
            $code = Invoke-RemoteInstaller $InstallerUrls.Muse
        } finally {
            $env:MUSE_LOGIN = $prevLogin; $env:MUSE_NO_MODIFY_PATH = $prevModifyPath
        }
        if ($code -eq 0) { $status = $StInstalled } else { $status = Get-FailStatus; Write-Warn "Muse Code installer returned code $code" }
    }
    if (Test-Path -LiteralPath $museCmd) { Add-UserPath $museBin }
    $muse = Find-Tool 'muse' @($museCmd)
    $v = Get-VerifiedCliVersion $muse 'muse([ -]code)?' @{ MUSE_NO_AUTO_UPDATE = '1'; MUSE_LOGIN = '0' }
    if ($v) {
        if ($muse -eq $museCmd) { Test-PathWinner 'muse' $museBin }
        Write-ToolVersion $status $v
        Add-Result 'Muse Code' $status $v $muse
    } else {
        Write-Fail "Could not verify Muse Code. Check muse --version and PATH."
        Add-Result 'Muse Code' (Get-FailStatus) '' $muse
    }
}

if (-not $SkipGrok) {
    Write-Step "xAI Grok Build CLI (grok)"
    $grokBin = Join-Path $env:USERPROFILE '.grok\bin'
    $grokExe = Join-Path $grokBin 'grok.exe'
    $grok = Find-Tool 'grok' @($grokExe)
    $status = $StExisting
    if (-not $grok -or $Update) {
        # Add PATH first. The official installer leaves PATH alone when the entry exists (it would expand existing %VAR% entries)
        try { [void][IO.Directory]::CreateDirectory($grokBin) } catch { }
        Add-UserPath $grokBin
        $code = Invoke-RemoteInstaller $InstallerUrls.Grok
        if ($code -eq 0) { $status = $StInstalled } else { $status = Get-FailStatus; Write-Warn "Grok Build installer returned code $code" }
    }
    if (Test-Path -LiteralPath $grokExe) { Add-UserPath $grokBin }
    $grok = Find-Tool 'grok' @($grokExe)
    $v = Get-VerifiedCliVersion $grok 'grok([ -]build)?'
    if ($v) {
        if ($grok -eq $grokExe) { Test-PathWinner 'grok' $grokBin }
        Write-ToolVersion $status $v
        Add-Result 'Grok Build' $status $v $grok
    } else {
        Write-Fail "Could not verify Grok Build. Check grok --version and PATH."
        Add-Result 'Grok Build' (Get-FailStatus) '' $grok
    }
}

# ---------------------------------------------------------------- 10b. WSL + Ubuntu
if (-not $SkipWsl) {
    Write-Step "WSL + Ubuntu (needs UAC and a restart)"
    $distro = Find-UbuntuDistro
    if ($distro) {
        Write-Ok "Already installed, skipping"
        Add-Result 'WSL Ubuntu' $StExisting '' $distro
    } elseif ([Environment]::OSVersion.Version.Build -lt 19041) {
        Write-Warn "This Windows version is too old (Windows 10 2004 or later is required), skipping"
        Add-Result 'WSL Ubuntu' 'Skipped' '' ''
    } else {
        Write-Info "Running as administrator: wsl --install -d Ubuntu --no-launch"
        $code = -1
        try {
            $p = Start-Process -FilePath 'wsl.exe' -ArgumentList '--install -d Ubuntu --no-launch' -Verb RunAs -PassThru -ErrorAction Stop
            [void]$p.Handle
            if ($p.WaitForExit($TimeoutMinutes * 60 * 1000)) { $code = [int]$p.ExitCode }
            else { $script:LastTimedOut = $true; Write-Fail "The WSL installation did not finish within $TimeoutMinutes minutes; continuing with the next step" }
        } catch {
            Write-Fail "Could not start the WSL installation (was UAC declined?): $($_.Exception.Message)"
            Add-Hint $script:HintUac
        }
        Write-Log "wsl --install exit code: $code"
        $distro = Find-UbuntuDistro
        if ($distro) {
            Write-Ok $distro
            Add-Hint "First use of Ubuntu: open Ubuntu from the Start menu and create a user name and password."
            Add-Result 'WSL Ubuntu' $StInstalled '' $distro
        } elseif ($code -in @(0, 3010, 1641)) {
            Write-Warn "WSL is installed. Restart, then run this again to make sure Ubuntu is installed"
            Add-Hint $script:HintReboot
            Add-Hint "First use of Ubuntu: open Ubuntu from the Start menu and create a user name and password."
            Add-Result 'WSL Ubuntu' 'Restart needed' '' ''
        } else {
            if ($code -ne -1) { Write-Fail "WSL installation failed (code $code)" }
            Add-Result 'WSL Ubuntu' (Get-FailStatus) '' ''
        }
    }
}

# ---------------------------------------------------------------- 11. PowerShell execution policy
Write-Step "PowerShell execution policy (lets npm's .ps1 commands run)"
try {
    $policies = @{}
    foreach ($p in Get-ExecutionPolicy -List) { $policies["$($p.Scope)"] = "$($p.ExecutionPolicy)" }
    if ($policies['MachinePolicy'] -ne 'Undefined' -or $policies['UserPolicy'] -ne 'Undefined') {
        Write-Warn "Execution policy is managed by Group Policy (MachinePolicy=$($policies['MachinePolicy']), UserPolicy=$($policies['UserPolicy'])); not changing it"
    } else {
        $cu = $policies['CurrentUser']; $lm = $policies['LocalMachine']
        $effective = if ($cu -ne 'Undefined') { $cu } elseif ($lm -ne 'Undefined') { $lm } else { 'Restricted' }
        if ($effective -in @('Restricted', 'AllSigned')) {
            # When this program runs with -ExecutionPolicy Bypass, Set-ExecutionPolicy writes the value but throws an
            # "overridden by a more specific scope" Security error, so check the value actually written instead
            try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Log "Set-ExecutionPolicy: $($_.Exception.Message)" }
            $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
            if ($now -eq 'RemoteSigned') { Write-Ok "Set CurrentUser execution policy to RemoteSigned (was $effective)" }
            else { Write-Warn "Could not set the execution policy (CurrentUser is now $now)" }
        } else {
            Write-Ok "Currently $effective; no change needed"
        }
    }
} catch {
    Write-Warn "Could not set the execution policy: $($_.Exception.Message)"
}

# ---------------------------------------------------------------- 12. MCP
if (-not $SkipMcp) {
    Write-Step "Configure MCP servers (context7, playwright, github)"
    Update-SessionPath
    if (-not (Find-Tool 'npx' @((Join-Path $env:ProgramFiles 'nodejs\npx.cmd')))) { Write-Warn "Node.js is missing. Playwright, and GitHub on Antigravity, will not start without it" }
    Add-ClaudeMcp
    Add-CodexMcp
    Add-AgyMcp
    Add-MuseMcp
    Add-GrokMcp
    Set-McpGitHubToken
}

# ---------------------------------------------------------------- Finish
Send-EnvironmentChange

Write-Host ""
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  Results" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
$table = $script:Results | Format-Table -AutoSize -Wrap | Out-String -Width 200
Write-Host $table
Write-Log $table

$failed = @($script:Results | Where-Object { $_.Status -in @($StFailed, $StTimedOut) })
if ($failed.Count -gt 0) {
    Write-Host "$($failed.Count) item(s) failed or timed out. See the log file for details: $script:LogFile" -ForegroundColor Red
} else {
    Write-Host "All done!" -ForegroundColor Green
}
if ($script:Hints.Count -gt 0) {
    Write-Host ""
    if ($failed.Count -gt 0) { Write-Host "What to do:" -ForegroundColor Yellow } else { Write-Host "Notes:" -ForegroundColor Yellow }
    foreach ($h in $script:Hints) { Write-Host "  - $h" -ForegroundColor Yellow; Write-Log "HINT: $h" }
}
if ($failed.Count -gt 0) {
    $again = if ($Update) { 'Then run this again with -Update; without it, old versions that were not updated are simply skipped.' } else { 'Then run this again; items that are already installed are skipped.' }
    Write-Host "  - $again" -ForegroundColor Yellow
}
Write-Host ""
Write-Host "Next steps:" -ForegroundColor Cyan
Write-Host "  1. Close and reopen your terminal so the new PATH takes effect"
Write-Host "  2. Run claude, codex, agy, muse and grok once each to sign in"
Write-Host "  3. In Claude Code, run /mcp to sign in to the MCP servers that need it"
Write-Host ""

if (-not $NoPause) { [void](Read-Host "Press Enter to exit") }
if ($failed.Count -gt 0) { exit 1 } else { exit 0 }
