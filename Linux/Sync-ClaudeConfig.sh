#!/usr/bin/env bash
# Sync your own Claude settings and optionally configure MCP servers.
#
# Usage: bash Sync-ClaudeConfig.sh [--yes] [--skip-mcp]
#   --yes       Back up and replace files without asking. Provide missing settings below.
#   --skip-mcp  Skip MCP configuration.
# First run prompts for your repository and Git identity. Optional environment variables:
# AISETUP_REPO_URL, AISETUP_GIT_NAME, AISETUP_GIT_EMAIL and AISETUP_CONFIG_DIR.
set -u

YES=0; SKIP_MCP=0
for a in "$@"; do
  case "$a" in
    --yes) YES=1 ;; --skip-mcp) SKIP_MCP=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Unknown option: $a (see --help)"; exit 2 ;;
  esac
done

CONFIG_DIR="${AISETUP_CONFIG_DIR:-$HOME/.claude}"
REPO_URL="${AISETUP_REPO_URL:-}"
GIT_NAME="${AISETUP_GIT_NAME:-}"
GIT_EMAIL="${AISETUP_GIT_EMAIL:-}"
MCPS=(context7 playwright github); TOKEN_VAR=GITHUB_PERSONAL_ACCESS_TOKEN

if [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" -eq 0 ]; then echo "Run this as a regular user without sudo."; exit 1; fi
PATH="$HOME/.local/bin:$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '^/mnt/' | paste -sd:)"; export PATH

step() { printf '\n\e[36m==> %s\e[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    \e[32m[OK] %s\e[0m\n' "$*"; }
warn() { printf '    \e[33m[!]  %s\e[0m\n' "$*"; }
fail() { printf '    \e[31m[X]  %s\e[0m\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
ask()  { local r; [ -t 0 ] || return 1; read -r -p "    $1" r; case "$r" in [Yy]*) return 0 ;; *) return 1 ;; esac; }
g()    { git -C "$CONFIG_DIR" "$@"; }
norm() {
  case "$1" in
    /*) printf '%s' "${1%/}" ;;
    *) printf '%s' "$1" | sed -E 's#^git@github\.com:#https://github.com/#; s#/$##; s#\.git$##' ;;
  esac
}
stop() { fail "$1"; exit 1; }
prompt() {
  local value
  [ "$YES" -eq 0 ] || stop "Missing $1. Set $3 or omit --yes."
  printf '    %s: ' "$2"
  IFS= read -r value && [[ "$value" =~ [^[:space:]] ]] || stop "Missing $1. Stopping."
  printf -v "$1" '%s' "$value"
}
credential_safe() {
  if g ls-files --error-unmatch .credentials.json >/dev/null 2>&1; then fail "Git tracks .credentials.json. Stop and remove credentials from version control."; return 1; fi
  if ! g check-ignore -q .credentials.json; then fail "Exclude .credentials.json in .gitignore before syncing."; return 1; fi
  ok "The credentials file is ignored."
}

set_retention() {
  have node || { warn "Node.js is unavailable. Skipping chat retention."; return; }
  node - "$CONFIG_DIR" <<'RETENTION_JS' || { warn "Could not set retention. Check Node.js and settings.json. Continuing sync."; return; }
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
RETENTION_JS
  ok "Claude chat retention set to 3650 days."
}

check() {
  step "Checks"
  local f
  for f in CLAUDE.md settings.json skills memory; do if [ -e "$CONFIG_DIR/$f" ]; then ok "$f"; else warn "Missing $f"; fi; done
  if [ "$(g rev-parse HEAD)" = "$(g rev-parse origin/main)" ]; then ok "Up to date with origin/main"; else warn "Local HEAD differs from origin/main"; fi
  if [ -z "$(g status --porcelain)" ]; then ok "Clean working tree"; else warn "Local changes remain. Review new files and use git add to include specific files."; fi
  if [ -f "$CONFIG_DIR/.credentials.json" ]; then ok "Claude credentials found"; else warn "Run claude to sign in."; fi
  if grep -qsiE 'powershell|pwsh|\.ps1|[a-z]:\\\\' "$CONFIG_DIR/settings.json"; then
    warn "Review Windows settings and PowerShell hooks in settings.json for Linux compatibility."
  fi
}

add_claude_mcp() {
  have claude || { warn "Claude Code is missing. Skipping."; return; }
  local n todo=() list; list="$(claude plugin list 2>/dev/null)"
  for n in "${MCPS[@]}"; do grep -q "$n@" <<<"$list" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Claude Code already has ${MCPS[*]}"; return; }
  claude plugin marketplace list 2>/dev/null | grep -q claude-plugins-official || claude plugin marketplace add anthropics/claude-plugins-official >/dev/null 2>&1 </dev/null
  for n in "${todo[@]}"; do
    if claude plugin install "$n@claude-plugins-official" --scope user >/dev/null 2>&1 </dev/null; then ok "Claude Code configured $n"; else fail "Claude Code could not configure $n"; fi
  done
}

add_codex_mcp() {
  have codex || { warn "Codex is missing. Skipping."; return; }
  local dir="${CODEX_HOME:-$HOME/.codex}" file n todo=() bak=''
  file="$dir/config.toml"; mkdir -p "$dir"
  for n in "${MCPS[@]}"; do grep -qsE "^[[:space:]]*\[mcp_servers\.\"?$n\"?\]" "$file" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Codex already has ${MCPS[*]}"; return; }
  if [ -f "$file" ]; then bak="$file.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$file" "$bak" || { fail "Codex backup failed. Skipping."; return; }; fi
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   printf '\n[mcp_servers.context7]\nurl = "https://mcp.context7.com/mcp"\n' ;;
      playwright) printf '\n[mcp_servers.playwright]\ncommand = "npx"\nargs = ["-y", "@playwright/mcp@latest", "--browser", "chrome", "--isolated", "--headless"]\n' ;;
      github)     printf '\n[mcp_servers.github]\nurl = "https://api.githubcopilot.com/mcp/"\nbearer_token_env_var = "%s"\n' "$TOKEN_VAR" ;;
    esac >>"$file"
  done
  if codex mcp list >/dev/null 2>&1 </dev/null; then ok "Codex configured ${todo[*]}"
  else if [ -n "$bak" ]; then cp -p "$bak" "$file"; else rm -f "$file"; fi; fail "Codex could not read the new configuration. Restored the original."; fi
}

add_agy_mcp() {
  have agy || { warn "Antigravity is missing. Skipping."; return; }
  local n todo=() list; list="$(agy mcp list 2>/dev/null </dev/null)"
  for n in "${MCPS[@]}"; do grep -qE "^[[:space:]]*$n[[:space:]]" <<<"$list" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Antigravity already has ${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   agy mcp add context7 https://mcp.context7.com/mcp ;;
      playwright) agy mcp add playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     agy mcp add github -- npx -y mcp-remote https://api.githubcopilot.com/mcp/ --header "Authorization:Bearer \${$TOKEN_VAR}" ;;
    esac >/dev/null 2>&1 </dev/null && ok "Antigravity configured $n" || fail "Antigravity could not configure $n"
  done
}

set_github_token() {
  local rc rcs=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && rcs+=("$HOME/.zshrc")
  if [ -n "${!TOKEN_VAR:-}" ] || grep -qs "$TOKEN_VAR" "${rcs[@]}"; then ok "GitHub MCP token already configured"; return; fi
  warn "GitHub MCP needs a token. None is configured."
  [ $YES -eq 1 ] && { info "Run again without --yes for interactive setup."; return; }
  info "Your shell can load the token from GitHub CLI each time it starts."
  info "Every program in that shell can use the token with your GitHub permissions."
  ask "Enter Y to enable this or any other key to skip: " || { info "Skipped. Other MCP servers are unaffected."; return; }
  for rc in "${rcs[@]}"; do
    printf '\n# AISetup GitHub MCP token from GitHub CLI\ncommand -v gh >/dev/null 2>&1 && export %s="$(gh auth token 2>/dev/null)"\n' "$TOKEN_VAR" >>"$rc"
  done
  ok "Configured. Restart your terminal."
}

mcp() {
  [ $SKIP_MCP -eq 1 ] && return
  step "Configure MCP servers"
  have npx || warn "Playwright and GitHub on Antigravity require npx. Run bash Install-DevEnv.sh"
  add_claude_mcp; add_codex_mcp; add_agy_mcp; set_github_token
}

printf '\e[35m============================================================\n  Sync Claude settings on Linux\n============================================================\e[0m\n'
info "Configuration directory: $CONFIG_DIR"

have git || stop "Git is missing. Run bash Install-DevEnv.sh"
ORIGIN=''; HAS_HEAD=0; IS_REPO=0
if [ -e "$CONFIG_DIR/.git" ]; then
  IS_REPO=1
  g rev-parse --git-dir >/dev/null 2>&1 || stop "The configuration directory is not a valid Git working tree."
  g rev-parse --verify -q HEAD >/dev/null 2>&1 && HAS_HEAD=1
  ORIGIN="$(g config --get remote.origin.url)"
  [ "$HAS_HEAD" -eq 0 ] || [ -n "$ORIGIN" ] || stop "The existing repository has no origin. Stopping."
  [ -n "$REPO_URL" ] || REPO_URL="$ORIGIN"
  [ -n "$GIT_NAME" ] || GIT_NAME="$(g config --local user.name)"
  [ -n "$GIT_EMAIL" ] || GIT_EMAIL="$(g config --local user.email)"
fi
[ -n "$REPO_URL" ] || prompt REPO_URL "Your private configuration repository URL (no passwords or tokens)" AISETUP_REPO_URL
IS_GITHUB=0
if [[ "$REPO_URL" =~ ^https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$ ]]; then
  IS_GITHUB=1
elif [[ "$REPO_URL" =~ ^git@github\.com:[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$ ]]; then
  :
elif [[ "$REPO_URL" != /* || ! -d "$REPO_URL" ]]; then
  stop "Use a GitHub HTTPS or SSH URL, or the absolute path of a local repository."
fi
if [ -n "$ORIGIN" ]; then
  [ "$(norm "$ORIGIN")" = "$(norm "$REPO_URL")" ] || stop "The supplied repository differs from the existing origin. Stopping."
fi
if [ "$HAS_HEAD" -eq 1 ]; then
  [ "$(g symbolic-ref -q --short HEAD)" = main ] && [ ! -d "$CONFIG_DIR/.git/rebase-merge" ] && [ ! -d "$CONFIG_DIR/.git/rebase-apply" ] && [ ! -e "$CONFIG_DIR/.git/MERGE_HEAD" ] || stop "Finish any merge or rebase and switch to main before syncing."
fi
[ -n "$GIT_NAME" ] || prompt GIT_NAME "Git commit name" AISETUP_GIT_NAME
[ -n "$GIT_EMAIL" ] || prompt GIT_EMAIL "Git commit email (GitHub noreply is fine)" AISETUP_GIT_EMAIL
[[ "$GIT_NAME" =~ [^[:space:]] && "$GIT_NAME" != *[\<\>]* && "$GIT_NAME" != *[[:cntrl:]]* && "$GIT_EMAIL" =~ ^[^@\<\>[:space:]]+@[^@\<\>[:space:]]+$ ]] || stop "Invalid Git name or email."
info "Configuration source: $REPO_URL"
if [ "$IS_GITHUB" -eq 1 ]; then
  have gh || stop "GitHub CLI is missing. Run bash Install-DevEnv.sh"
  if ! gh auth status --hostname github.com >/dev/null 2>&1; then
    [ "$YES" -eq 0 ] && gh auth login --hostname github.com --git-protocol https --web || stop "Run gh auth login first."
  fi
  gh auth setup-git --hostname github.com || stop "Could not configure GitHub authentication."
fi
if [ "$HAS_HEAD" -eq 0 ]; then
  git ls-remote --exit-code "$REPO_URL" refs/heads/main >/dev/null || stop "Cannot access main. Check the URL, login and repository access."
  mkdir -p "$CONFIG_DIR" || stop "Could not create the configuration directory."
  [ "$IS_REPO" -eq 1 ] || g init -q -b main || stop "git init failed"
  [ -n "$ORIGIN" ] || g remote add origin "$REPO_URL" || stop "Could not set the remote."
fi
[ "$(g remote get-url --push --all origin)" = "${ORIGIN:-$REPO_URL}" ] || stop "Push and fetch URLs differ. Stopping."
g fetch -q origin refs/heads/main:refs/remotes/origin/main || stop "Failed to fetch settings."
tree="$(g ls-tree -r --name-only origin/main)" || stop "Could not read the remote file list."
if grep -qixF '.credentials.json' <<<"$tree"; then stop "The remote tracks .credentials.json. Stopping."; fi
grep -qxF '.gitignore' <<<"$tree" || stop "The configuration repository must include a .gitignore that excludes .credentials.json."
g config --local -- user.name "$GIT_NAME" && g config --local -- user.email "$GIT_EMAIL" || stop "Could not save the local Git identity."

if [ "$HAS_HEAD" -eq 1 ]; then
  step "Sync settings"
  credential_safe || exit 1
  g add -u || stop "Could not stage changes."
  if ! g diff --cached --quiet; then g commit -q -m "Update Claude settings" || stop "git commit failed"; fi
  g rebase -q origin/main || stop "Rebase failed. Resolve conflicts before syncing again. No files were pushed."
  credential_safe || exit 1
  set_retention
  if ! g diff --quiet -- settings.json; then
    g commit -q -m "Keep chat history for 3650 days" -- settings.json || stop "git commit failed"
  fi
  if [ "$(g rev-parse HEAD)" != "$(g rev-parse origin/main)" ]; then
    history="$(g log -1 --format=%H origin/main..HEAD -- .credentials.json)" || stop "Could not check pending commits."
    [ -z "$history" ] || stop "Pending commits contain credentials. Stopping."
    g push -q origin HEAD:main || stop "Push failed."
  fi
  ok "Sync complete."
  check; mcp
  exit 0
fi

step "First run - back up files before overwriting"
if [ "$YES" -eq 0 ] && pgrep -x claude >/dev/null 2>&1; then
  ask "Claude is running. Close it and enter Y to continue: " || stop "Cancelled"
fi

OVERWRITE=()
while IFS= read -r -d '' line; do
  meta="${line%%$'\t'*}"; rel="${line#*$'\t'}"
  read -r mode type sha <<<"$meta"
  [[ "$type" == blob && "$mode" == 100* ]] || stop "The selected repository contains a symlink, submodule or unsupported path."
  part="$rel"
  while :; do
    f="$CONFIG_DIR/$part"
    if [ -L "$f" ] || { [ "$part" = "$rel" ] && [ -d "$f" ]; } || { [ "$part" != "$rel" ] && [ -f "$f" ]; }; then
      stop "A file or directory blocks checkout. Move it aside and retry: $part"
    fi
    [[ "$part" == */* ]] || break
    part="${part%/*}"
  done
  [ -f "$CONFIG_DIR/$rel" ] || continue
  [ "$(g hash-object --path="$rel" -- "$CONFIG_DIR/$rel")" = "$sha" ] || OVERWRITE+=("$rel")
done < <(g ls-tree -r -z origin/main)
if [ ${#OVERWRITE[@]} -eq 0 ]; then ok "No files will be overwritten. No backup needed."
else
  warn "The following ${#OVERWRITE[@]} files will be replaced by the remote versions."; printf '         %s\n' "${OVERWRITE[@]}"
  if [ $YES -eq 0 ]; then ask "Files will be backed up before replacement. Enter Y to continue or any other key to cancel: " || { info "Cancelled. No files were overwritten."; exit 1; }; fi
  BACKUP="${CONFIG_DIR%/}-backup-$(date +%Y%m%d-%H%M%S)"
  for f in "${OVERWRITE[@]}"; do
    mkdir -p "$(dirname "$BACKUP/$f")" && cp -p "$CONFIG_DIR/$f" "$BACKUP/$f" || { fail "Backup failed. No files were overwritten."; exit 1; }
  done
  ok "Backup saved to $BACKUP"
fi

step "Apply settings"
g checkout -q -f -B main --track origin/main || { fail "Checkout failed. Review the messages above."; exit 1; }
ok "Settings applied."
credential_safe || exit 1
set_retention
check; mcp
info "Done. Check your settings in Claude Code and use /mcp to sign in as needed."
exit 0
