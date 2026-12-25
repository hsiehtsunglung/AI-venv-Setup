#Requires -Version 5.1
<#
.SYNOPSIS
    全自動安裝 AI 開發環境：Git、GitHub CLI、PowerShell 7、Node.js LTS、Python 3.14（官方 Install Manager，含 markdown、pypdf、PySide6）、uv、VS Code、
    Claude Desktop、Tailscale、WSL + Ubuntu、Claude Code CLI、OpenAI Codex CLI、Google Antigravity CLI (agy)、
    Meta Muse Code (muse)、xAI Grok Build (grok)，自動加入 PATH，並替 Claude Code、Codex、Antigravity、Muse Code、Grok Build 接上 MCP（context7、playwright、github）。

.DESCRIPTION
    - 以「目前使用者」身分執行即可，不需要系統管理員權限（winget 安裝 Git / gh / PowerShell 7 / Node.js / Tailscale 時若需要，會自行跳出 UAC）。
    - 已安裝的工具會自動略過；加上 -Update 會重新安裝 / 更新到最新版。
    - 電腦上已有別版 Python 時不會更換；加上 -Update 才會換成 3.14（舊版保留，裡面的套件不會自動搬過去）。
    - 安裝目錄會寫入「使用者 PATH」（保留 %VAR% 格式），並通知系統環境變數已變更。
    - 執行紀錄存放在 %TEMP%\DevEnvSetup-<時間>.log

.EXAMPLE
    .\Setup-DevEnv.ps1
    .\Setup-DevEnv.ps1 -Update
    .\Setup-DevEnv.ps1 -SkipAntigravity -NoPause
#>
[CmdletBinding()]
param(
    [switch]$Update,          # 已安裝的工具也重新安裝 / 更新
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
    [switch]$NoPause,         # 結束時不等待按鍵（給自動化流程用）
    [string]$LogDir = $env:TEMP,  # 紀錄檔存放目錄（沙箱測試時指向對應到主機的資料夾）
    [ValidateRange(1, 240)]
    [int]$TimeoutMinutes = 15     # 每個安裝步驟的逾時（分鐘），超過就中止該步驟並繼續下一個
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------- 基本設定
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
# 從 PowerShell 7 視窗啟動時會繼承 7 版的模組路徑，Windows PowerShell 5.1 載入後會失敗（例如 Get-ExecutionPolicy），先移除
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
$PythonManagerId = 'Python.PythonInstallManager'   # 官方 Python Install Manager（py install / py list）
$PythonVersion   = '3.14'
$PythonPackages  = @('markdown', 'pypdf', 'PySide6')  # markdown/pypdf：轉 PDF 用、PySide6：視窗程式用
$UpdateLists = @{   # 各工具用來判斷有沒有新版的清單，-Update 時要確認連得到
    Winget = 'https://cdn.winget.microsoft.com/cache/source2.msix'
    Python = 'https://www.python.org/ftp/python/index-windows.json'
    PyPI   = 'https://pypi.org/simple/pip/'
}

# ---------------------------------------------------------------- 輸出 / 紀錄
function Write-Log([string]$Text) {
    try { Add-Content -LiteralPath $script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Text) -Encoding UTF8 } catch { }
}
function Write-Step([string]$Text) { $script:LastTimedOut = $false; Write-Host "";Write-Host "==> $Text" -ForegroundColor Cyan; Write-Log "==> $Text" }
function Write-Info([string]$Text) { Write-Host "    $Text" -ForegroundColor Gray; Write-Log "    $Text" }
function Write-Ok([string]$Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green; Write-Log "[OK] $Text" }
function Write-Warn([string]$Text) { Write-Host "    [!]  $Text" -ForegroundColor Yellow; Write-Log "[WARN] $Text" }
function Write-Fail([string]$Text) { Write-Host "    [X]  $Text" -ForegroundColor Red; Write-Log "[FAIL] $Text" }

function Add-Result([string]$Name, [string]$Status, [string]$Version, [string]$Location) {
    $script:Results.Add([pscustomobject]@{ '工具' = $Name; '狀態' = $Status; '版本' = $Version; '位置' = $Location })
}

function Write-ToolVersion([string]$Status, [string]$Text) {
    # 安裝或更新沒有成功、只是原有的版本還在時，不要顯示成 OK
    if ($Status -in @('失敗', '逾時')) { Write-Warn "沒有安裝或更新成功，目前的版本：$Text" } else { Write-Ok $Text }
}

# ---------------------------------------------------------------- PATH 處理
function Get-NormalizedPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    return ([Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))).TrimEnd('\').ToLowerInvariant()
}

function Update-SessionPath {
    # 以登錄檔中的「系統 + 使用者」PATH 重建目前工作階段的 PATH，並保留原本工作階段中額外的項目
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
    # -Prepend：放在使用者 PATH 最前面（Python 需要排在 WindowsApps 的 Microsoft Store 假 python.exe 之前）
    if ([string]::IsNullOrWhiteSpace($Dir)) { return }
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        Write-Warn "目錄不存在，暫不加入 PATH：$Dir"
        return
    }
    $target = Get-NormalizedPath $Dir
    $regKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $raw = [string]$regKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $entries = @($raw -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $exists = $false
        foreach ($e in $entries) { if ((Get-NormalizedPath $e) -eq $target) { $exists = $true; break } }
        # 已在系統 PATH 中（例如 Git、Node.js 安裝程式寫入的）就不重複加入使用者 PATH
        $inMachine = $false
        foreach ($e in ([string][Environment]::GetEnvironmentVariable('Path', 'Machine')) -split ';') {
            if ((Get-NormalizedPath $e) -eq $target) { $inMachine = $true; break }
        }
        if ($inMachine -and -not $exists) {
            Write-Info "系統 PATH 已包含：$Dir"
        } elseif ($exists) {
            Write-Info "PATH 已包含：$Dir"
        } else {
            if ($Prepend) { $newValue = (@($Dir) + $entries) -join ';' } else { $newValue = (@($entries) + $Dir) -join ';' }
            # 以 REG_EXPAND_SZ 寫回，避免破壞既有的 %VAR% 項目
            $regKey.SetValue('Path', $newValue, [Microsoft.Win32.RegistryValueKind]::ExpandString)
            $script:PathAdded = $true
            Write-Ok "已加入使用者 PATH：$Dir"
        }
    } finally {
        $regKey.Close()
    }
    # 目前工作階段立即生效
    $inSession = $false
    foreach ($p in $env:Path -split ';') { if ((Get-NormalizedPath $p) -eq $target) { $inSession = $true; break } }
    if (-not $inSession) { $env:Path = "$Dir;$env:Path" }
}

function Send-EnvironmentChange {
    # 廣播 WM_SETTINGCHANGE，讓檔案總管與之後開啟的終端機讀到新的 PATH
    try {
        if (-not ('DevEnvSetup.NativeMethods' -as [type])) {
            Add-Type -Namespace DevEnvSetup -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
        }
        $result = [UIntPtr]::Zero
        [void][DevEnvSetup.NativeMethods]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
        Write-Info "已通知系統環境變數變更"
    } catch {
        Write-Warn "無法廣播環境變數變更（登出再登入即可生效）：$($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------- 工具函式
function Find-Tool([string]$Name, [string[]]$Candidates = @()) {
    # 優先找 .exe / .cmd，避免 .ps1 shim 受執行原則影響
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
    # 即使舊版還能查到版本，也要保留安裝時的逾時狀態。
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
    # 確認新開的終端機會執行到剛裝好的那一份：系統 PATH 排在使用者 PATH 前面，可能有另一份搶先
    Update-SessionPath
    $first = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($first -and (Get-NormalizedPath (Split-Path $first.Source -Parent)) -ne (Get-NormalizedPath $ExpectedDir)) {
        Write-Warn "輸入 $Name 會先執行到另一份：$($first.Source)"
        Add-Hint "PATH 裡有另一份 $Name 排在前面（$($first.Source)），請移除它，或把 $ExpectedDir 移到它前面。"
    }
}

$script:LastTimedOut = $false
$script:TimeoutExitCode = 258   # WAIT_TIMEOUT

function Invoke-WithTimeout {
    # 執行外部程式並等待；超過 $TimeoutMinutes 就終止整個行程樹（含它叫起來的安裝程式），回傳 258
    param([string]$FilePath, [string[]]$ArgumentList = @(), [string]$Label)
    $script:LastTimedOut = $false
    $argLine = (@($ArgumentList) | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
    Write-Log ("RUN ({0} 分鐘逾時): {1} {2}" -f $TimeoutMinutes, $FilePath, ($argLine -replace '-EncodedCommand \S+', '-EncodedCommand <...>'))
    try {
        if ($argLine) { $p = Start-Process -FilePath $FilePath -ArgumentList $argLine -NoNewWindow -PassThru -ErrorAction Stop }
        else          { $p = Start-Process -FilePath $FilePath -NoNewWindow -PassThru -ErrorAction Stop }
    } catch {
        Write-Fail "無法啟動 ${Label}：$($_.Exception.Message)"
        return -1
    }
    [void]$p.Handle   # 先取得 handle，結束後才讀得到 ExitCode
    if (-not $p.WaitForExit($TimeoutMinutes * 60 * 1000)) {
        $script:LastTimedOut = $true
        & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
        Write-Fail "$Label 超過 $TimeoutMinutes 分鐘沒有完成，已中止並跳過（常見原因：UAC 視窗或安裝程式視窗在等待回應）"
        return $script:TimeoutExitCode
    }
    $p.WaitForExit()
    return [int]$p.ExitCode
}

function Invoke-PowerShellChild([string]$Command, [string]$Label, [switch]$PreferPwsh) {
    # 在獨立的 PowerShell 子行程執行（用 -EncodedCommand 避免引號問題，腳本中的 exit 也不會結束本程式）
    # -PreferPwsh：有 PowerShell 7 就用 7 跑（例如 Codex 的 install.ps1 在 5.1 的 StrictMode 下讀不到 OSArchitecture）
    Write-Log "CMD: $Command"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $shell = 'powershell.exe'
    if ($PreferPwsh) { $pw = Find-Tool 'pwsh' @("$env:ProgramFiles\PowerShell\7\pwsh.exe"); if ($pw) { $shell = $pw } }
    return (Invoke-WithTimeout $shell @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) $Label)
}

function Get-FailStatus {
    if ($script:LastTimedOut) { return '逾時' } else { return '失敗' }
}

function Test-UpdateSource([string]$Url) {
    # winget、pymanager、pip 連不上更新清單時，只會用手上的舊資料說「已是最新版」並回報成功，所以要自己確認連得到
    try { [void](Invoke-WebRequest -UseBasicParsing -Method Head -Uri $Url -TimeoutSec 30 -ErrorAction Stop); return $true }
    catch { Write-Fail "連不上更新清單，無法確認是不是最新版：$Url"; Write-Log $_.Exception.Message; return $false }
}

# 結束時列出的處理建議（同一則只列一次）
$script:Hints = New-Object System.Collections.Generic.List[string]
function Add-Hint([string]$Text) { if (-not $script:Hints.Contains($Text)) { $script:Hints.Add($Text) } }

$script:HintUac     = '安裝過程會跳出「使用者帳戶控制 (UAC)」視窗，請留在電腦前按「是」；按「否」或太久沒回應，該項目就會被取消。'
$script:HintMsiBusy = '有其他安裝程式卡在背景（常見原因：前一次的安裝在等 UAC 時被中止）。請重新開機後再執行一次，已裝好的會自動略過。'
$script:HintReboot  = '有安裝項目需要重新開機才能完成，請重新開機後再執行一次。'
$script:HintTech    = '有工具的新版換了安裝格式，沒辦法直接升級。請到「設定 > 應用程式 > 已安裝的應用程式」移除舊版，再執行一次。'
$script:HintToken   = 'github MCP 還沒有 token，要用時再執行一次這個程式，在詢問時輸入 Y（需要 GitHub 帳號）。其他 MCP 不受影響。'

function Get-WingetErrorText([int]$Code) {
    # winget 常見結束代碼（https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md）
    switch ($Code) {
        -1978334974 { Add-Hint $script:HintMsiBusy; return '另一個安裝程式正在執行（0x8A150102）' }
        -1978334964 { Add-Hint $script:HintUac;     return '安裝被取消，通常是 UAC 視窗按了「否」或沒有回應（0x8A15010C）' }
        -1978334967 { Add-Hint $script:HintReboot;  return '需要重新開機才能完成（0x8A150109）' }
        -1978334966 { Add-Hint $script:HintReboot;  return '需要先重新開機才能安裝（0x8A15010A）' }
        -1978334975 { return '程式正在使用中，請先關閉該程式（0x8A150101）' }
        -1978334973 { return '檔案正在使用中，請關閉相關程式（0x8A150103）' }
        -1978334971 { return '磁碟空間不足（0x8A150105）' }
        -1978334969 { return '網路連線失敗（0x8A150107）' }
        -1978334961 { return '被系統原則封鎖（0x8A15010F）' }
        -1978335215 { return '安裝檔雜湊值不符，請稍後再試（0x8A150011）' }
        -1978335212 { return '找不到適合這台電腦的安裝檔（0x8A150014）' }
        -1978335090 { Add-Hint $script:HintTech;    return '新版換了安裝格式，沒辦法直接升級（0x8A15008E）' }
        default     { return ('代碼 {0} / 0x{1:X8}' -f $Code, $Code) }
    }
}

function Test-MsiBusy {
    # Windows Installer 執行安裝時會持有 Global\_MSIExecute；存在（或無權限開啟）就代表有 MSI 安裝正在進行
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
    Write-Warn "偵測到其他安裝程式正在執行，最多等待 $MaxMinutes 分鐘..."
    $deadline = (Get-Date).AddMinutes($MaxMinutes)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 10
        if (-not (Test-MsiBusy)) { Write-Info "其他安裝已結束，繼續"; return $true }
    }
    Write-Warn "其他安裝程式仍在執行"
    Add-Hint $script:HintMsiBusy
    return $false
}

function Invoke-RemoteInstaller([string]$Url, [string]$Arguments = '', [switch]$PreferPwsh) {
    $cmd = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; " +
           "`$ProgressPreference = 'SilentlyContinue'; " +
           "& ([scriptblock]::Create((Invoke-RestMethod -UseBasicParsing '$Url'))) $Arguments"
    Write-Info "執行官方安裝程式：$Url"
    $code = Invoke-PowerShellChild $cmd $Url -PreferPwsh:$PreferPwsh
    Write-Log "Exit code: $code"
    return $code
}

function Find-ManagedPython([string]$Version = '') {
    # Python Install Manager 裝的 python.exe：%LOCALAPPDATA%\Python\pythoncore-3.xx-64（ARM 電腦是 -arm64）
    # 有指定版本就只找那一版，沒指定就取版本最新的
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
    # 舊式安裝（winget Python.Python.3.xx / python.org 安裝檔）：%LOCALAPPDATA%\Programs\Python\Python3xx
    $root = Join-Path $env:LOCALAPPDATA 'Programs\Python'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    return @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^Python3\d+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'python.exe')) })
}

function Find-Python {
    # 找真正的 python.exe：先看 Install Manager，再看舊式標準安裝目錄（版本新的優先），再查 PATH；
    # 排除 WindowsApps 底下的 Microsoft Store 假 python.exe（執行它只會開啟商店）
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
    # Windows 沙箱、LTSC 或精簡版 Windows 沒有 winget：用微軟官方 Microsoft.WinGet.Client 模組補裝
    if (Test-Winget) { return $true }
    Write-Step "安裝 winget（這台電腦沒有 winget，使用微軟官方 Microsoft.WinGet.Client 模組補裝）"
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $repair = if ($isAdmin) { 'Repair-WinGetPackageManager -Latest -Force -AllUsers' } else { 'Repair-WinGetPackageManager -Latest -Force' }
    $cmd = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; " +
           "`$ProgressPreference = 'SilentlyContinue'; `$ErrorActionPreference = 'Stop'; " +
           "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null; " +
           "Install-Module -Name Microsoft.WinGet.Client -Scope CurrentUser -Repository PSGallery -Force -AllowClobber; " +
           "Import-Module Microsoft.WinGet.Client; $repair"
    $code = Invoke-PowerShellChild $cmd 'winget 補裝'
    Write-Log "winget bootstrap exit code: $code"
    # winget 的執行別名放在 %LOCALAPPDATA%\Microsoft\WindowsApps
    $aliasDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if (($env:Path -split ';') -notcontains $aliasDir) { $env:Path = "$env:Path;$aliasDir" }
    Update-SessionPath
    if (Test-Winget) {
        $v = (& winget.exe --version 2>$null | Select-Object -First 1)
        Write-Ok "winget $v"
        return $true
    }
    Write-Fail "winget 安裝失敗，需要 winget 的項目（Git、gh、PowerShell 7、Node.js、Python、VS Code、Tailscale）將無法安裝"
    return $false
}

function Install-WingetPackage([string]$Id, [string]$DisplayName, [string]$Scope = '') {
    if (-not (Test-Winget)) {
        Write-Fail "找不到 winget，無法自動安裝 $DisplayName。請從 Microsoft Store 安裝「應用程式安裝程式 (App Installer)」後再執行。"
        return $false
    }
    $wingetArgs = @('install', '--exact', '--id', $Id, '--source', 'winget', '--silent',
                    '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($Scope) { $wingetArgs += @('--scope', $Scope) }
    Write-Info ("winget " + ($wingetArgs -join ' '))
    [void](Wait-MsiIdle 5)
    $code = Invoke-WithTimeout 'winget.exe' $wingetArgs "winget 安裝 $DisplayName"
    Write-Log "winget $Id exit code: $code"
    if ($code -eq -1978334974 -and -not $script:LastTimedOut) {
        # 另一個安裝正在進行：等它結束後重試一次
        Write-Warn "另一個安裝程式正在執行，等待後重試一次"
        if (Wait-MsiIdle 10) {
            $code = Invoke-WithTimeout 'winget.exe' $wingetArgs "winget 安裝 $DisplayName（重試）"
            Write-Log "winget $Id retry exit code: $code"
        }
    }
    if ($code -eq -1978335189 -and $Update -and -not (Test-UpdateSource $UpdateLists.Winget)) { return $false }
    # 0 = 成功；-1978335189 (0x8A15002B) = 已是最新版 / 無可用更新；-1978334962 (0x8A15010E) = 已經有更新的版本
    if ($code -in @(0, -1978335189, -1978334962)) { Update-SessionPath; return $true }
    if ($code -eq -1978335128) { Write-Warn "$DisplayName 被 winget pin 釘住，維持目前的版本"; return $true }
    # 需要重新開機才能完成，但程式通常已可使用
    if ($code -eq -1978334967) { Write-Warn "$DisplayName 已安裝，但需要重新開機才能完成"; Add-Hint $script:HintReboot; Update-SessionPath; return $true }
    Update-SessionPath
    if ($script:LastTimedOut) {
        Add-Hint $script:HintUac
        Add-Hint $script:HintMsiBusy
    } else {
        Write-Fail "winget 安裝 $DisplayName 失敗：$(Get-WingetErrorText $code)"
    }
    return $false
}

function Install-WingetTool {
    # 通用流程：偵測 → (未安裝或 -Update) winget 安裝 → 加入 PATH → 顯示版本 → 記錄結果
    param(
        [string]$Name, [string]$Title, [string]$Id, [string]$Command,
        [string[]]$Candidates = @(), [string]$Scope = ''
    )
    Write-Step $Title
    $toolStatus = '已存在'
    $exe = Find-Tool $Command $Candidates
    if ($exe -and -not $Update) {
        Write-Ok "已安裝，略過"
    } else {
        # 已安裝時（-Update）不指定 scope，避免在不同範圍再裝一份
        $useScope = if ($exe) { '' } else { $Scope }
        $toolStatus = if (Install-WingetPackage $Id $Name $useScope) { '已安裝' } else { Get-FailStatus }
        $exe = Find-Tool $Command $Candidates
    }
    if ($exe) {
        Add-UserPath (Split-Path $exe -Parent)
        $v = Get-ToolVersion $exe; Write-ToolVersion $toolStatus "$Name $v"
        Add-Result $Name $toolStatus $v $exe
    } else {
        Write-Fail "找不到 $Command"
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

# ---------------------------------------------------------------- MCP（只補缺少的，不動已經有的設定）
$McpNames          = @('context7', 'playwright', 'github')
$McpTokenVar       = 'GITHUB_PERSONAL_ACCESS_TOKEN'
$McpTimeoutSeconds = 180

function Hide-Secret([string]$Text) {
    # 寫進紀錄檔前遮掉看起來像權杖的內容，分享紀錄檔時才不會外洩
    $t = $Text -replace '\b(gh[pousr]_|github_pat_|ctx7sk-|sk-)[A-Za-z0-9_\-]{8,}', '<redacted>'
    $t = $t -replace '(?i)(bearer\s+)(?!\$\{)[^\s"'']+', '$1<redacted>'
    return ($t -replace '(?i)((?:token|secret|password|passwd|api[_-]?key)\w*["'']?\s*[=:]\s*["'']?)(?!\$\{)[^\s"'',]+', '$1<redacted>')
}

function Invoke-McpCommand([string]$Exe, [string[]]$ArgumentList, [hashtable]$Environment = @{}, [string]$WorkingDirectory = '') {
    Invoke-CapturedCommand $Exe $ArgumentList $McpTimeoutSeconds 'MCP' $Environment $WorkingDirectory
}

function Invoke-CapturedCommand([string]$Exe, [string[]]$ArgumentList, [int]$TimeoutSeconds, [string]$Label, [hashtable]$Environment = @{}, [string]$WorkingDirectory = '') {
    # 關閉標準輸入並限制執行時間，避免工具停在互動提示。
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
    # 工具叫起來的背景程式可能還握著輸出管道，所以讀輸出也要限時
    $text = if ($out.Wait(5000)) { [string]$out.Result } else { '' }
    $errText = if ($err.Wait(1000)) { [string]$err.Result } else { '' }
    Write-Log "${Label}: exit $($p.ExitCode)"
    # 成功時不記錄輸出（清單指令會列出使用者現有的設定）；失敗時才記，並先遮掉權杖
    if ($Label -eq 'MCP' -and $p.ExitCode -ne 0) { Write-Log ("MCP output: " + (Hide-Secret ("$text`n$errText").Trim())) }
    return [pscustomobject]@{ Code = [int]$p.ExitCode; Output = $text; Error = $errText }
}

function Add-McpResult([string]$Name, [string[]]$Todo, [string[]]$Bad, [string]$FailStatus) {
    # 結果表一個工具一列；有沒接上的就算失敗，並列出是哪幾個
    if ($Bad.Count -gt 0) { Add-Result $Name $FailStatus ("沒接上：" + ($Bad -join ', ')) '' }
    else { Add-Result $Name '已安裝' ($Todo -join ', ') '' }
}

function Add-ClaudeMcp {
    # Claude Code：用官方 marketplace 的外掛，MCP 和外掛內的 skill 會一起裝好
    $name = 'MCP (Claude Code)'
    $claude = Find-Tool 'claude' @((Join-Path $env:USERPROFILE '.local\bin\claude.exe'))
    if (-not $claude) { Write-Warn "Claude Code：還沒安裝，略過"; Add-Result $name '略過' '' ''; return }
    $list = Invoke-McpCommand $claude @('plugin', 'list')
    if ($list.Code -ne 0) { Write-Fail "Claude Code：讀不到外掛清單"; Add-Result $name (Get-FailStatus) '' ''; return }
    $todo = @($McpNames | Where-Object { $list.Output -notmatch [regex]::Escape("$_@") })
    if ($todo.Count -eq 0) { Write-Ok "Claude Code：已經有 $($McpNames -join '、')"; Add-Result $name '已存在' ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    $market = Invoke-McpCommand $claude @('plugin', 'marketplace', 'list')
    if ($market.Output -notmatch 'claude-plugins-official') {
        [void](Invoke-McpCommand $claude @('plugin', 'marketplace', 'add', 'anthropics/claude-plugins-official'))
        if ($script:LastTimedOut) { $stop = $true; $failStatus = Get-FailStatus }
    }
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $r = Invoke-McpCommand $claude @('plugin', 'install', "$n@claude-plugins-official", '--scope', 'user')
        if ($r.Code -eq 0) { Write-Ok "Claude Code：已接上 $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Claude Code：$n 沒有接上" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-CodexMcp {
    $name = 'MCP (Codex)'
    $codex = Find-Tool 'codex' @((Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin\codex.exe'))
    if (-not $codex) { Write-Warn "Codex：還沒安裝，略過"; Add-Result $name '略過' '' ''; return }
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $file = Join-Path $codexHome 'config.toml'
    $text = if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllText($file) } else { '' }
    $block = @{
        context7   = "[mcp_servers.context7]`nurl = `"https://mcp.context7.com/mcp`"`n"
        playwright = "[mcp_servers.playwright]`ncommand = `"cmd`"`nargs = [`"/d`", `"/c`", `"npx`", `"-y`", `"@playwright/mcp@latest`", `"--browser`", `"msedge`", `"--isolated`", `"--headless`"]`n"
        github     = "[mcp_servers.github]`nurl = `"https://api.githubcopilot.com/mcp/`"`nbearer_token_env_var = `"$McpTokenVar`"`n"
    }
    if ($text) {
        # 先確認 codex 讀得了現有的設定；讀不了就不要動它，也不能當成「已存在」
        $pre = Invoke-McpCommand $codex @('mcp', 'list')
        if ($pre.Code -ne 0) { Write-Fail "Codex：讀不了現有的設定檔，沒有更動：$file"; Add-Result $name (Get-FailStatus) '設定檔讀不了' ''; return }
    }
    $todo = @($McpNames | Where-Object { $text -notmatch ('(?m)^\s*\[mcp_servers\."?' + $_ + '"?\]') })
    if ($todo.Count -eq 0) { Write-Ok "Codex：已經有 $($McpNames -join '、')"; Add-Result $name '已存在' ($McpNames -join ', ') ''; return }
    try {
        New-Item -ItemType Directory -Path $codexHome -Force -ErrorAction Stop | Out-Null
        if ($text) { Copy-Item -LiteralPath $file -Destination ("{0}.bak-{1}" -f $file, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force -ErrorAction Stop }
        $new = $text
        if ($new -and -not $new.EndsWith("`n")) { $new += "`n" }
        foreach ($n in $todo) { $new += "`n" + $block[$n] }
        [IO.File]::WriteAllText($file, $new, (New-Object Text.UTF8Encoding $false))
        # 寫完請 codex 讀一次，讀不了就還原
        $check = Invoke-McpCommand $codex @('mcp', 'list')
        if ($check.Code -ne 0) {
            $failStatus = Get-FailStatus
            if ($text) { [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $false)) } else { Remove-Item -LiteralPath $file -Force }
            Write-Fail "Codex：讀不了新的設定，已還原成原本的"
            Add-McpResult $name $todo $todo $failStatus
            return
        }
        Write-Ok "Codex：已接上 $($todo -join '、')"
        Add-McpResult $name $todo @() ''
    } catch {
        Write-Fail "Codex：寫入設定失敗：$($_.Exception.Message)"
        Add-McpResult $name $todo $todo '失敗'
    }
}

function Add-AgyMcp {
    $name = 'MCP (Antigravity)'
    $agy = Find-Tool 'agy' @((Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'))
    if (-not $agy) { Write-Warn "Antigravity：還沒安裝，略過"; Add-Result $name '略過' '' ''; return }
    $list = Invoke-McpCommand $agy @('mcp', 'list')
    if ($list.Code -ne 0) { Write-Fail "Antigravity：讀不到 MCP 清單"; Add-Result $name (Get-FailStatus) '' ''; return }
    $todo = @($McpNames | Where-Object { $list.Output -notmatch ('(?m)^\s*' + $_ + '\s') })
    if ($todo.Count -eq 0) { Write-Ok "Antigravity：已經有 $($McpNames -join '、')"; Add-Result $name '已存在' ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', 'context7', 'https://mcp.context7.com/mcp') }
            'playwright' { @('mcp', 'add', 'playwright', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', 'github', '--', 'cmd', '/d', '/c', 'npx', '-y', 'mcp-remote', 'https://api.githubcopilot.com/mcp/', '--header', ('Authorization:Bearer ${' + $McpTokenVar + '}')) }
        }
        $r = Invoke-McpCommand $agy $a
        if ($r.Code -eq 0) { Write-Ok "Antigravity：已接上 $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Antigravity：$n 沒有接上" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-MuseMcp {
    $name = 'MCP (Muse Code)'
    $muse = Find-Tool 'muse' @((Join-Path $env:LOCALAPPDATA 'Programs\muse\muse.cmd'))
    if (-not $muse) { Write-Warn "Muse Code：還沒安裝，略過"; Add-Result $name '略過' '' ''; return }
    $museEnv = @{ MUSE_NO_AUTO_UPDATE = '1'; MUSE_LOGIN = '0' }
    $list = Invoke-McpCommand $muse @('mcp', 'list', '--user', '--json') $museEnv
    if ($list.Code -ne 0) { Write-Fail "Muse Code：讀不到 MCP 清單"; Add-Result $name (Get-FailStatus) '' ''; return }
    try {
        $parsed = $list.Output | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $parsed -or $null -eq $parsed.PSObject.Properties['servers']) { throw 'invalid' }
        $have = @($parsed.servers | ForEach-Object { $_.name })
    } catch {
        Write-Fail "Muse Code：讀不到 MCP 清單"
        Add-Result $name '失敗' '' ''
        return
    }
    $todo = @($McpNames | Where-Object { $have -notcontains $_ })
    if ($todo.Count -eq 0) { Write-Ok "Muse Code：已經有 $($McpNames -join '、')"; Add-Result $name '已存在' ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', 'context7', '--url', 'https://mcp.context7.com/mcp', '--user') }
            'playwright' { @('mcp', 'add', 'playwright', '--user', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', 'github', '--url', 'https://api.githubcopilot.com/mcp/', '--bearer-token-env-var', $McpTokenVar, '--user') }
        }
        $r = Invoke-McpCommand $muse $a $museEnv
        if ($r.Code -eq 0) { Write-Ok "Muse Code：已接上 $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Muse Code：$n 沒有接上" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Add-GrokMcp {
    $name = 'MCP (Grok Build)'
    $grok = Find-Tool 'grok' @((Join-Path $env:USERPROFILE '.grok\bin\grok.exe'))
    if (-not $grok) { Write-Warn "Grok Build：還沒安裝，略過"; Add-Result $name '略過' '' ''; return }
    # 移除權杖環境變數，避免 grok mcp list --json 把實際權杖展開到標準輸出；在 $env:USERPROFILE 執行，避免專案的 .grok/config.toml 遮蔽使用者設定
    $grokEnv = @{ $McpTokenVar = $null }
    $grokCwd = $env:USERPROFILE
    $list = Invoke-McpCommand $grok @('mcp', 'list', '--json') $grokEnv $grokCwd
    if ($list.Code -ne 0 -or $list.Error -match 'syntax error|Failed to load config') { Write-Fail "Grok Build：讀不到 MCP 清單"; Add-Result $name (Get-FailStatus) '' ''; return }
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
        Write-Fail "Grok Build：讀不到 MCP 清單"
        Add-Result $name '失敗' '' ''
        return
    }
    $todo = @($McpNames | Where-Object { $have -notcontains $_ })
    if ($todo.Count -eq 0) { Write-Ok "Grok Build：已經有 $($McpNames -join '、')"; Add-Result $name '已存在' ($McpNames -join ', ') ''; return }
    $bad = @(); $failStatus = ''; $stop = $false
    foreach ($n in $todo) {
        if ($stop) { $bad += $n; continue }
        $a = switch ($n) {
            'context7'   { @('mcp', 'add', '--scope', 'user', '--transport', 'http', 'context7', 'https://mcp.context7.com/mcp') }
            'playwright' { @('mcp', 'add', '--scope', 'user', 'playwright', '--', 'cmd', '/d', '/c', 'npx', '-y', '@playwright/mcp@latest', '--browser', 'msedge', '--isolated', '--headless') }
            'github'     { @('mcp', 'add', '--scope', 'user', '--transport', 'http', 'github', 'https://api.githubcopilot.com/mcp/', '-H', ('Authorization: Bearer ${' + $McpTokenVar + '}')) }
        }
        $r = Invoke-McpCommand $grok $a $grokEnv $grokCwd
        if ($r.Code -eq 0) { Write-Ok "Grok Build：已接上 $n" }
        else { $failStatus = Get-FailStatus; $stop = $script:LastTimedOut; $bad += $n; Write-Fail "Grok Build：$n 沒有接上" }
    }
    Add-McpResult $name $todo $bad $failStatus
}

function Test-Interactive {
    # 有人在主控台前、可以回答問題時才詢問；加了 -NoPause 或輸入被導向時一律不問
    try { return (-not $NoPause -and -not [Console]::IsInputRedirected) } catch { return $false }
}

function Set-McpGitHubToken {
    # github MCP 需要 token，從這個環境變數讀取；沒有的話，徵得同意後用 gh 的登入 token（還沒登入就先登入）
    $name = 'GitHub MCP token'
    if ([Environment]::GetEnvironmentVariable($McpTokenVar, 'User') -or [Environment]::GetEnvironmentVariable($McpTokenVar, 'Machine')) {
        Write-Ok "github MCP 的 token 已經設好"; Add-Result $name '已存在' '' ''; return
    }
    Write-Warn "github MCP 需要 token，這台還沒設定。"
    $gh = Find-Tool 'gh' @((Join-Path $env:ProgramFiles 'GitHub CLI\gh.exe'))
    if (-not $gh -or -not (Test-Interactive)) {
        Write-Info "其他 MCP 不受影響。之後再雙擊執行一次這個檔案就可以設定。"; Add-Hint $script:HintToken; Add-Result $name '略過' '' ''; return
    }
    & $gh auth status --hostname github.com 2>$null | Out-Null
    $loggedIn = ($LASTEXITCODE -eq 0)
    Write-Info "可以直接用 GitHub CLI (gh) 登入的 token，會存成這個 Windows 帳號的環境變數 $McpTokenVar。"
    Write-Info "存成環境變數後，用這個帳號執行的程式都讀得到，權限等同你的 GitHub 登入。"
    if (-not $loggedIn) { Write-Info "這台的 gh 還沒登入 GitHub，輸入 Y 之後會先開瀏覽器讓你登入。" }
    if ((Read-Host "    輸入 Y 設定，其他鍵略過") -notmatch '^[Yy]') {
        Write-Info "已略過，其他 MCP 不受影響。"; Add-Hint $script:HintToken; Add-Result $name '略過' '' ''; return
    }
    if (-not $loggedIn) { & $gh auth login --hostname github.com --git-protocol https --web }
    $token = [string](& $gh auth token --hostname github.com 2>$null | Select-Object -First 1)
    if (-not $token) { Write-Fail "拿不到 token（GitHub 登入沒有完成）"; Add-Hint $script:HintToken; Add-Result $name '失敗' '' ''; return }
    [Environment]::SetEnvironmentVariable($McpTokenVar, $token.Trim(), 'User')
    Write-Ok "已設定，重新開啟終端機和 AI 工具後生效"
    Add-Result $name '已安裝' '' ''
}

# ================================================================ 開始
$Host.UI.RawUI.WindowTitle = 'AI 開發環境自動安裝'
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  AI 開發環境自動安裝程式" -ForegroundColor Magenta
Write-Host "  Git / gh / pwsh / Node.js / Python / uv / VS Code" -ForegroundColor Magenta
Write-Host "  Claude Desktop / Claude Code / Codex / Antigravity" -ForegroundColor Magenta
Write-Host "  Muse Code / Grok Build / Tailscale / WSL Ubuntu" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
Write-Info "紀錄檔：$script:LogFile"
if ($Update) { Write-Info "模式：更新（已安裝的工具也會重新安裝）" } else { Write-Info "模式：安裝（已安裝的工具會略過）" }

if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Fail "Claude Code 與 Codex 需要 64 位元 Windows，已中止。"
    if (-not $NoPause) { [void](Read-Host "按 Enter 結束") }
    exit 1
}

Update-SessionPath

# ---------------------------------------------------------------- 0. winget
$needWinget = -not ($SkipGit -and $SkipGh -and $SkipPwsh -and $SkipNode -and $SkipPython -and $SkipVSCode -and $SkipClaudeDesktop -and $SkipTailscale)
if ($needWinget) { [void](Install-WingetIfMissing) }

# ---------------------------------------------------------------- 1. Git
if (-not $SkipGit) {
    Install-WingetTool -Name 'Git' -Title 'Git for Windows（Claude Code 需要 Git Bash）' -Id 'Git.Git' -Command 'git' `
        -Candidates @("$env:ProgramFiles\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe")
}

# ---------------------------------------------------------------- 2. GitHub CLI
if (-not $SkipGh) {
    Install-WingetTool -Name 'GitHub CLI' -Title 'GitHub CLI (gh)（開 PR、看 issue）' -Id 'GitHub.cli' -Command 'gh' `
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

# npm 全域安裝目錄（%APPDATA%\npm）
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
    Write-Step "Python $PythonVersion（官方 Python Install Manager，安裝在使用者目錄）"
    $pyStatus = '已存在'
    $managed = Find-ManagedPython $PythonVersion
    $python = if ($managed) { $managed } else { Find-Python }
    if ($python -and -not $Update) {
        Write-Ok "已安裝，略過"
        # 已經在用別版 Python 就不動它：換版後，原本另外裝的套件不會跟過去
        if (-not $managed) { Add-Hint "這台已經有別版 Python（$python），沒有更換。要換成 $PythonVersion 的話，加上 -Update 再執行一次；原本另外裝的套件不會自動搬過去。" }
    } else {
        # 1) 裝 Install Manager（提供 pymanager 和新版 py）
        $aliasDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
        $pyMgr = Join-Path $aliasDir 'pymanager.exe'
        if ($Update -or -not (Test-Path -LiteralPath $pyMgr)) { [void](Install-WingetPackage $PythonManagerId 'Python Install Manager') }
        # 2) 安裝或更新指定版本；結束代碼和 python.exe 回報的版本都對才算成功
        $code = -1
        $pyCmd = Find-Tool 'pymanager' @($pyMgr, (Join-Path $aliasDir 'py.exe'))
        if ($pyCmd) {
            $pyArgs = @('install', '--yes', '--update', $PythonVersion)
            Write-Info ("$(Split-Path $pyCmd -Leaf) " + ($pyArgs -join ' '))
            $code = Invoke-WithTimeout $pyCmd $pyArgs "Python $PythonVersion"
            Write-Log "py install exit code: $code"
        } else {
            Write-Fail "找不到 Python Install Manager，無法安裝 Python $PythonVersion"
        }
        $managed = Find-ManagedPython $PythonVersion
        if ($code -eq 0 -and (Get-ToolVersion $managed) -like "Python $PythonVersion.*") {
            $pyStatus = if (-not $Update -or (Test-UpdateSource $UpdateLists.Python)) { '已安裝' } else { Get-FailStatus }
            $python = $managed
            # 3) 新版確定能用，才處理舊的。舊 Launcher 會搶走 py 指令，官方文件也建議移除
            if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\Python\Launcher\py.exe')) {
                Write-Info "移除舊的 Python Launcher（會蓋掉 Install Manager 的 py 指令）"
                [void](Invoke-WithTimeout 'winget.exe' @('uninstall', '--exact', '--id', 'Python.Launcher', '--silent', '--disable-interactivity', '--accept-source-agreements') '移除 Python Launcher')
                Update-SessionPath
            }
            # 舊式 Python3xx 不自動移除：裡面可能有自己裝的套件，也可能有虛擬環境在用
            foreach ($d in @(Find-LegacyPythonDirs)) {
                $oldVer = $d.Name -replace '^Python3(\d+)$', '3.$1'
                Write-Warn "舊的 Python $oldVer 還留著：$($d.FullName)（之後預設使用 $PythonVersion）"
                $freeze = Join-Path $LogDir ("pip-freeze-{0}-{1}.txt" -f $d.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
                $pkgs = & (Join-Path $d.FullName 'python.exe') -m pip freeze 2>$null
                if ($LASTEXITCODE -eq 0) { Set-Content -LiteralPath $freeze -Value $pkgs -Encoding UTF8; Write-Info "舊環境的套件清單已存到：$freeze" }
                else { Write-Warn "讀不到舊環境的套件清單" }
                Add-Hint "舊的 Python $oldVer 還留著。確認沒有虛擬環境或程式還在用它之後，可以到「設定 > 應用程式 > 已安裝的應用程式」移除。"
            }
        } else {
            $pyStatus = Get-FailStatus
            if ($pyCmd) { Write-Fail "Python $PythonVersion 沒有裝好（代碼 $code）" }
            if ($python) { Write-Warn "繼續使用原有的 Python：$python" }
        }
    }
    if ($python) {
        $pyDir = Split-Path $python -Parent
        $pyScripts = Join-Path $pyDir 'Scripts'
        $pyBin = $pyDir
        $isManaged = (Split-Path $pyDir -Leaf) -like 'pythoncore-*'
        if ($isManaged) {
            # python / python3 / pip 在 Python\bin；Scripts 放 pip 安裝的指令，剛裝好時還不存在，先建好才加得進 PATH
            $mgrBin = Join-Path $env:LOCALAPPDATA 'Python\bin'
            if (Test-Path -LiteralPath $mgrBin) { $pyBin = $mgrBin }
            if (-not (Test-Path -LiteralPath $pyScripts)) { New-Item -ItemType Directory -Path $pyScripts -Force | Out-Null }
        }
        # 放在使用者 PATH 最前面，排在舊式 Python3xx 與 WindowsApps 的 Store 假 python 之前
        Add-UserPath $pyScripts -Prepend
        Add-UserPath $pyBin -Prepend
        if ($isManaged) {
            Test-PathWinner 'python' $pyBin
            # winget 會把 Install Manager 版誤認成 Python.Python.3.13 而提示升級，釘住避免 winget upgrade --all 裝回舊式版本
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
        if ($pipV) { Write-Ok ([string]$pipV -replace ' from .*$', '') } else { Write-Warn "pip 無法執行" }
        Add-Result 'Python' $pyStatus $v $python
    } else {
        Write-Fail "找不到 python.exe"
        Add-Result 'Python' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 5b. Python packages
if (-not $SkipPyPackages) {
    Write-Step "Python 套件（$($PythonPackages -join '、')）"
    if (-not $python) { $python = Find-Python }   # 沿用上一步的同一支 Python，避免裝到別的版本
    foreach ($pkg in $PythonPackages) {
        $script:LastTimedOut = $false
        if (-not $python) { Write-Fail "找不到 Python，無法安裝套件"; Add-Result $pkg (Get-FailStatus) '' ''; continue }
        $status = '已存在'
        $v = Get-PyPackageVersion $python $pkg
        if ($v -and -not $Update) {
            Write-Ok "$pkg 已安裝，略過"
        } else {
            $code = Invoke-WithTimeout $python @('-m', 'pip', 'install', '--upgrade', '--disable-pip-version-check', $pkg) "pip 安裝 $pkg"
            $old = $v; $v = Get-PyPackageVersion $python $pkg
            if ($code -ne 0) { $status = Get-FailStatus; if (-not $script:LastTimedOut) { Write-Fail "pip 安裝 $pkg 失敗（代碼 $code）" } }
            elseif ($old -and $v -eq $old -and -not (Test-UpdateSource $UpdateLists.PyPI)) { $status = Get-FailStatus }
            else { $status = '已安裝' }
        }
        if ($v) { Write-ToolVersion $status "$pkg $v"; Add-Result $pkg $status $v $python } else { Add-Result $pkg (Get-FailStatus) '' '' }
    }
}

# ---------------------------------------------------------------- 6. uv
if (-not $SkipUv) {
    Write-Step "uv（Python 套件 / 虛擬環境管理，MCP 伺服器常用 uvx 執行）"
    $uvBin = Join-Path $env:USERPROFILE '.local\bin'
    $uv = Find-Tool 'uv' @((Join-Path $uvBin 'uv.exe'))
    $status = '已存在'
    if ($uv -and -not $Update) {
        Write-Ok "已安裝，略過"
    } else {
        $code = Invoke-RemoteInstaller $InstallerUrls.Uv
        if ($code -eq 0) { $status = '已安裝' } else { $status = Get-FailStatus; Write-Warn "uv 安裝程式回傳代碼 $code" }
        Update-SessionPath
    }
    $uv = Find-Tool 'uv' @((Join-Path $uvBin 'uv.exe'))
    if ($uv) {
        Add-UserPath (Split-Path $uv -Parent)
        $v = Get-ToolVersion $uv; Write-ToolVersion $status $v
        Add-Result 'uv' $status $v $uv
    } else {
        Write-Fail "找不到 uv.exe"
        Add-Result 'uv' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 7. VS Code
if (-not $SkipVSCode) {
    Install-WingetTool -Name 'VS Code' -Title 'Visual Studio Code（安裝在使用者目錄）' -Id 'Microsoft.VisualStudioCode' -Command 'code' -Scope 'user' `
        -Candidates @("$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd", "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd")
}

# ---------------------------------------------------------------- 7b. Claude Desktop
if (-not $SkipClaudeDesktop) {
    Write-Step "Claude Desktop"
    $desktop = Find-ClaudeDesktop
    if ($desktop) {
        Write-Ok "已安裝，略過（Claude Desktop 會自動更新）"
        Add-Result 'Claude Desktop' '已存在' $desktop.Version $desktop.Location
    } elseif (Install-WingetPackage 'Anthropic.Claude' 'Claude Desktop') {
        $desktop = Find-ClaudeDesktop
        if ($desktop) { Write-Ok "Claude Desktop $($desktop.Version)"; Add-Result 'Claude Desktop' '已安裝' $desktop.Version $desktop.Location }
        else { Write-Warn "安裝程式已執行，但還偵測不到 Claude Desktop"; Add-Result 'Claude Desktop' '已安裝' '' '' }
    } else {
        Add-Result 'Claude Desktop' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 7c. Tailscale
if (-not $SkipTailscale) {
    $hadTailscale = [bool](Find-Tool 'tailscale' @("$env:ProgramFiles\Tailscale\tailscale.exe"))
    Install-WingetTool -Name 'Tailscale' -Title 'Tailscale（需要 UAC）' -Id 'Tailscale.Tailscale' -Command 'tailscale' `
        -Candidates @("$env:ProgramFiles\Tailscale\tailscale.exe")
    if (-not $hadTailscale -and (Find-Tool 'tailscale' @("$env:ProgramFiles\Tailscale\tailscale.exe"))) { Add-Hint "Tailscale 第一次使用：從開始功能表開啟 Tailscale，在右下角的圖示選登入。" }
}

# ---------------------------------------------------------------- 8. Claude Code
if (-not $SkipClaude) {
    Write-Step "Claude Code CLI"
    $claudeBin = Join-Path $env:USERPROFILE '.local\bin'
    $claude = Find-Tool 'claude' @((Join-Path $claudeBin 'claude.exe'))
    $status = '已存在'
    if ($claude -and -not $Update) {
        Write-Ok "已安裝，略過"
    } else {
        $code = Invoke-RemoteInstaller $InstallerUrls.Claude 'latest'
        if ($code -eq 0) { $status = '已安裝' } else { $status = Get-FailStatus; Write-Warn "Claude Code 安裝程式回傳代碼 $code" }
    }
    Add-UserPath $claudeBin
    $claude = Find-Tool 'claude' @((Join-Path $claudeBin 'claude.exe'))
    if ($claude) {
        $v = Get-ToolVersion $claude; Write-ToolVersion $status "claude $v"
        Add-Result 'Claude Code' $status $v $claude
    } else {
        Write-Fail "找不到 claude.exe"
        Add-Result 'Claude Code' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 9. Codex
if (-not $SkipCodex) {
    Write-Step "OpenAI Codex CLI"
    $codexStandaloneBin = Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin'
    $codexExe = Join-Path $codexStandaloneBin 'codex.exe'
    $codex = Find-Tool 'codex' @($codexExe)
    $status = '已存在'
    if ($codex -and -not $Update) {
        Write-Ok "已安裝，略過"
    } else {
        # 優先用官方獨立版：版本並排存放、切換 junction，codex update 與 AIChat「立即更新」都認得。
        # npm 版只當備援；不用 winget 版（OpenAI.Codex 會跟 ChatGPT 桌面版的 MSIX 混淆，codex update 也認不得）
        # CODEX_NON_INTERACTIVE：官方安裝程式最後會問「Start Codex now?」，非互動模式下 Read-Host 會出錯，明明裝好了也回傳 1
        $env:CODEX_NON_INTERACTIVE = '1'
        $code = Invoke-RemoteInstaller $InstallerUrls.Codex -PreferPwsh
        Remove-Item Env:CODEX_NON_INTERACTIVE -ErrorAction SilentlyContinue
        if ($code -eq 0 -and (Get-ToolVersion $codexExe)) {
            $status = '已安裝 (獨立版)'
            Add-UserPath $codexStandaloneBin -Prepend
            Test-PathWinner 'codex' $codexStandaloneBin
            if ($npmPrefix -and (Test-Path -LiteralPath (Join-Path $npmPrefix 'codex.cmd'))) {
                Add-Hint "npm 版的 Codex 還留著，已經改用獨立版。要移除舊的，執行：npm uninstall -g @openai/codex"
            }
        } else {
            $status = Get-FailStatus
            Write-Warn "Codex 官方安裝程式沒有成功（代碼 $code）"
            if ($npm -and -not (Test-Path -LiteralPath $codexExe)) {
                Write-Info "改用 npm install -g @openai/codex@latest"
                $npmCode = Invoke-WithTimeout $npm @('install', '-g', '@openai/codex@latest') 'npm 安裝 Codex'
                if ($npmCode -eq 0) { $status = '已安裝 (npm)' } else { $status = Get-FailStatus; Write-Warn "npm 安裝失敗（代碼 $npmCode）" }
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
        Write-Fail "找不到 codex"
        Add-Result 'Codex CLI' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 10. Antigravity CLI
if (-not $SkipAntigravity) {
    Write-Step "Google Antigravity CLI (agy)"
    $agyBin = Join-Path $env:LOCALAPPDATA 'agy\bin'
    $agyExe = Join-Path $agyBin 'agy.exe'
    $agy = Find-Tool 'agy' @($agyExe)
    $status = '已存在'
    if ($agy -and -not $Update) {
        Write-Ok "已安裝，略過（agy 會在背景自動更新）"
    } else {
        # 官方安裝程式偵測到既有檔案就不會重裝，所以先把舊檔改名（執行中也能改名），沒裝成功再改回來
        $agyOld = "$agyExe.old"; $moved = $false; $code = -1
        try {
            if (Test-Path -LiteralPath $agyExe) { Move-Item -LiteralPath $agyExe -Destination $agyOld -Force -ErrorAction Stop; $moved = $true }
            $code = Invoke-RemoteInstaller $InstallerUrls.Antigravity
            if ($code -ne 0) { Write-Warn "Antigravity CLI 安裝程式回傳代碼 $code" }
        } catch { Write-Warn "無法移開舊的 agy.exe，請關閉執行中的 agy 再試：$($_.Exception.Message)" }
        if ($code -eq 0 -and (Test-Path -LiteralPath $agyExe)) {
            $status = '已安裝'
            Remove-Item -LiteralPath $agyOld -Force -ErrorAction SilentlyContinue   # 舊版還在執行的話刪不掉，留到下次更新再清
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
        Write-Fail "找不到 agy.exe"
        Add-Result 'Antigravity CLI' (Get-FailStatus) '' ''
    }
}

# ---------------------------------------------------------------- 10a. Muse Code / Grok Build
if (-not $SkipMuse) {
    Write-Step "Meta Muse Code CLI (muse)"
    $museBin = Join-Path $env:LOCALAPPDATA 'Programs\muse'
    $museCmd = Join-Path $museBin 'muse.cmd'
    $muse = Find-Tool 'muse' @($museCmd)
    $status = '已存在'
    if (-not $muse -or $Update) {
        # MUSE_LOGIN=0：下載被拒時不要停下來等人登入，直接回報失敗
        # MUSE_NO_MODIFY_PATH：PATH 由 Add-UserPath 寫，官方的寫法會把既有的 %VAR% 展開
        $prevLogin = $env:MUSE_LOGIN; $prevModifyPath = $env:MUSE_NO_MODIFY_PATH
        try {
            $env:MUSE_LOGIN = '0'; $env:MUSE_NO_MODIFY_PATH = '1'
            $code = Invoke-RemoteInstaller $InstallerUrls.Muse
        } finally {
            $env:MUSE_LOGIN = $prevLogin; $env:MUSE_NO_MODIFY_PATH = $prevModifyPath
        }
        if ($code -eq 0) { $status = '已安裝' } else { $status = Get-FailStatus; Write-Warn "Muse Code 安裝程式回傳代碼 $code" }
    }
    if (Test-Path -LiteralPath $museCmd) { Add-UserPath $museBin }
    $muse = Find-Tool 'muse' @($museCmd)
    $v = Get-VerifiedCliVersion $muse 'muse([ -]code)?' @{ MUSE_NO_AUTO_UPDATE = '1'; MUSE_LOGIN = '0' }
    if ($v) {
        if ($muse -eq $museCmd) { Test-PathWinner 'muse' $museBin }
        Write-ToolVersion $status $v
        Add-Result 'Muse Code' $status $v $muse
    } else {
        Write-Fail "無法確認 Muse Code 版本，請檢查 muse --version 和 PATH"
        Add-Result 'Muse Code' (Get-FailStatus) '' $muse
    }
}

if (-not $SkipGrok) {
    Write-Step "xAI Grok Build CLI (grok)"
    $grokBin = Join-Path $env:USERPROFILE '.grok\bin'
    $grokExe = Join-Path $grokBin 'grok.exe'
    $grok = Find-Tool 'grok' @($grokExe)
    $status = '已存在'
    if (-not $grok -or $Update) {
        # 先加好 PATH，官方安裝程式看到已經有就不會自己改寫（它的寫法會把既有的 %VAR% 展開）
        try { [void][IO.Directory]::CreateDirectory($grokBin) } catch { }
        Add-UserPath $grokBin
        $code = Invoke-RemoteInstaller $InstallerUrls.Grok
        if ($code -eq 0) { $status = '已安裝' } else { $status = Get-FailStatus; Write-Warn "Grok Build 安裝程式回傳代碼 $code" }
    }
    if (Test-Path -LiteralPath $grokExe) { Add-UserPath $grokBin }
    $grok = Find-Tool 'grok' @($grokExe)
    $v = Get-VerifiedCliVersion $grok 'grok([ -]build)?'
    if ($v) {
        if ($grok -eq $grokExe) { Test-PathWinner 'grok' $grokBin }
        Write-ToolVersion $status $v
        Add-Result 'Grok Build' $status $v $grok
    } else {
        Write-Fail "無法確認 Grok Build 版本，請檢查 grok --version 和 PATH"
        Add-Result 'Grok Build' (Get-FailStatus) '' $grok
    }
}

# ---------------------------------------------------------------- 10b. WSL + Ubuntu
if (-not $SkipWsl) {
    Write-Step "WSL + Ubuntu（需要 UAC，裝完要重新開機）"
    $distro = Find-UbuntuDistro
    if ($distro) {
        Write-Ok "已安裝，略過"
        Add-Result 'WSL Ubuntu' '已存在' '' $distro
    } elseif ([Environment]::OSVersion.Version.Build -lt 19041) {
        Write-Warn "Windows 版本太舊（需要 10 2004 以上），略過"
        Add-Result 'WSL Ubuntu' '略過' '' ''
    } else {
        Write-Info "以系統管理員身分執行：wsl --install -d Ubuntu --no-launch"
        $code = -1
        try {
            $p = Start-Process -FilePath 'wsl.exe' -ArgumentList '--install -d Ubuntu --no-launch' -Verb RunAs -PassThru -ErrorAction Stop
            [void]$p.Handle
            if ($p.WaitForExit($TimeoutMinutes * 60 * 1000)) { $code = [int]$p.ExitCode }
            else { $script:LastTimedOut = $true; Write-Fail "WSL 安裝超過 $TimeoutMinutes 分鐘沒有完成，先繼續下一步" }
        } catch {
            Write-Fail "無法啟動 WSL 安裝（UAC 按了「否」？）：$($_.Exception.Message)"
            Add-Hint $script:HintUac
        }
        Write-Log "wsl --install exit code: $code"
        $distro = Find-UbuntuDistro
        if ($distro) {
            Write-Ok $distro
            Add-Hint "Ubuntu 第一次使用：從開始功能表開啟 Ubuntu，設定帳號和密碼。"
            Add-Result 'WSL Ubuntu' '已安裝' '' $distro
        } elseif ($code -in @(0, 3010, 1641)) {
            Write-Warn "WSL 已安裝，重新開機後再執行一次，確認 Ubuntu 有裝好"
            Add-Hint $script:HintReboot
            Add-Hint "Ubuntu 第一次使用：從開始功能表開啟 Ubuntu，設定帳號和密碼。"
            Add-Result 'WSL Ubuntu' '需重新開機' '' ''
        } else {
            if ($code -ne -1) { Write-Fail "WSL 安裝失敗（代碼 $code）" }
            Add-Result 'WSL Ubuntu' (Get-FailStatus) '' ''
        }
    }
}

# ---------------------------------------------------------------- 11. PowerShell 執行原則
Write-Step "PowerShell 執行原則（讓 npm 的 .ps1 指令可以執行）"
try {
    $policies = @{}
    foreach ($p in Get-ExecutionPolicy -List) { $policies["$($p.Scope)"] = "$($p.ExecutionPolicy)" }
    if ($policies['MachinePolicy'] -ne 'Undefined' -or $policies['UserPolicy'] -ne 'Undefined') {
        Write-Warn "執行原則由群組原則控管（MachinePolicy=$($policies['MachinePolicy']), UserPolicy=$($policies['UserPolicy'])），不做變更"
    } else {
        $cu = $policies['CurrentUser']; $lm = $policies['LocalMachine']
        $effective = if ($cu -ne 'Undefined') { $cu } elseif ($lm -ne 'Undefined') { $lm } else { 'Restricted' }
        if ($effective -in @('Restricted', 'AllSigned')) {
            # 本程式以 -ExecutionPolicy Bypass 執行時，Set-ExecutionPolicy 會寫入成功但丟出
            # 「被更特定範圍覆寫」的 Security error，所以改以實際寫入的值判斷成敗
            try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Log "Set-ExecutionPolicy: $($_.Exception.Message)" }
            $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
            if ($now -eq 'RemoteSigned') { Write-Ok "已將 CurrentUser 執行原則設為 RemoteSigned（原本為 $effective）" }
            else { Write-Warn "無法設定執行原則（目前 CurrentUser=$now）" }
        } else {
            Write-Ok "目前為 $effective，不需變更"
        }
    }
} catch {
    Write-Warn "無法設定執行原則：$($_.Exception.Message)"
}

# ---------------------------------------------------------------- 12. MCP
if (-not $SkipMcp) {
    Write-Step "接上 MCP（context7、playwright、github）"
    Update-SessionPath
    if (-not (Find-Tool 'npx' @((Join-Path $env:ProgramFiles 'nodejs\npx.cmd')))) { Write-Warn "找不到 Node.js，playwright 和 Antigravity 的 github 會無法啟動" }
    Add-ClaudeMcp
    Add-CodexMcp
    Add-AgyMcp
    Add-MuseMcp
    Add-GrokMcp
    Set-McpGitHubToken
}

# ---------------------------------------------------------------- 結束
Send-EnvironmentChange

Write-Host ""
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  安裝結果" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
$table = $script:Results | Format-Table -AutoSize -Wrap | Out-String -Width 200
Write-Host $table
Write-Log $table

$failed = @($script:Results | Where-Object { $_.'狀態' -in @('失敗', '逾時') })
if ($failed.Count -gt 0) {
    Write-Host "有 $($failed.Count) 個項目失敗或逾時，詳情請看紀錄檔：$script:LogFile" -ForegroundColor Red
} else {
    Write-Host "全部完成！" -ForegroundColor Green
}
if ($script:Hints.Count -gt 0) {
    Write-Host ""
    if ($failed.Count -gt 0) { Write-Host "建議處理方式：" -ForegroundColor Yellow } else { Write-Host "注意事項：" -ForegroundColor Yellow }
    foreach ($h in $script:Hints) { Write-Host "  - $h" -ForegroundColor Yellow; Write-Log "HINT: $h" }
}
if ($failed.Count -gt 0) {
    $again = if ($Update) { '處理後請再加 -Update 執行一次；不加的話，沒更新到的舊版會直接略過。' } else { '處理後再執行一次即可，已裝好的項目會自動略過。' }
    Write-Host "  - $again" -ForegroundColor Yellow
}
Write-Host ""
Write-Host "下一步：" -ForegroundColor Cyan
Write-Host "  1. 關閉並重新開啟終端機，讓新的 PATH 生效"
Write-Host "  2. 分別執行 claude、codex、agy、muse、grok 完成首次登入"
Write-Host "  3. 在 Claude Code 輸入 /mcp，完成需要登入的 MCP"
Write-Host "  4. 要同步 Claude 設定，雙擊「新電腦同步.cmd」"
Write-Host ""

if (-not $NoPause) { [void](Read-Host "按 Enter 結束") }
if ($failed.Count -gt 0) { exit 1 } else { exit 0 }
