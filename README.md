# AI-venv-Setup

[Traditional Chinese guide](README.zh-TW.md)

Install an AI development environment on Windows, Ubuntu or Debian. You can use the installer on its own. A separate, optional script syncs your Claude settings between computers.

## Download

Open **Releases**, choose the latest release and extract the ZIP for your platform. The two source archives on the release page do not include the built Windows launchers.

| System | English | Traditional Chinese |
| --- | --- | --- |
| Windows 10/11, 64-bit | `AI-venv-Setup-<version>-Windows-en.zip` | `AI-venv-Setup-<version>-Windows-zh-TW.zip` |
| Ubuntu or Debian, including WSL | `AI-venv-Setup-<version>-Linux-en.zip` | `AI-venv-Setup-<version>-Linux-zh-TW.zip` |

The `<version>` in the table includes the leading `v`, for example `v1.6.0`. The v1.5.0 ZIP filenames omit `-<version>`.

In the folder containing the ZIP, run `Get-FileHash .\AI-venv-Setup*-Windows-*.zip | Format-List Path,Hash` in PowerShell or `sha256sum AI-venv-Setup*-Linux-*.zip` on Linux. Compare the SHA-256 for the exact filename with the matching entry in `SHA256SUMS.txt` from the same release.

## Install

Run the installer as your regular user. You need an internet connection. Review the scripts and any requests for elevated privileges. Setup downloads software from third parties and updates your PATH. Previously installed tools are normally skipped.

**Windows** - Double-click `Install-DevEnv.cmd`. Keep the extracted files together. The English package also includes an unsigned `Setup-DevEnv.exe`. Use a method permitted by your organization. WSL and Ubuntu may require a restart. To update installed tools, close PowerShell 7 and run the following from Command Prompt in the extracted folder.

```cmd
Install-DevEnv.cmd -Update
```

**Linux** - In the extracted folder, run the first command below. The script requests sudo when required. Use the second command only to update existing tools. Run `bash Install-DevEnv.sh --help` for other options.

```bash
bash Install-DevEnv.sh
bash Install-DevEnv.sh --update
```

Restart your terminal after setup. Run `claude`, `codex`, `agy`, `muse` and `grok` separately to sign in, then run `/mcp` in Claude Code to sign in to the MCP servers that need it. To sign in to Tailscale, open it from the Start menu on Windows or run `sudo tailscale up` on Linux. If a step fails or times out, review the results and the log path shown on screen. Retry with the update flag if you were updating.

| Included | Details |
| --- | --- |
| Both platforms | Git, GitHub CLI, Node.js LTS, Python, uv, markdown, pypdf, PySide6, Claude Code, Codex CLI, Antigravity CLI, Muse Code, Grok Build and Tailscale (skipped inside WSL, use the Windows version) |
| Windows | PowerShell 7, VS Code, Claude Desktop, WSL and Ubuntu. Use `-SkipWsl` to omit WSL. Setup can install winget and set CurrentUser execution policy to RemoteSigned when Restricted or AllSigned applies without a group policy. |
| Linux | Ubuntu or Debian on x86_64 or arm64. VS Code and Claude Desktop require a desktop outside WSL. Google Chrome for Playwright is installed on amd64. |

To skip Muse Code or Grok Build, use `-SkipMuse` or `-SkipGrok` on Windows and `--skip muse` or `--skip grok` on Linux. Grok Build also provides an `agent` command. If another tool uses that name, run `grok` to start Grok Build. To see which commands are on your PATH, run `where.exe agent` on Windows or `type -a agent` on Linux. To skip Tailscale, use `-SkipTailscale` on Windows or `--skip tailscale` on Linux. Skip it when updating a computer you are connected to through Tailscale, because the connection can drop.

As its last step, setup configures the Context7, Playwright and GitHub MCP servers for Claude Code, Codex, Antigravity, Muse Code and Grok Build. It adds only what is missing and leaves existing settings alone. The result table shows the outcome for each tool. Claude Code uses the official plugins, which include their skills. Skills are not shared between the five tools. Skip this step with `-SkipMcp` on Windows or `--skip mcp` on Linux. GitHub MCP needs a token. Setup asks first and you can decline. Windows saves your GitHub CLI token in a user environment variable and opens a browser to sign in if needed. Linux adds one line to your shell startup file that asks GitHub CLI for the token. Enabling it makes the token available to programs running under your Windows user or inside your Linux shell.

Windows keeps an existing Python by default. A new installation or `-Update` targets Python 3.14. Setup can remove the old Python Launcher after a successful switch. Existing interpreters stay installed, but their packages are not migrated. Linux uses the distribution's Python 3 and installs packages in `~/.venvs/ai`. Activate that environment with `source ~/.venvs/ai/bin/activate`.

## Optional Claude settings sync

Use a **separate, trusted private configuration repository**. This public installer repository is not a source of Claude settings. If you only need the tools, skip this section.

1. Prepare a `main` branch with a committed `.gitignore` that excludes `.credentials.json`. Include only reviewed settings, such as `CLAUDE.md`, `settings.json` and selected `skills/` files. Check settings for secrets and system-specific hooks. Keep tokens, local credentials and chat history out of Git.
2. Close Claude. On Windows double-click `Sync-ClaudeConfig.cmd`. On Linux run `bash Sync-ClaudeConfig.sh`.
3. On first use, enter your GitHub HTTPS or SSH URL, Git commit name and email. Use a GitHub noreply address if preferred. Never paste a token into the URL. GitHub HTTPS uses `gh` for sign-in. An absolute local repository path is also accepted.
4. Review the files to be replaced. The script backs up conflicting files next to `~/.claude` and saves the origin and identity in the local Git configuration. When Node.js is available, it sets `cleanupPeriodDays` to 3650. A copy of an existing settings file is kept outside the repository when that field changes.
5. Run the same sync command on subsequent visits. It commits edits and deletions to tracked files and explicitly staged additions, rebases on `origin/main` and pushes pending commits. Review `git -C ~/.claude status --short` first. Stage new files individually. Resolve any conflicts before retrying.

Sync only handles the configuration repository. MCP servers are configured by the installer. Claude skills kept in the `skills/` folder of your repository are synced with it. Add a new skill with `git add` first.

For unattended runs, supply `AISETUP_REPO_URL`, `AISETUP_GIT_NAME` and `AISETUP_GIT_EMAIL` if missing. `AISETUP_CONFIG_DIR` overrides the default directory. `-Yes` or `--yes` accepts replacement after backup. On Windows, `-UseRepoScripts` opts into running `sync.ps1` and `check.ps1` from your configuration repository. Only enable this after reviewing them, as they control their own actions and upload rules.

## Build and test

Run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\Build.ps1` on Windows. It uses the ps2exe module, installing it for the current user if missing. It produces four release archives and checksums in `dist`. The Linux scripts can also run directly from `Linux/`.

Run `python tests/sync_smoke.py` on Windows or `python3 tests/sync_smoke.py` on Linux. The tests use temporary local Git repositories. They do not install software or push to GitHub.
