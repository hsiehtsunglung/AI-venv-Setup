# AI-venv-Setup

[English guide](README.md)

在 Windows、Ubuntu 或 Debian 安裝 AI 開發工具。只需要安裝工具時，跑完「安裝開發環境」就可以了。想在多台電腦之間同步自己的 Claude 設定，再使用「新電腦同步」。

## 下載

到 GitHub 的 **Releases** 選擇最新版本，依作業系統與語言下載 ZIP，完整解壓縮後再執行。頁面下方的 Source code 原始碼壓縮檔沒有包含建置好的 Windows 啟動檔。

| 系統 | 繁體中文 | 英文 |
| --- | --- | --- |
| 64 位元 Windows 10／11 | `AI-venv-Setup-<版本>-Windows-zh-TW.zip` | `AI-venv-Setup-<版本>-Windows-en.zip` |
| Ubuntu、Debian，含 WSL | `AI-venv-Setup-<版本>-Linux-zh-TW.zip` | `AI-venv-Setup-<版本>-Linux-en.zip` |

表中的 `<版本>` 包含開頭的 `v`，例如 `v1.6.0`。v1.5.0 的 ZIP 檔名省略 `-<版本>`。

在存放 ZIP 的資料夾中，用 PowerShell 執行 `Get-FileHash .\AI-venv-Setup*-Windows-*.zip | Format-List Path,Hash`，或在 Linux 執行 `sha256sum AI-venv-Setup*-Linux-*.zip`。請依完整檔名，將 SHA-256 與同一版的 `SHA256SUMS.txt` 比對。

## 安裝開發環境

請用一般使用者帳號執行。程式會從網路下載第三方軟體、設定 PATH，並略過大部分已安裝的工具。先確認腳本內容，遇到權限提示時請核對軟體和發行者。

**Windows** 雙擊 `安裝開發環境.cmd`。安裝 WSL 和 Ubuntu 可能需要重新開機。英文版使用 `Install-DevEnv.cmd`，請保留整個資料夾。英文版另附未簽章的 `Setup-DevEnv.exe`，請遵守所在組織的軟體政策。

要更新現有工具時，請先關閉 PowerShell 7，在解壓縮後的資料夾開啟命令提示字元，執行下列指令。

```cmd
安裝開發環境.cmd -Update
```

**Linux** 在解壓縮後的資料夾執行第一行。需要權限時程式會自行要求 sudo。第二行只在要更新現有工具時使用。其他選項請執行 `bash 安裝開發環境.sh --help`。

```bash
bash 安裝開發環境.sh
bash 安裝開發環境.sh --update
```

完成後重新開啟終端機，分別執行 `claude`、`codex`、`agy`、`muse`、`grok` 登入，再到 Claude Code 輸入 `/mcp` 完成需要登入的 MCP。Tailscale 在 Windows 從開始功能表開啟後登入，在 Linux 執行 `sudo tailscale up`。若有失敗或逾時，請查看結果表與畫面上的紀錄檔路徑。更新失敗時請保留更新參數重試。

| 平台 | 安裝項目與影響 |
| --- | --- |
| 兩者都有 | Git、GitHub CLI、Node.js LTS、Python、uv、markdown、pypdf、PySide6、Claude Code、Codex CLI、Antigravity CLI、Muse Code、Grok Build、Tailscale（WSL 內略過，請用 Windows 版） |
| Windows | PowerShell 7、VS Code、Claude Desktop、WSL 和 Ubuntu。可加 `-SkipWsl` 略過 WSL。程式會視需要補裝 winget。若無群組原則管理，且原本是 Restricted 或 AllSigned，會將使用者的執行原則設為 RemoteSigned。 |
| Linux | 支援 x86_64、arm64。VS Code 和 Claude Desktop 只在有桌面且非 WSL 時安裝。amd64 會另裝 Google Chrome 供 Playwright 使用。 |

要略過 Muse Code 或 Grok Build，Windows 可加 `-SkipMuse` 或 `-SkipGrok`，Linux 可加 `--skip muse` 或 `--skip grok`。Grok Build 也有 `agent` 指令。若電腦上已有同名指令，請用 `grok` 啟動 Grok Build。可用 Windows 的 `where.exe agent` 或 Linux 的 `type -a agent` 查看各版本的位置。要略過 Tailscale，Windows 可加 `-SkipTailscale`，Linux 可加 `--skip tailscale`。若正透過 Tailscale 遠端連線，更新時請略過它，以免連線中斷。

安裝的最後一步會分別替 Claude Code、Codex、Antigravity、Muse Code 和 Grok Build 接上 Context7、Playwright 和 GitHub MCP，只補缺少的，已有的設定不會更動，結果表會列出每個工具有沒有接上。Claude Code 用官方外掛安裝，外掛內的 skill 會一起裝好。這五個工具的 skill 各自獨立，不會共用。Windows 可加 `-SkipMcp`，Linux 可加 `--skip mcp` 略過。GitHub MCP 需要權杖，程式會先詢問，可以拒絕。Windows 會把 GitHub CLI 的權杖存成使用者環境變數，還沒登入時會先開瀏覽器登入。Linux 只在 shell 啟動檔寫入一行，每次開終端機時向 GitHub CLI 取得。若啟用，同一 Windows 使用者或該 Linux 終端機啟動的其他程式也能讀取權杖。

Windows 預設保留現有 Python。首次安裝或加 `-Update` 會以 Python 3.14 為目標，確認可用後可能移除舊的 Python Launcher。舊版 Python 會留著，已裝的套件不會自動搬移。Linux 使用系統 Python 3，套件安裝在 `~/.venvs/ai`，使用前請執行 `source ~/.venvs/ai/bin/activate`。

## 選用的新電腦同步

請準備**自己信任的私人設定庫**。不要填入本專案的公開網址。

1. 設定庫的 `main` 分支要有已提交的 `.gitignore`，並排除 `.credentials.json`。只放檢查過的 `CLAUDE.md`、`settings.json` 和需要的 `skills/` 內容。請先確認設定中沒有金鑰或不適用的 hook。登入憑證和對話紀錄留在本機。
2. 關閉 Claude。Windows 雙擊 `新電腦同步.cmd`，Linux 執行 `bash 新電腦同步.sh`。
3. 第一次依序輸入 GitHub HTTPS 或 SSH 網址、Git 提交名稱與電子郵件，可用 GitHub noreply 信箱。網址請勿夾帶帳密或權杖。HTTPS 會透過 `gh` 登入，也可使用本機 Git 設定庫的絕對路徑。
4. 確認會被覆蓋的檔案。程式會將衝突檔案備份到 `~/.claude` 旁邊，網址和身分存入這個設定庫的本機 Git 設定。有 Node.js 時，會將 `cleanupPeriodDays` 設為 3650 天。若需修改既有設定檔，會先在設定庫外備份。
5. 日後跑同一支同步腳本，會提交已追蹤檔案的修改與刪除，以及手動暫存的新檔，接著整合 `origin/main` 並上傳待推送的提交。建議先用 `git -C ~/.claude status --short` 核對。新檔請逐一用 `git add` 指定。若發生衝突，請先處理再重試。

同步只處理設定庫。MCP 由「安裝開發環境」設定。放在設定庫 `skills/` 裡的 Claude skill 會跟著同步，新增的 skill 要先用 `git add` 加入。

自動執行可透過 `AISETUP_REPO_URL`、`AISETUP_GIT_NAME`、`AISETUP_GIT_EMAIL` 提供缺少的資料。`AISETUP_CONFIG_DIR` 可變更設定目錄。`-Yes` 或 `--yes` 會在備份後直接覆蓋。Windows 可加 `-UseRepoScripts` 使用設定庫內的 `sync.ps1` 和 `check.ps1`。請先檢查內容，這些腳本會自行決定執行動作及上傳範圍。

## 建置與測試

在 Windows 執行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\Build.ps1`。建置會使用 ps2exe 模組，若缺少會在使用者範圍安裝。四個 ZIP 和校驗檔會放在 `dist`。Linux 也可以直接使用 `Linux/` 裡的腳本。

Windows 執行 `python tests/sync_smoke.py`，Linux 執行 `python3 tests/sync_smoke.py`。測試使用暫存本機設定庫，不會安裝軟體或推送到 GitHub。
