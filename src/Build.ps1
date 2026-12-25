# 建置中英文 Windows 和 Linux 下載包與 SHA-256 校驗檔。
# 用法：powershell -ExecutionPolicy Bypass -File .\src\Build.ps1
$ErrorActionPreference = 'Stop'
$src  = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $src
$dist = Join-Path $root 'dist'
$version = '1.6.0.0'

# ---- 檢查：語法，以及中英文版安裝程式的參數和函式是否一致
function Get-ScriptShape([string]$Path) {
    $err = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$err)
    if ($err.Count) { throw "$Path 有語法錯誤：$($err[0].Message)" }
    $params = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    $funcs  = @($ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
    return (($params + '|' + $funcs) -join ',')
}
$zh = Get-ScriptShape "$src\zh\Setup-DevEnv.ps1"
$en = Get-ScriptShape "$src\en\Setup-DevEnv.ps1"
$syncZh = Get-ScriptShape "$src\zh\Sync-ClaudeConfig.ps1"
$syncEn = Get-ScriptShape "$src\en\Sync-ClaudeConfig.ps1"
if ($syncZh -ne $syncEn) { throw '中英文版的同步參數或函式不一致' }
foreach ($name in '安裝開發環境.sh','新電腦同步.sh','Install-DevEnv.sh','Sync-ClaudeConfig.sh') {
    $bytes = [IO.File]::ReadAllBytes("$root\Linux\$name")
    if ($bytes[0] -ne 35 -or $bytes -contains 13) { throw "$name 需要 LF 換行且不能有 BOM" }
}
[void][IO.Directory]::CreateDirectory($dist)
if ($zh -ne $en) { Write-Host "中英文版的參數或函式不一致，請先同步：`n  zh: $zh`n  en: $en" -ForegroundColor Red; exit 1 }

# ---- 把 .ps1 包進 .cmd，成為單一檔案（執行時解到 %TEMP%，結束後刪除）
$header = @(
    '@echo off'
    'setlocal DisableDelayedExpansion'
    'set "SELF=%~f0"'
    'set "PSFILE=%TEMP%\aisetup-%RANDOM%%RANDOM%.ps1"'
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:SELF,[Text.Encoding]::UTF8); [IO.File]::WriteAllText($env:PSFILE,$t.Substring($t.IndexOf(''#PS-''+''BEGIN'',[StringComparison]::Ordinal)),(New-Object Text.UTF8Encoding $true))"'
    'if errorlevel 1 exit /b 1'
    'if not exist "%PSFILE%" (echo Failed to extract the script to %TEMP% & pause & exit /b 1)'
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PSFILE%" %*'
    'set "RC=%errorlevel%"'
    'del "%PSFILE%" >nul 2>&1'
    'exit /b %RC%'
    '#PS-BEGIN'
) -join "`r`n"
function New-Launcher([string]$ScriptPath, [string]$Destination) {
    $body = [IO.File]::ReadAllText($ScriptPath) -replace "`r?`n", "`r`n"
    [IO.File]::WriteAllText($Destination, "$header`r`n$body", (New-Object Text.UTF8Encoding $false))
    Write-Host "OK  $Destination" -ForegroundColor Green
}
# 根目錄的成品檔名帶版本號；壓縮檔內維持固定檔名，和說明檔一致
$tag = 'v' + ([version]$version).ToString(3)
$stage = Join-Path ([IO.Path]::GetTempPath()) "aisetup-build-$PID"
[void][IO.Directory]::CreateDirectory($stage)
New-Launcher "$src\zh\Setup-DevEnv.ps1" "$stage\安裝開發環境.cmd"
New-Launcher "$src\zh\Sync-ClaudeConfig.ps1" "$stage\新電腦同步.cmd"
foreach ($n in '安裝開發環境', '新電腦同步') { Copy-Item -LiteralPath "$stage\$n.cmd" -Destination "$root\$n-$tag.cmd" -Force }
New-Launcher "$src\en\Sync-ClaudeConfig.ps1" "$dist\Sync-ClaudeConfig.cmd"

# ---- 英文版：編譯 .exe 並壓縮
if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not (Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue)) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null }
    Install-Module -Name ps2exe -Scope CurrentUser -Repository PSGallery -Force
}
Import-Module ps2exe
Invoke-ps2exe -inputFile "$src\en\Setup-DevEnv.ps1" -outputFile "$src\en\Setup-DevEnv.exe" -title 'AI Dev Environment Setup' `
    -description 'Claude Code / Codex / Antigravity / Muse Code / Grok Build installer' -product 'DevEnvSetup' -version $version -noConfigFile | Out-Null
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

# 重建 v1.5.0 及舊版時，保留原本的 GitHub 下載檔名。
$zipPrefix = if ([version]$version -ge [version]'1.5.1') { "AI-venv-Setup-$tag" } else { 'AI-venv-Setup' }

# 只打包清單上的檔案，避免誤收舊程式、測試紀錄和私人設定。
function New-ReleaseZip([string]$Name, [string[]]$Files) {
    $base = "$zipPrefix-$Name"
    $zip = Join-Path $dist "$base.zip"
    $tmp = "$zip.$([guid]::NewGuid().ToString('N')).tmp"
    $archive = [IO.Compression.ZipFile]::Open($tmp, 'Create')
    try {
        foreach ($file in $Files) {
            $leaf = [IO.Path]::GetFileName($file)
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file, "$base/$leaf", 'Optimal')
        }
    } finally { $archive.Dispose() }
    if ([IO.File]::Exists($zip)) { [IO.File]::Replace($tmp, $zip, [System.Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move($tmp, $zip) }
    Write-Host "OK  $zip" -ForegroundColor Green
    return ('{0}  {1}.zip' -f (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant(), $base)
}

$hashes = @(
    New-ReleaseZip 'Windows-zh-TW' @("$stage\安裝開發環境.cmd", "$stage\新電腦同步.cmd", "$root\README.zh-TW.md")
    New-ReleaseZip 'Windows-en' @("$src\en\Install-DevEnv.cmd", "$src\en\Setup-DevEnv.ps1", "$src\en\Setup-DevEnv.exe", "$dist\Sync-ClaudeConfig.cmd", "$src\en\README.txt")
    New-ReleaseZip 'Linux-zh-TW' @("$root\Linux\安裝開發環境.sh", "$root\Linux\新電腦同步.sh", "$root\README.zh-TW.md")
    New-ReleaseZip 'Linux-en' @("$root\Linux\Install-DevEnv.sh", "$root\Linux\Sync-ClaudeConfig.sh", "$root\README.md")
)
[IO.File]::WriteAllText("$dist\SHA256SUMS.txt", ($hashes -join "`n") + "`n", [Text.Encoding]::ASCII)
Remove-Item -LiteralPath $stage -Recurse -Force
