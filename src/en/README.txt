AI Development Environment Setup
================================

Installs (items already installed are skipped):
  Git, GitHub CLI (gh), PowerShell 7, Node.js LTS, Python 3.14 (with markdown,
  pypdf and PySide6), uv, VS Code, Claude Desktop, Tailscale, WSL + Ubuntu,
  Claude Code CLI, OpenAI Codex CLI, Google Antigravity CLI (agy),
  Meta Muse Code (muse), xAI Grok Build (grok)
and adds their install folders to PATH automatically.
As the last step it configures the Context7, Playwright and GitHub MCP
servers for Claude Code, Codex, Antigravity, Muse Code and Grok Build.
Only missing servers are added; existing settings are left alone.

HOW TO USE
  1. Copy the whole folder to the target computer (for example, the Desktop).
  2. Double-click "Install-DevEnv.cmd" (recommended)
     or double-click "Setup-DevEnv.exe".
  3. Check each User Account Control (UAC) prompt. Approve only installers
     you expect and trust.
     (A UAC prompt can be hidden behind other windows - look for a flashing
     shield icon on the taskbar.)
     (Git, gh, PowerShell 7, Node.js and Tailscale install into Program Files
     and need it.)
  4. A result table is shown at the end. Press Enter to close.
  5. Close and reopen your terminal, then run claude, codex, agy, muse and grok once each
     to sign in. In Claude Code, run /mcp to sign in to the MCP servers that
     need it. Open Tailscale from the Start menu to sign in.

NOTES
  - Use -SkipTailscale when updating a computer you are connected to through
    Tailscale, because the connection can drop.
  - Grok Build also provides an agent command. If another tool uses that
    name, start Grok Build with grok. Run "where.exe agent" to check PATH.
  - Installing WSL + Ubuntu needs a restart. Restart, run the setup again to
    confirm Ubuntu is installed, then open Ubuntu once from the Start menu.
  - Requires an Internet connection and 64-bit Windows 10/11.
    A full install takes about 10-20 minutes.
  - If the computer has no winget, it is installed automatically.
  - The executable is unsigned. Follow your organization's software policy.
  - Setup can set the current user's PowerShell execution policy to
    RemoteSigned if it is Restricted or AllSigned and no group policy applies.
  - After confirming Python 3.14 works, setup may remove the legacy Python
    Launcher. Keep a backup of important environments before updating.
  - A step that does not finish within 15 minutes is skipped and marked
    "Timed out". Run the setup again later to finish it (installed items are
    skipped).
  - If another Python version is already installed, it is left alone. Running
    with -Update switches to Python 3.14; the old version stays installed, but
    packages you added to it are not carried over.
  - GitHub MCP needs a token. Setup asks before saving your GitHub CLI token
    in a user environment variable, and opens a browser to sign in first if
    needed. This is optional. Enabling it exposes the token to other programs
    running as your Windows user.
  - Log file: %TEMP%\DevEnvSetup-<timestamp>.log

TROUBLESHOOTING
  - "Failed" or "Timed out" in the result table: follow the "What to do"
    list below the table, then run the setup again.
  - "installation was cancelled": a UAC prompt was declined or not answered
    in time. Review the requested installer before approving it.
  - "another installation is already in progress": usually a previous
    install is stuck in the background. Restart the computer and run the
    setup again.

ADVANCED OPTIONS
  Open a Command Prompt in this folder (click the File Explorer address bar,
  type cmd, press Enter) and add options after the file name:
  -Update               Also update installed tools to the latest version
  -SkipGit / -SkipGh / -SkipPwsh / -SkipNode / -SkipPython / -SkipUv / -SkipVSCode
  -SkipPyPackages / -SkipClaudeDesktop / -SkipTailscale / -SkipWsl
  -SkipClaude / -SkipCodex / -SkipAntigravity      Skip the given item
  -SkipMuse / -SkipGrok                            Skip the given item
  -SkipMcp              Do not configure MCP servers
  -TimeoutMinutes 30    Timeout per step in minutes (default 15)
  -NoPause              Do not wait for Enter at the end
  Example:  Install-DevEnv.cmd -Update -SkipVSCode
  In PowerShell, prefix the file name with .\  (.\Install-DevEnv.cmd -Update)
  Tip: run -Update from Command Prompt, not from a PowerShell 7 window,
  because PowerShell 7 cannot be updated while it is running.

OPTIONAL CLAUDE SETTINGS SYNC
  Run Sync-ClaudeConfig.cmd only if you have a separate, trusted private
  configuration repository on branch main. It must ignore .credentials.json
  in a committed .gitignore. Do not enter this public installer repository.
  Enter your repository URL without secrets, your Git name and commit email.
  These are reused from the local Git configuration on subsequent runs.
  A first run backs up conflicting files next to your .claude directory.
  Later runs commit and push changes to tracked and explicitly staged files.
  Review your files for secrets before syncing.
  Only use -UseRepoScripts if you trust sync.ps1 and check.ps1 in your repo.
  With Node.js available, sync sets cleanupPeriodDays to 3650.
