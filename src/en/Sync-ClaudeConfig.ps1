#Requires -Version 5.1
# Sync your own Claude settings. On first run supply a private repository, name and email.
# Only use -UseRepoScripts if you have reviewed sync.ps1 and check.ps1 in that repository.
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
if ($PSVersionTable.PSEdition -ne 'Core') {
    $env:PSModulePath = (@($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -notmatch '\\PowerShell\\(7\\|Modules)|\\microsoft\.powershell_' }) -join ';')
}
$env:Path = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'), $env:Path) -join ';'

function Write-Step([string]$Text) { Write-Host ""; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Info([string]$Text) { Write-Host "    $Text" -ForegroundColor Gray }
function Write-Ok([string]$Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "    [!]  $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host "    [X]  $Text" -ForegroundColor Red }

function Exit-Script([int]$Code) {
    Write-Host ""
    if (-not $NoPause) { [void](Read-Host "Press Enter to exit") }
    exit $Code
}

function Get-NormalizedUrl([string]$Url) {
    return ($Url.Trim() -replace '^git@github\.com:', 'https://github.com/' -replace '\\', '/' -replace '\.git/?$', '').TrimEnd('/').ToLowerInvariant()
}

function Invoke-Git {
    & git.exe -C $ConfigDir @args | Out-Host
    return $LASTEXITCODE
}

function Test-CredentialSafe {
    & git.exe -C $ConfigDir ls-files --error-unmatch .credentials.json 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Fail "Git tracks .credentials.json. Stop and remove credentials from version control."; return $false }
    & git.exe -C $ConfigDir check-ignore -q .credentials.json 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Fail "Exclude .credentials.json in .gitignore before syncing."; return $false }
    Write-Ok "The credentials file is ignored."
    return $true
}

function Invoke-RepoScript([string]$Name) {
    $path = Join-Path $ConfigDir $Name
    if (-not (Test-Path -LiteralPath $path)) { Write-Warn "Skipping missing $Name"; return -1 }
    Push-Location -LiteralPath $ConfigDir
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $path | Out-Host; return $LASTEXITCODE }
    finally { Pop-Location }
}

function Set-Retention {
    if (-not (Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue)) { Write-Warn "Node.js is unavailable. Skipping chat retention."; return }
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
    if (-not $? -or $LASTEXITCODE -ne 0) { Write-Warn "Could not set retention. Check Node.js and settings.json. Continuing sync."; return }
    Write-Ok "Claude chat retention set to 3650 days."
}

function Invoke-Check {
    Write-Step "Checks"
    if (& git.exe -C $ConfigDir status --porcelain) { Write-Warn "Local changes remain. Review new files and use git add to include specific files." }
    if (-not $UseRepoScripts) { return }
    $code = Invoke-RepoScript 'check.ps1'
    if ($code -gt 0) { Write-Warn "check.ps1 exited with code $code. Review its output." }
}

$script:McpNames = @('context7', 'playwright', 'github')
$script:TokenVar = 'GITHUB_PERSONAL_ACCESS_TOKEN'

function Find-Command([string]$Name) {
    return (Get-Command "$Name.exe", "$Name.cmd" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}

function Add-ClaudeMcp {
    $claude = Find-Command 'claude'
    if (-not $claude) { Write-Warn "Claude Code is missing. Skipping."; return }
    $have = (& $claude plugin list 2>$null | Out-String)
    $todo = @($script:McpNames | Where-Object { $have -notmatch [regex]::Escape("$_@") })
    if ($todo.Count -eq 0) { Write-Ok "Claude Code already has $($script:McpNames -join ', ')"; return }
    if ((& $claude plugin marketplace list 2>$null | Out-String) -notmatch 'claude-plugins-official') {
        & $claude plugin marketplace add anthropics/claude-plugins-official | Out-Null
    }
    foreach ($n in $todo) {
        & $claude plugin install "$n@claude-plugins-official" --scope user | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Ok "Claude Code configured $n" } else { Write-Fail "Claude Code could not configure $n" }
    }
}

function Add-CodexMcp {
    if (-not (Find-Command 'codex')) { Write-Warn "Codex is missing. Skipping."; return }
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    $file = Join-Path $codexHome 'config.toml'
    $text = if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllText($file) } else { '' }
    $block = @{
        context7   = "[mcp_servers.context7]`nurl = `"https://mcp.context7.com/mcp`"`n"
        playwright = "[mcp_servers.playwright]`ncommand = `"cmd`"`nargs = [`"/d`", `"/c`", `"npx`", `"-y`", `"@playwright/mcp@latest`", `"--browser`", `"msedge`", `"--isolated`", `"--headless`"]`n"
        github     = "[mcp_servers.github]`nurl = `"https://api.githubcopilot.com/mcp/`"`nbearer_token_env_var = `"$script:TokenVar`"`n"
    }
    $todo = @($script:McpNames | Where-Object { $text -notmatch ('(?m)^\s*\[mcp_servers\."?' + $_ + '"?\]') })
    if ($todo.Count -eq 0) { Write-Ok "Codex already has $($script:McpNames -join ', ')"; return }
    try {
        New-Item -ItemType Directory -Path $codexHome -Force -ErrorAction Stop | Out-Null
        if ($text) { Copy-Item -LiteralPath $file -Destination ("{0}.bak-{1}" -f $file, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force -ErrorAction Stop }
        $new = $text
        if ($new -and -not $new.EndsWith("`n")) { $new += "`n" }
        foreach ($n in $todo) { $new += "`n" + $block[$n] }
        [IO.File]::WriteAllText($file, $new, (New-Object Text.UTF8Encoding $false))
        & (Find-Command 'codex') mcp list 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            if ($text) { [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $false)) } else { Remove-Item -LiteralPath $file -Force }
            Write-Fail "Codex could not read the new configuration. Restored the original."
            return
        }
        Write-Ok "Codex configured $($todo -join ', ')"
    } catch { Write-Fail "Codex could not write the configuration. $($_.Exception.Message)" }
}

function Add-AgyMcp {
    $agy = Find-Command 'agy'
    if (-not $agy) { Write-Warn "Antigravity is missing. Skipping."; return }
    $have = (& $agy mcp list 2>$null | Out-String)
    $todo = @($script:McpNames | Where-Object { $have -notmatch ('(?m)^\s*' + $_ + '\s') })
    if ($todo.Count -eq 0) { Write-Ok "Antigravity already has $($script:McpNames -join ', ')"; return }
    foreach ($n in $todo) {
        switch ($n) {
            'context7'   { & $agy mcp add context7 'https://mcp.context7.com/mcp' | Out-Null }
            'playwright' { & $agy mcp add playwright '--' cmd /d /c npx -y '@playwright/mcp@latest' --browser msedge --isolated --headless | Out-Null }
            'github'     { & $agy mcp add github '--' cmd /d /c npx -y mcp-remote 'https://api.githubcopilot.com/mcp/' --header ('Authorization:Bearer ${' + $script:TokenVar + '}') | Out-Null }
        }
        if ($LASTEXITCODE -eq 0) { Write-Ok "Antigravity configured $n" } else { Write-Fail "Antigravity could not configure $n" }
    }
}

function Set-GitHubToken {
    if ([Environment]::GetEnvironmentVariable($script:TokenVar, 'User') -or [Environment]::GetEnvironmentVariable($script:TokenVar, 'Machine')) {
        Write-Ok "GitHub MCP token already configured"; return
    }
    Write-Warn "GitHub MCP needs a token. None is configured."
    if ($Yes -or -not (Find-Command 'gh')) { Write-Info "Run again interactively with GitHub CLI installed to configure the token."; return }
    Write-Info "You can save your GitHub CLI token in the user environment variable $script:TokenVar."
    Write-Info "Any program running under this Windows account could use your GitHub permissions."
    if ((Read-Host "    Enter Y to enable this or any other key to skip") -notmatch '^[Yy]') { Write-Info "Skipped. Other MCP servers are unaffected."; return }
    $token = [string](& gh.exe auth token --hostname github.com 2>$null | Select-Object -First 1)
    if (-not $token) { Write-Fail "Token unavailable. Run gh auth login first."; return }
    [Environment]::SetEnvironmentVariable($script:TokenVar, $token.Trim(), 'User')
    Write-Ok "Configured. Restart your terminal and AI tools."
}

function Invoke-Mcp {
    if ($SkipMcp) { return }
    Write-Step "Configure MCP servers"
    if (-not (Find-Command 'npx')) { Write-Warn "Playwright and GitHub on Antigravity require npx. Run Install-DevEnv.cmd" }
    Add-ClaudeMcp
    Add-CodexMcp
    Add-AgyMcp
    Set-GitHubToken
}

function Stop-Sync([string]$Text) { Write-Fail $Text; Exit-Script 1 }
function Read-Required([string]$Label, [string]$Option) {
    if ($Yes) { Stop-Sync "Supply $Option or omit -Yes." }
    $answer = Read-Host $Label
    if ([string]::IsNullOrWhiteSpace($answer)) { Stop-Sync "Missing $Option. Stopping." }
    return $answer.Trim()
}

$Host.UI.RawUI.WindowTitle = 'Sync Claude settings'
Write-Host "============================================================" -ForegroundColor Magenta
Write-Host "  Sync Claude settings" -ForegroundColor Magenta
Write-Host "============================================================" -ForegroundColor Magenta
$ConfigDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigDir)
Write-Info "Configuration directory: $ConfigDir"

if (-not (Find-Command 'git')) { Stop-Sync "Git is missing. Run Install-DevEnv.cmd" }
$isRepo = Test-Path -LiteralPath (Join-Path $ConfigDir '.git')
$hasHead = $false
$origin = ''
if ($isRepo) {
    & git.exe -C $ConfigDir rev-parse --git-dir 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Sync "The configuration directory is not a valid Git working tree." }
    & git.exe -C $ConfigDir rev-parse --verify -q HEAD 2>$null | Out-Null
    $hasHead = ($LASTEXITCODE -eq 0)
    $origin = [string](& git.exe -C $ConfigDir config --get remote.origin.url)
    if ($hasHead -and -not $origin) { Stop-Sync "The existing repository has no origin. Stopping." }
    if (-not $RepoUrl) { $RepoUrl = $origin }
    if (-not $GitName) { $GitName = [string](& git.exe -C $ConfigDir config --local user.name) }
    if (-not $GitEmail) { $GitEmail = [string](& git.exe -C $ConfigDir config --local user.email) }
}
if (-not $RepoUrl) { $RepoUrl = Read-Required 'Your private configuration repository URL (no passwords or tokens)' '-RepoUrl' }
$isGitHub = $RepoUrl -cmatch '^https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$'
if (-not $isGitHub -and $RepoUrl -cnotmatch '^git@github\.com:[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$' -and
    -not ($RepoUrl -match '^[a-z]:[\\/]' -and (Test-Path -LiteralPath $RepoUrl -PathType Container))) {
    Stop-Sync "Use a GitHub HTTPS or SSH URL, or the absolute path of a local repository."
}
if ($origin -and (Get-NormalizedUrl $origin) -ne (Get-NormalizedUrl $RepoUrl)) { Stop-Sync "The supplied repository differs from the existing origin. Stopping." }
if ($hasHead) {
    if ((& git.exe -C $ConfigDir symbolic-ref -q --short HEAD) -cne 'main' -or
        (Test-Path -LiteralPath "$ConfigDir\.git\MERGE_HEAD") -or
        (Test-Path -LiteralPath "$ConfigDir\.git\rebase-merge") -or
        (Test-Path -LiteralPath "$ConfigDir\.git\rebase-apply")) { Stop-Sync "Finish any merge or rebase and switch to main before syncing." }
}
if (-not $GitName) { $GitName = Read-Required 'Git commit name' '-GitName' }
if (-not $GitEmail) { $GitEmail = Read-Required 'Git commit email (GitHub noreply is fine)' '-GitEmail' }
if ([string]::IsNullOrWhiteSpace($GitName) -or $GitName -match '[<>\p{Cc}]' -or $GitEmail -notmatch '\A[^@<>\s]+@[^@<>\s]+\z') { Stop-Sync "Invalid Git name or email." }
Write-Info "Configuration source: $RepoUrl"
if ($isGitHub) {
    if (-not (Find-Command 'gh')) { Stop-Sync "GitHub CLI is missing. Run Install-DevEnv.cmd" }
    & gh.exe auth status --hostname github.com 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        if (-not $Yes) { & gh.exe auth login --hostname github.com --git-protocol https --web }
        if ($LASTEXITCODE -ne 0) { Stop-Sync "Run gh auth login first." }
    }
    & gh.exe auth setup-git --hostname github.com
    if ($LASTEXITCODE -ne 0) { Stop-Sync "Could not configure GitHub authentication." }
}
if (-not $hasHead) {
    & git.exe ls-remote --exit-code $RepoUrl refs/heads/main | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Sync "Cannot access main. Check the URL, login and repository access." }
    if (-not (Test-Path -LiteralPath $ConfigDir)) { [void][IO.Directory]::CreateDirectory($ConfigDir) }
    if (-not $isRepo -and (Invoke-Git init -q -b main) -ne 0) { Stop-Sync "git init failed" }
    if (-not $origin -and (Invoke-Git remote add origin $RepoUrl) -ne 0) { Stop-Sync "Could not set the remote." }
}
$expected = if ($origin) { $origin } else { $RepoUrl }
$pushUrls = @(& git.exe -C $ConfigDir remote get-url --push --all origin)
if ($pushUrls.Count -ne 1 -or $pushUrls[0] -cne $expected) { Stop-Sync "Push and fetch URLs differ. Stopping." }
if ((Invoke-Git fetch -q origin refs/heads/main:refs/remotes/origin/main) -ne 0) { Stop-Sync "Failed to fetch settings." }
$tree = @(& git.exe -C $ConfigDir -c core.quotepath=off ls-tree -r origin/main)
if ($LASTEXITCODE -ne 0) { Stop-Sync "Could not read the remote file list." }
if ($tree -match '\t\.credentials\.json$') { Stop-Sync "The remote tracks .credentials.json. Stopping." }
if (-not ($tree -cmatch '\t\.gitignore$')) { Stop-Sync "The configuration repository must include a .gitignore that excludes .credentials.json." }
if ((Invoke-Git config --local -- user.name $GitName) -ne 0 -or (Invoke-Git config --local -- user.email $GitEmail) -ne 0) { Stop-Sync "Could not save the local Git identity." }

if ($hasHead) {
    Write-Step "Sync settings"
    if (-not (Test-CredentialSafe)) { Exit-Script 1 }
    if ($UseRepoScripts -and (Test-Path -LiteralPath (Join-Path $ConfigDir 'sync.ps1'))) {
        if ((Invoke-RepoScript 'sync.ps1') -ne 0) { Stop-Sync "sync.ps1 failed" }
        $before = [string](& git.exe -C $ConfigDir status --porcelain -- settings.json)
        Set-Retention
        if (-not $before -and (& git.exe -C $ConfigDir status --porcelain -- settings.json)) {
            if ((Invoke-RepoScript 'sync.ps1') -ne 0) { Stop-Sync "sync.ps1 failed" }
        }
    } else {
        if ((Invoke-Git add -u) -ne 0) { Stop-Sync "Could not stage changes." }
        if ((Invoke-Git diff --cached --quiet) -ne 0 -and (Invoke-Git commit -q -m 'Update Claude settings') -ne 0) { Stop-Sync "git commit failed" }
        if ((Invoke-Git rebase -q origin/main) -ne 0) { Stop-Sync "Rebase failed. Resolve conflicts before syncing again. No files were pushed." }
        if (-not (Test-CredentialSafe)) { Exit-Script 1 }
        Set-Retention
        if ((Invoke-Git diff --quiet '--' settings.json) -ne 0 -and (Invoke-Git commit -q -m 'Keep chat history for 3650 days' '--' settings.json) -ne 0) { Stop-Sync "git commit failed" }
        if ((& git.exe -C $ConfigDir rev-parse HEAD) -ne (& git.exe -C $ConfigDir rev-parse origin/main)) {
            $changes = & git.exe -C $ConfigDir log -1 --format=%H origin/main..HEAD -- ':(icase).credentials.json'
            if ($LASTEXITCODE -ne 0 -or $changes) { Stop-Sync "Pending commits may contain credentials. Stopping." }
            if ((Invoke-Git push -q origin HEAD:main) -ne 0) { Stop-Sync "Push failed." }
        }
    }
    Write-Ok "Sync complete."
    Invoke-Check
    Invoke-Mcp
    Exit-Script 0
}

Write-Step "First run - back up files before overwriting"
if (-not $Yes -and (Get-Process -Name claude -ErrorAction SilentlyContinue)) {
    if ((Read-Host "Claude is running. Close it and enter Y to continue") -notmatch '^[Yy]') { Stop-Sync "Cancelled" }
}
$overwrite = @()
foreach ($line in $tree) {
    if ($line -notmatch '^100\d{3} blob ([0-9a-f]+)\t([^"].*)$') { Stop-Sync "The selected repository contains a symlink, submodule or unsupported path." }
    $sha = $Matches[1]; $rel = $Matches[2]
    $full = Join-Path $ConfigDir ($rel -replace '/', '\')
    $part = $full
    while ($part -and $part -ne $ConfigDir.TrimEnd('\', '/')) {
        if (Test-Path -LiteralPath $part) {
            $item = Get-Item -LiteralPath $part -Force -ErrorAction Stop
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($item.PSIsContainer -eq ($part -eq $full))) {
                Stop-Sync "A file or directory blocks checkout. Move it aside and retry: $part"
            }
        }
        $part = Split-Path -Path $part -Parent
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    $localSha = [string](& git.exe -C $ConfigDir hash-object --path=$rel -- $full | Select-Object -First 1)
    if ($localSha -ne $sha) { $overwrite += $rel }
}
if ($overwrite.Count -eq 0) {
    Write-Ok "No files will be overwritten. No backup needed."
} else {
    Write-Warn "The following $($overwrite.Count) files will be replaced by the remote versions."
    foreach ($f in $overwrite) { Write-Host "         $f" }
    if (-not $Yes) {
        $answer = Read-Host "    Files will be backed up before replacement. Enter Y to continue or any other key to cancel"
        if ($answer -notmatch '^[Yy]') { Write-Info "Cancelled. No files were overwritten."; Exit-Script 1 }
    }
    $backup = '{0}-backup-{1}' -f $ConfigDir.TrimEnd('\'), (Get-Date -Format 'yyyyMMdd-HHmmss')
    try {
        foreach ($f in $overwrite) {
            $dest = Join-Path $backup ($f -replace '/', '\')
            New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
            Copy-Item -LiteralPath (Join-Path $ConfigDir ($f -replace '/', '\')) -Destination $dest -Force -ErrorAction Stop
        }
    } catch {
        Write-Fail "Backup failed. No files were overwritten: $($_.Exception.Message)"
        Exit-Script 1
    }
    Write-Ok "Backup saved to $backup"
}

Write-Step "Apply settings"
if ((Invoke-Git checkout -q -f -B main --track origin/main) -ne 0) { Write-Fail "Checkout failed. Review the messages above."; Exit-Script 1 }
Write-Ok "Settings applied."
if (-not (Test-CredentialSafe)) { Exit-Script 1 }
Set-Retention
Invoke-Check
Invoke-Mcp
Write-Info "Done. Check your settings in Claude Code and use /mcp to sign in as needed."
Exit-Script 0
