#Requires -Version 5.1
# 新電腦同步。第一次執行時輸入自己的私人設定庫、Git 名稱和電子郵件。
# 預設只提交已追蹤或明確暫存的變更。只在信任設定庫的腳本時使用 -UseRepoScripts。
param(
    [switch]$Yes,
    [switch]$NoPause,
    [switch]$SkipMcp,
    [switch]$UseRepoScripts,
    [string]$ConfigDir = $(if ($env:AISETUP_CONFIG_DIR) { $env:AISETUP_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }),
    [string]$RepoUrl   = $env:AISETUP_REPO_URL,
    [string]$GitName   = $env:AISETUP_GIT_NAME,
    [string]$GitEmail  = $env:AISETUP_GIT_EMAIL
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
# 從 PowerShell 7 視窗啟動時會繼承 7 版的模組路徑，Windows PowerShell 5.1 載入後會失敗，先移除
if ($PSVersionTable.PSEdition -ne 'Core') {
    $env:PSModulePath = (@($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -notmatch '\\PowerShell\\(7\\|Modules)|\\microsoft\.powershell_' }) -join ';')
}
# 剛裝完工具、還沒重開機也找得到指令
$env:Path = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'), $env:Path) -join ';'

function Write-Step([string]$Text) { Write-Host ""; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Info([string]$Text) { Write-Host "    $Text" -ForegroundColor Gray }
function Write-Ok([string]$Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "    [!]  $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host "    [X]  $Text" -ForegroundColor Red }

function Exit-Script([int]$Code) {
    Write-Host ""
    if (-not $NoPause) { [void](Read-Host "按 Enter 結束") }
    exit $Code
}

function Get-NormalizedUrl([string]$Url) {
    return ($Url.Trim() -replace '^git@github\.com:', 'https://github.com/' -replace '\\', '/' -replace '\.git/?$', '').TrimEnd('/').ToLowerInvariant()
}

function Invoke-Git {
    # 輸出直接顯示在畫面上，只回傳結束代碼
    & git.exe -C $ConfigDir @args | Out-Host
    return $LASTEXITCODE
}

function Test-CredentialSafe {
    # 每次同步都檢查索引與忽略規則。
    & git.exe -C $ConfigDir ls-files --error-unmatch .credentials.json 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Fail "登入憑證 .credentials.json 已經被 git 追蹤，請先處理，不要同步"; return $false }
    & git.exe -C $ConfigDir check-ignore -q .credentials.json 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Fail ".gitignore 沒有排除登入憑證 .credentials.json，同步可能會把它上傳，已停止"; return $false }
    Write-Ok "登入憑證不會被上傳"
    return $true
}

function Invoke-RepoScript([string]$Name) {
    $path = Join-Path $ConfigDir $Name
    if (-not (Test-Path -LiteralPath $path)) { Write-Warn "找不到 $Name，略過"; return -1 }
    Push-Location -LiteralPath $ConfigDir
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $path | Out-Host; return $LASTEXITCODE }
    finally { Pop-Location }
}

function Set-Retention {
    # 對話紀錄保留 3650 天（Claude Code 預設 30 天會自動刪除）。一定要在下載最新設定之後才改，避免拿舊設定去改而衝突
    if (-not (Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue)) { Write-Warn "找不到 Node.js，沒有設定 Claude 對話保留天數（不影響同步）"; return }
@'
const fs = require("fs"), path = require("path"), crypto = require("crypto");
const dir = path.resolve(process.argv[2]), file = path.join(dir, "settings.json");
const raw = fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
const cfg = raw && raw.trim() ? JSON.parse(raw.replace(/^\uFEFF/, "")) : {};
if (!cfg || typeof cfg !== "object" || Array.isArray(cfg)) throw Error("Expected a JSON object");
if (cfg.cleanupPeriodDays === 3650) process.exit(0);
cfg.cleanupPeriodDays = 3650;
const id = crypto.randomBytes(12).toString("hex");
if (raw !== null) {
  const backup = dir + "-retention-backups";
  fs.mkdirSync(backup, {recursive:true, mode:0o700});
  fs.writeFileSync(path.join(backup, id + ".json"), raw, {flag:"wx", mode:0o600});
}
const tmp = file + "." + id + ".tmp";
try {
  fs.writeFileSync(tmp, JSON.stringify(cfg, null, 2) + "\n", {flag:"wx", mode:0o600});
  fs.renameSync(tmp, file);
} finally { if (fs.existsSync(tmp)) fs.unlinkSync(tmp); }
'@ | & node.exe - $ConfigDir
    if (-not $? -or $LASTEXITCODE -ne 0) { Write-Warn "無法設定 Claude 對話保留天數，請確認 Node.js 和 settings.json（不影響同步）"; return }
    Write-Ok "Claude 對話保留天數：3650 天"
}

function Invoke-Check {
    Write-Step "檢查"
    if (& git.exe -C $ConfigDir status --porcelain) { Write-Warn "有本機變更。要新增同步檔案，請先檢查內容再用 git add 指定檔案。" }
    if (-not $UseRepoScripts) { return }
    $code = Invoke-RepoScript 'check.ps1'
    if ($code -gt 0) { Write-Warn "check.ps1 回傳代碼 $code，請看上面有沒有 FAIL" }
}

# ---------------------------------------------------------------- MCP（只補缺少的，不動已經有的設定）
$script:McpNames = @('context7', 'playwright', 'github')
$script:TokenVar = 'GITHUB_PERSONAL_ACCESS_TOKEN'

function Find-Command([string]$Name) {
    return (Get-Command "$Name.exe", "$Name.cmd" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}

function Add-ClaudeMcp {
    # Claude Code：用官方 marketplace 的外掛，MCP 和外掛內的 skill 會一起裝好
    $claude = Find-Command 'claude'
    if (-not $claude) { Write-Warn "Claude Code：還沒安裝，略過"; return }
    $have = (& $claude plugin list 2>$null | Out-String)
    $todo = @($script:McpNames | Where-Object { $have -notmatch [regex]::Escape("$_@") })
    if ($todo.Count -eq 0) { Write-Ok "Claude Code：已經有 $($script:McpNames -join '、')"; return }
    if ((& $claude plugin marketplace list 2>$null | Out-String) -notmatch 'claude-plugins-official') {
        & $claude plugin marketplace add anthropics/claude-plugins-official | Out-Null
    }
    foreach ($n in $todo) {
        & $claude plugin install "$n@claude-plugins-official" --scope user | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Ok "Claude Code：已接上 $n" } else { Write-Fail "Claude Code：$n 沒有接上" }
    }
}

function Add-CodexMcp {
    if (-not (Find-Command 'codex')) { Write-Warn "Codex：還沒安裝，略過"; return }
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $file = Join-Path $codexHome 'config.toml'
    $text = if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllText($file) } else { '' }
    $block = @{
        context7   = "[mcp_servers.context7]`nurl = `"https://mcp.context7.com/mcp`"`n"
        playwright = "[mcp_servers.playwright]`ncommand = `"cmd`"`nargs = [`"/d`", `"/c`", `"npx`", `"-y`", `"@playwright/mcp@latest`", `"--browser`", `"msedge`", `"--isolated`", `"--headless`"]`n"
        github     = "[mcp_servers.github]`nurl = `"https://api.githubcopilot.com/mcp/`"`nbearer_token_env_var = `"$script:TokenVar`"`n"
    }
    $todo = @($script:McpNames | Where-Object { $text -notmatch ('(?m)^\s*\[mcp_servers\."?' + $_ + '"?\]') })
    if ($todo.Count -eq 0) { Write-Ok "Codex：已經有 $($script:McpNames -join '、')"; return }
    try {
        New-Item -ItemType Directory -Path $codexHome -Force -ErrorAction Stop | Out-Null
        if ($text) { Copy-Item -LiteralPath $file -Destination ("{0}.bak-{1}" -f $file, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force -ErrorAction Stop }
        $new = $text
        if ($new -and -not $new.EndsWith("`n")) { $new += "`n" }
        foreach ($n in $todo) { $new += "`n" + $block[$n] }
        [IO.File]::WriteAllText($file, $new, (New-Object Text.UTF8Encoding $false))
        # 寫完請 codex 讀一次，讀不了就還原
        & (Find-Command 'codex') mcp list 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            if ($text) { [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $false)) } else { Remove-Item -LiteralPath $file -Force }
            Write-Fail "Codex：讀不了新的設定，已還原成原本的"
            return
        }
        Write-Ok "Codex：已接上 $($todo -join '、')"
    } catch { Write-Fail "Codex：寫入設定失敗：$($_.Exception.Message)" }
}

function Add-AgyMcp {
    $agy = Find-Command 'agy'
    if (-not $agy) { Write-Warn "Antigravity：還沒安裝，略過"; return }
    $have = (& $agy mcp list 2>$null | Out-String)
    $todo = @($script:McpNames | Where-Object { $have -notmatch ('(?m)^\s*' + $_ + '\s') })
    if ($todo.Count -eq 0) { Write-Ok "Antigravity：已經有 $($script:McpNames -join '、')"; return }
    foreach ($n in $todo) {
        switch ($n) {
            'context7'   { & $agy mcp add context7 'https://mcp.context7.com/mcp' | Out-Null }
            'playwright' { & $agy mcp add playwright '--' cmd /d /c npx -y '@playwright/mcp@latest' --browser msedge --isolated --headless | Out-Null }
            'github'     { & $agy mcp add github '--' cmd /d /c npx -y mcp-remote 'https://api.githubcopilot.com/mcp/' --header ('Authorization:Bearer ${' + $script:TokenVar + '}') | Out-Null }
        }
        if ($LASTEXITCODE -eq 0) { Write-Ok "Antigravity：已接上 $n" } else { Write-Fail "Antigravity：$n 沒有接上" }
    }
}

function Set-GitHubToken {
    # github MCP 需要 token，從這個環境變數讀取；沒有的話，徵得同意後用 gh 的登入 token
    if ([Environment]::GetEnvironmentVariable($script:TokenVar, 'User') -or [Environment]::GetEnvironmentVariable($script:TokenVar, 'Machine')) {
        Write-Ok "github MCP 的 token 已經設好"; return
    }
    Write-Warn "github MCP 需要 token，這台還沒設定。"
    if ($Yes -or -not (Find-Command 'gh')) { Write-Info "再雙擊執行一次這個檔案就可以設定。"; return }
    Write-Info "可以直接用你剛才登入 GitHub 的 token，會存成這個 Windows 帳號的環境變數 $script:TokenVar。"
    Write-Info "存成環境變數後，用這個帳號執行的程式都讀得到，權限等同你的 GitHub 登入。"
    if ((Read-Host "    輸入 Y 設定，其他鍵略過") -notmatch '^[Yy]') { Write-Info "已略過，其他 MCP 不受影響。"; return }
    $token = [string](& gh.exe auth token --hostname github.com 2>$null | Select-Object -First 1)
    if (-not $token) { Write-Fail "拿不到 token，請先執行 gh auth login"; return }
    [Environment]::SetEnvironmentVariable($script:TokenVar, $token.Trim(), 'User')
    Write-Ok "已設定，重新開啟終端機和 AI 工具後生效"
}

function Invoke-Mcp {
    if ($SkipMcp) { return }
    Write-Step "接上 MCP"
    if (-not (Find-Command 'npx')) { Write-Warn "找不到 Node.js，playwright 和 Antigravity 的 github 會無法啟動，請先執行「安裝開發環境.cmd」" }
    Add-ClaudeMcp
    Add-CodexMcp
    Add-AgyMcp
    Set-GitHubToken
}

function Stop-Sync([string]$Text) { Write-Fail $Text; Exit-Script 1 }
function Read-Required([string]$Label, [string]$Option) {
    if ($Yes) { Stop-Sync "請提供 $Option 或移除 -Yes" }
    $answer = Read-Host $Label
    if ([string]::IsNullOrWhiteSpace($answer)) { Stop-Sync "未輸入 $Option，已停止" }
    return $answer.Trim()
}

# ================================================================ 開始
$Host.UI.RawUI.WindowTitle = '新電腦同步'
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  新電腦同步（Claude 設定）" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
$ConfigDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigDir)
Write-Info "設定資料夾：$ConfigDir"

if (-not (Find-Command 'git')) { Stop-Sync "找不到 Git，請先執行「安裝開發環境.cmd」" }
$isRepo = Test-Path -LiteralPath (Join-Path $ConfigDir '.git')
$hasHead = $false
$origin = ''
if ($isRepo) {
    & git.exe -C $ConfigDir rev-parse --git-dir 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Sync "設定資料夾的 Git 狀態異常" }
    & git.exe -C $ConfigDir rev-parse --verify -q HEAD 2>$null | Out-Null
    $hasHead = ($LASTEXITCODE -eq 0)
    $origin = [string](& git.exe -C $ConfigDir config --get remote.origin.url)
    if ($hasHead -and -not $origin) { Stop-Sync "現有設定庫缺少 origin，已停止" }
    if (-not $RepoUrl) { $RepoUrl = $origin }
    if (-not $GitName) { $GitName = [string](& git.exe -C $ConfigDir config --local user.name) }
    if (-not $GitEmail) { $GitEmail = [string](& git.exe -C $ConfigDir config --local user.email) }
}
if (-not $RepoUrl) { $RepoUrl = Read-Required '自己的私人設定庫網址（請勿包含帳密或 token）' '-RepoUrl' }
$isGitHub = $RepoUrl -cmatch '^https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$'
if (-not $isGitHub -and $RepoUrl -cnotmatch '^git@github\.com:[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$' -and
    -not ($RepoUrl -match '^[a-z]:[\\/]' -and (Test-Path -LiteralPath $RepoUrl -PathType Container))) {
    Stop-Sync "請輸入 GitHub HTTPS、SSH 網址或本機設定庫的絕對路徑"
}
if ($origin -and (Get-NormalizedUrl $origin) -ne (Get-NormalizedUrl $RepoUrl)) { Stop-Sync "現有 origin 與輸入的設定庫不同，已停止" }
if ($hasHead) {
    if ((& git.exe -C $ConfigDir symbolic-ref -q --short HEAD) -cne 'main' -or
        (Test-Path -LiteralPath "$ConfigDir\.git\MERGE_HEAD") -or
        (Test-Path -LiteralPath "$ConfigDir\.git\rebase-merge") -or
        (Test-Path -LiteralPath "$ConfigDir\.git\rebase-apply")) { Stop-Sync "請先完成合併或 rebase 並切換至 main" }
}
if (-not $GitName) { $GitName = Read-Required 'Git 提交名稱' '-GitName' }
if (-not $GitEmail) { $GitEmail = Read-Required 'Git 提交電子郵件（可用 GitHub noreply）' '-GitEmail' }
if ([string]::IsNullOrWhiteSpace($GitName) -or $GitName -match '[<>\p{Cc}]' -or $GitEmail -notmatch '\A[^@<>\s]+@[^@<>\s]+\z') { Stop-Sync "Git 名稱或電子郵件格式錯誤" }
Write-Info "設定來源：$RepoUrl"
if ($isGitHub) {
    if (-not (Find-Command 'gh')) { Stop-Sync "找不到 GitHub CLI，請先執行「安裝開發環境.cmd」" }
    & gh.exe auth status --hostname github.com 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        if (-not $Yes) { & gh.exe auth login --hostname github.com --git-protocol https --web }
        if ($LASTEXITCODE -ne 0) { Stop-Sync "請先執行 gh auth login" }
    }
    & gh.exe auth setup-git --hostname github.com
    if ($LASTEXITCODE -ne 0) { Stop-Sync "無法設定 GitHub 登入" }
}
if (-not $hasHead) {
    & git.exe ls-remote --exit-code $RepoUrl refs/heads/main | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Sync "讀不到設定庫的 main，請確認網址、登入和權限" }
    if (-not (Test-Path -LiteralPath $ConfigDir)) { [void][IO.Directory]::CreateDirectory($ConfigDir) }
    if (-not $isRepo -and (Invoke-Git init -q -b main) -ne 0) { Stop-Sync "git init 失敗" }
    if (-not $origin -and (Invoke-Git remote add origin $RepoUrl) -ne 0) { Stop-Sync "無法設定遠端" }
}
$expected = if ($origin) { $origin } else { $RepoUrl }
$pushUrls = @(& git.exe -C $ConfigDir remote get-url --push --all origin)
if ($pushUrls.Count -ne 1 -or $pushUrls[0] -cne $expected) { Stop-Sync "上傳與下載的網址不同，已停止" }
if ((Invoke-Git fetch -q origin refs/heads/main:refs/remotes/origin/main) -ne 0) { Stop-Sync "下載設定失敗" }
$tree = @(& git.exe -C $ConfigDir -c core.quotepath=off ls-tree -r origin/main)
if ($LASTEXITCODE -ne 0) { Stop-Sync "無法讀取遠端檔案清單" }
if ($tree -match '\t\.credentials\.json$') { Stop-Sync "遠端追蹤了 .credentials.json，已停止" }
if (-not ($tree -cmatch '\t\.gitignore$')) { Stop-Sync "請在設定庫加入 .gitignore 並排除 .credentials.json。" }
if ((Invoke-Git config --local -- user.name $GitName) -ne 0 -or (Invoke-Git config --local -- user.email $GitEmail) -ne 0) { Stop-Sync "無法寫入 Git 身分" }

if ($hasHead) {
    Write-Step "同步設定"
    if (-not (Test-CredentialSafe)) { Exit-Script 1 }
    if ($UseRepoScripts -and (Test-Path -LiteralPath (Join-Path $ConfigDir 'sync.ps1'))) {
        if ((Invoke-RepoScript 'sync.ps1') -ne 0) { Stop-Sync "sync.ps1 失敗" }
        $before = [string](& git.exe -C $ConfigDir status --porcelain -- settings.json)
        Set-Retention
        if (-not $before -and (& git.exe -C $ConfigDir status --porcelain -- settings.json)) {
            if ((Invoke-RepoScript 'sync.ps1') -ne 0) { Stop-Sync "sync.ps1 失敗" }
        }
    } else {
        if ((Invoke-Git add -u) -ne 0) { Stop-Sync "無法暫存修改" }
        if ((Invoke-Git diff --cached --quiet) -ne 0 -and (Invoke-Git commit -q -m 'Update Claude settings') -ne 0) { Stop-Sync "git commit 失敗" }
        if ((Invoke-Git rebase -q origin/main) -ne 0) { Stop-Sync "合併衝突，請處理 rebase。沒有上傳任何檔案。" }
        if (-not (Test-CredentialSafe)) { Exit-Script 1 }
        Set-Retention
        if ((Invoke-Git diff --quiet '--' settings.json) -ne 0 -and (Invoke-Git commit -q -m 'Keep chat history for 3650 days' '--' settings.json) -ne 0) { Stop-Sync "git commit 失敗" }
        if ((& git.exe -C $ConfigDir rev-parse HEAD) -ne (& git.exe -C $ConfigDir rev-parse origin/main)) {
            $changes = & git.exe -C $ConfigDir log -1 --format=%H origin/main..HEAD -- ':(icase).credentials.json'
            if ($LASTEXITCODE -ne 0 -or $changes) { Stop-Sync "待上傳的提交可能包含憑證，已停止" }
            if ((Invoke-Git push -q origin HEAD:main) -ne 0) { Stop-Sync "上傳失敗" }
        }
    }
    Write-Ok "同步完成"
    Invoke-Check
    Invoke-Mcp
    Exit-Script 0
}

Write-Step "第一次設定，備份會被覆蓋的檔案"
if (-not $Yes -and (Get-Process -Name claude -ErrorAction SilentlyContinue)) {
    if ((Read-Host "Claude 正在執行。關閉後輸入 Y 繼續") -notmatch '^[Yy]') { Stop-Sync "已取消" }
}
$overwrite = @()
foreach ($line in $tree) {
    if ($line -notmatch '^100\d{3} blob ([0-9a-f]+)\t([^"].*)$') { Stop-Sync "設定庫中有符號連結、子模組或無法處理的路徑。" }
    $sha = $Matches[1]; $rel = $Matches[2]
    $full = Join-Path $ConfigDir ($rel -replace '/', '\')
    $part = $full
    while ($part -and $part -ne $ConfigDir.TrimEnd('\', '/')) {
        if (Test-Path -LiteralPath $part) {
            $item = Get-Item -LiteralPath $part -Force -ErrorAction Stop
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($item.PSIsContainer -eq ($part -eq $full))) {
                Stop-Sync "有檔案或目錄會阻擋設定檔，請先移開再重試: $part"
            }
        }
        $part = Split-Path -Path $part -Parent
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    $localSha = [string](& git.exe -C $ConfigDir hash-object --path=$rel -- $full | Select-Object -First 1)
    if ($localSha -ne $sha) { $overwrite += $rel }
}
if ($overwrite.Count -eq 0) {
    Write-Ok "沒有檔案會被覆蓋，不需要備份"
} else {
    Write-Warn "這台有 $($overwrite.Count) 個檔案會被 repo 的版本覆蓋："
    foreach ($f in $overwrite) { Write-Host "         $f" }
    if (-not $Yes) {
        $answer = Read-Host "    會先備份再覆蓋。輸入 Y 繼續，其他鍵取消"
        if ($answer -notmatch '^[Yy]') { Write-Info "已取消，沒有覆蓋任何檔案。"; Exit-Script 1 }
    }
    $backup = '{0}-backup-{1}' -f $ConfigDir.TrimEnd('\'), (Get-Date -Format 'yyyyMMdd-HHmmss')
    try {
        foreach ($f in $overwrite) {
            $dest = Join-Path $backup ($f -replace '/', '\')
            New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
            Copy-Item -LiteralPath (Join-Path $ConfigDir ($f -replace '/', '\')) -Destination $dest -Force -ErrorAction Stop
        }
    } catch {
        Write-Fail "備份失敗，已停止，沒有覆蓋任何檔案：$($_.Exception.Message)"
        Exit-Script 1
    }
    Write-Ok "已備份到：$backup"
}

Write-Step "套用設定"
if ((Invoke-Git checkout -q -f -B main --track origin/main) -ne 0) { Write-Fail "拉設定失敗，請看上面的訊息。"; Exit-Script 1 }
Write-Ok "設定已套用"
if (-not (Test-CredentialSafe)) { Exit-Script 1 }
Set-Retention
Invoke-Check
Invoke-Mcp
Write-Info "完成。請開啟 Claude Code 檢查設定，並在 /mcp 完成需要的登入。"
Exit-Script 0
