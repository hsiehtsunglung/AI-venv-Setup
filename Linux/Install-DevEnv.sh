#!/usr/bin/env bash
# AI development environment setup for Ubuntu or Debian, including WSL.
#
# Usage: bash Install-DevEnv.sh [--update] [--skip ITEM] ...
#   --update           Also update installed tools
#   --skip ITEM        Repeat this option to omit more than one item:
#                      git gh node python pypackages uv chrome vscode desktop tailscale claude codex agy muse grok mcp
#   --timeout MINUTES  Limit each step to this many minutes (default 15)
set -u

UPDATE=0; TIMEOUT=15; SKIP=" "
bad_option() { echo "Missing or invalid value for $1. See --help." >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --update) UPDATE=1 ;;
    --skip)
      case "${2:-}" in
        git|gh|node|python|pypackages|uv|chrome|vscode|desktop|tailscale|claude|codex|agy|muse|grok|mcp) SKIP="$SKIP$2 " ;;
        *) bad_option "$1" ;;
      esac
      shift ;;
    --timeout) [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || bad_option "$1"; TIMEOUT="$2"; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)"; exit 2 ;;
  esac
  shift
done

if [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" -eq 0 ]; then
  echo "Run bash Install-DevEnv.sh as a regular user. It will ask for sudo when needed."; exit 1
fi
if ! command -v apt-get >/dev/null; then echo "This script requires apt on Ubuntu or Debian."; exit 1; fi
case "$(uname -m)" in x86_64|aarch64) ;; *) echo "Only x86_64 and arm64 are supported."; exit 1 ;; esac
ARCH="$(dpkg --print-architecture)"

IS_WSL=0; grep -qi microsoft /proc/version 2>/dev/null && IS_WSL=1
HAS_DESKTOP=0
if [ $IS_WSL -eq 0 ] && { [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || compgen -G '/usr/share/xsessions/*.desktop' >/dev/null || compgen -G '/usr/share/wayland-sessions/*.desktop' >/dev/null; }; then HAS_DESKTOP=1; fi

PATH="$HOME/.local/bin:$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '^/mnt/' | paste -sd:)"; export PATH

LOG="${TMPDIR:-/tmp}/devenv-setup-$(date +%Y%m%d-%H%M%S).log"
STEPLOG="$(mktemp)" || exit 1
WORK="$(mktemp -d)" || exit 1
chmod 755 "$WORK"
KEEP=""; cleanup() { [ -n "$KEEP" ] && kill "$KEEP" 2>/dev/null; rm -rf "$STEPLOG" "$WORK"; }; trap cleanup EXIT

C_CYAN=$'\e[36m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_RED=$'\e[31m'; C_MAG=$'\e[35m'; C_0=$'\e[0m'
say()  { printf '%s\n' "$*"; printf '%s\n' "$*" | sed 's/\x1b\[[0-9;]*m//g' >>"$LOG"; }
step() { say ""; say "${C_CYAN}==> $*${C_0}"; }
info() { say "    $*"; }
ok()   { say "    ${C_GRN}[OK] $*${C_0}"; }
warn() { say "    ${C_YEL}[!]  $*${C_0}"; }
fail() { say "    ${C_RED}[X]  $*${C_0}"; }

RESULTS=(); FAILED=0; FAIL_STATUS='Failed'
result() { RESULTS+=("$1|$2|$3"); case "$2" in Failed|Timeout) FAILED=$((FAILED+1)) ;; esac; }
want()   { case "$SKIP" in *" $1 "*) return 1 ;; *) return 0 ;; esac; }
have()   { command -v "$1" >/dev/null 2>&1; }
ver()    { "$@" 2>/dev/null | head -n1; }

run() {
  local label="$1" rc; shift
  printf '\n--- RUN %s: %s\n' "$label" "$*" >>"$LOG"
  timeout --foreground -k 15 "${TIMEOUT}m" "$@" </dev/null >"$STEPLOG" 2>&1; rc=$?
  cat "$STEPLOG" >>"$LOG"
  FAIL_STATUS='Failed'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then FAIL_STATUS='Timeout'; fail "$label timed out after $TIMEOUT minutes. Skipping."
  elif [ $rc -ne 0 ]; then fail "$label failed (code $rc)"; tail -n 4 "$STEPLOG" | sed 's/^/         /'; fi
  return $rc
}
SUDO=(); [ "$(id -u)" -ne 0 ] && SUDO=(sudo)
srun() { local label="$1" rc; shift
  printf '\n--- SUDO %s: %s\n' "$label" "$*" >>"$LOG"
  "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a timeout --foreground -k 15 "${TIMEOUT}m" "$@" </dev/null >"$STEPLOG" 2>&1; rc=$?
  cat "$STEPLOG" >>"$LOG"
  FAIL_STATUS='Failed'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then FAIL_STATUS='Timeout'; fail "$label timed out after $TIMEOUT minutes. Skipping."
  elif [ $rc -ne 0 ]; then fail "$label failed (code $rc)"; tail -n 4 "$STEPLOG" | sed 's/^/         /'; fi
  return $rc
}
APT_ERR=''
apt_update() {
  local rc; srun "apt update" env LC_ALL=C apt-get -o DPkg::Lock::Timeout=300 update; rc=$?
  APT_ERR="$(grep '^Err:' "$STEPLOG")"; [ $rc -ne 0 ] && [ -z "$APT_ERR" ] && APT_ERR='all'
  return $rc
}
apt_fresh() {
  [ $UPDATE -eq 1 ] && [ -n "$APT_ERR" ] || return 0
  local uri; for uri in $(apt-cache policy "$1" | grep -oE '[a-z+]+:/[^ ]+' | sort -u); do
    [ "$APT_ERR" = 'all' ] || grep -qF " $uri " <<<"$APT_ERR" || continue
    fail "Failed to refresh $uri. Cannot check if $1 is up to date."; return 1
  done
}
apt_install() { local label="$1"; shift; srun "Install $label" apt-get -o DPkg::Lock::Timeout=300 install -y "$@"; }
fetch()       { run "Download $1" curl -fsSL --retry 3 -o "$3" "$2"; }

finish() {
  case "$2" in
    Failed|Timeout) [ -z "$3" ] || warn "Installation or update failed. Current version: $1 $3" ;;
    *) ok "$1 $3" ;;
  esac
  result "$1" "$2" "$3"
}

tool() {
  local name="$1" cmd="$2" installer="$3" pattern="${4:-}" status='Existing'
  FAIL_STATUS='Failed'
  step "$name"
  if have "$cmd" && [ $UPDATE -eq 0 ]; then
    [ -n "$pattern" ] || ok "Already installed. Skipping."
  else
    if "$installer"; then status='Installed'; else status="$FAIL_STATUS"; fi
    hash -r
  fi
  if [ -n "$pattern" ]; then
    local output version rc
    output="$(MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 timeout -k 5 30 "$cmd" --version </dev/null 2>/dev/null)"; rc=$?
    version="$(grep -Eim1 "^[[:space:]]*$pattern([ -]cli)?[[:space:]]+v?[0-9]+[.][0-9]+" <<<"$output")"
    if [ "$rc" -eq 0 ] && [ -n "$version" ]; then
      finish "$name" "$status" "$version"
    else
      if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then FAIL_STATUS='Timeout'; fi
      fail "Could not verify $name. Check $cmd --version and PATH."
      result "$name" "$FAIL_STATUS" ''
    fi
  elif have "$cmd"; then finish "$name" "$status" "$(ver "$cmd" --version)"
  else fail "Command not found: $cmd"; result "$name" "$FAIL_STATUS" ''; fi
}

i_git() { apt_install Git git && apt_fresh git; }
i_gh() {
  fetch 'GitHub CLI signing key' https://cli.github.com/packages/githubcli-archive-keyring.gpg "$WORK/gh.gpg" || return 1
  srun 'Configure GitHub CLI packages' install -D -m 644 "$WORK/gh.gpg" /etc/apt/keyrings/githubcli-archive-keyring.gpg || return 1
  echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" >"$WORK/github-cli.list"
  srun 'Configure GitHub CLI packages' install -D -m 644 "$WORK/github-cli.list" /etc/apt/sources.list.d/github-cli.list || return 1
  apt_update && apt_install 'GitHub CLI' gh
}
i_node() {
  fetch 'Node.js repository setup' https://deb.nodesource.com/setup_lts.x "$WORK/node.sh" || return 1
  srun 'Configure Node.js packages' bash "$WORK/node.sh" || return 1
  apt_install 'Node.js' nodejs
}
i_python() { apt_install Python python3 python3-venv python3-pip && apt_fresh python3; }
i_uv()     { fetch uv https://astral.sh/uv/install.sh "$WORK/uv.sh" && run 'Install uv' env UV_NO_MODIFY_PATH=1 sh "$WORK/uv.sh"; }
i_chrome() { fetch 'Google Chrome' https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb "$WORK/chrome.deb" && apt_install 'Google Chrome' "$WORK/chrome.deb"; }
i_vscode() {
  local a=x64; [ "$ARCH" = arm64 ] && a=arm64
  fetch 'VS Code' "https://update.code.visualstudio.com/latest/linux-deb-$a/stable" "$WORK/code.deb" && apt_install 'VS Code' "$WORK/code.deb"
}
i_desktop() {
  have gpg || apt_install gnupg gnupg || return 1
  fetch 'Claude Desktop signing key' https://downloads.claude.ai/claude-desktop/key.asc "$WORK/claude.asc" || return 1
  if ! gpg --show-keys --with-colons "$WORK/claude.asc" 2>/dev/null | grep -q '^fpr:*31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE:'; then
    fail "Unexpected Claude Desktop signing key. Stopping this step."; return 1
  fi
  srun 'Configure Claude Desktop packages' install -m 644 "$WORK/claude.asc" /usr/share/keyrings/claude-desktop-archive-keyring.asc || return 1
  echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" >"$WORK/claude.list"
  srun 'Configure Claude Desktop packages' install -m 644 "$WORK/claude.list" /etc/apt/sources.list.d/claude-desktop.list || return 1
  apt_update && apt_install 'Claude Desktop' claude-desktop
}
i_tailscale() { # The official installer reports success even when apt update misses a source, so check it on updates
  fetch Tailscale https://tailscale.com/install.sh "$WORK/tailscale.sh" && srun 'Install Tailscale' sh "$WORK/tailscale.sh" || return 1
  [ $UPDATE -eq 0 ] || { apt_update; apt_install Tailscale tailscale && apt_fresh tailscale; }
}
i_claude() { fetch 'Claude Code' https://claude.ai/install.sh "$WORK/claude.sh" && run 'Install Claude Code' bash "$WORK/claude.sh" latest; }
i_codex()  { fetch Codex https://chatgpt.com/codex/install.sh "$WORK/codex.sh" && run 'Install Codex' env CODEX_NON_INTERACTIVE=1 sh "$WORK/codex.sh"; }
i_agy()    {
  local bin="$HOME/.local/bin/agy" rc
  fetch Antigravity https://antigravity.google/cli/install.sh "$WORK/agy.sh" || return 1
  [ -f "$bin" ] && mv -f "$bin" "$bin.old"
  run 'Install Antigravity' bash "$WORK/agy.sh"; rc=$?
  if [ $rc -eq 0 ] && [ -f "$bin" ]; then rm -f "$bin.old"
  elif [ -f "$bin.old" ]; then mv -f "$bin.old" "$bin"; [ $rc -ne 0 ] || rc=1; fi
  return $rc
}
i_muse()   { # MUSE_LOGIN=0: report a refused download instead of waiting for a sign-in
  fetch 'Muse Code' https://dev.meta.ai/install.sh "$WORK/muse.sh" && run 'Install Muse Code' env MUSE_LOGIN=0 MUSE_NO_MODIFY_PATH=1 bash "$WORK/muse.sh"
}
# SHELL=/bin/sh keeps the official installer out of .bashrc/.zshrc (it puts Grok first on PATH, hiding any other agent); the PATH step appends it instead
i_grok()   { fetch 'Grok Build' https://x.ai/cli/install.sh "$WORK/grok.sh" && run 'Install Grok Build' env SHELL=/bin/sh bash "$WORK/grok.sh"; }

# ---------------------------------------------------------------- MCP (adds only what is missing; existing settings are left alone)
MCPS=(context7 playwright github); TOKEN_VAR=GITHUB_PERSONAL_ACCESS_TOKEN
# Configuration commands of the AI tools: input is closed and the wait is capped at 3 minutes, so a tool that stops to ask a question cannot stall the setup. Output stays in $STEPLOG
# Mask anything that looks like a token before it is written to the log, so a shared log does not leak it
redact() {
  local q="'"
  sed -E -e 's/\b(gh[pousr]_|github_pat_|ctx7sk-|sk-)[A-Za-z0-9_-]{8,}/<redacted>/g' \
         -e "s/(bearer[[:space:]]+)[^[:space:]\"$q\$][^[:space:]\"$q]*/\\1<redacted>/gI" \
         -e "s/((token|secret|password|passwd|api[_-]?key)[A-Za-z0-9_]*[\"$q]?[[:space:]]*[=:][[:space:]]*[\"$q]?)[^[:space:]\"$q,\$][^[:space:]\"$q,]*/\\1<redacted>/gI"
}
MCP_TIMEOUT=0
mrun() {
  local rc; printf '\n--- MCP: %s\n' "$*" >>"$LOG"
  timeout -k 5 180 "$@" </dev/null >"$STEPLOG" 2>&1; rc=$?
  # Output is not logged on success (list commands print the existing configuration); on failure it is logged with tokens masked
  if [ $rc -eq 0 ]; then echo ok >>"$LOG"; else { echo "rc=$rc"; redact <"$STEPLOG"; } >>"$LOG"; fi
  MCP_TIMEOUT=0; FAIL_STATUS='Failed'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then MCP_TIMEOUT=1; FAIL_STATUS='Timeout'; fi
  return $rc
}
# One result row per tool: mcp_result NAME "wanted" "not added" FAIL_STATUS. Any server that was not added makes it a failure
mcp_result() {
  if [ -n "$3" ]; then result "$1" "$4" "Not added: $3"; else result "$1" 'Installed' "$2"; fi
}
ask() { local r; read -r -p "    $1" r; case "$r" in [Yy]*) return 0 ;; *) return 1 ;; esac; }

add_claude_mcp() {
  # Claude Code: use the plugins from the official marketplace, which install the MCP server together with the skills in the plugin
  local name='MCP (Claude Code)' n todo=() bad=() stop=0 st='Failed'
  have claude || { warn "Claude Code is not installed. Skipping."; result "$name" 'Skipped' ''; return; }
  mrun claude plugin list || { fail "Claude Code: could not read the plugin list"; result "$name" "$FAIL_STATUS" ''; return; }
  for n in "${MCPS[@]}"; do grep -q "$n@" "$STEPLOG" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Claude Code already has ${MCPS[*]}"; result "$name" 'Existing' "${MCPS[*]}"; return; }
  mrun claude plugin marketplace list
  if ! grep -q claude-plugins-official "$STEPLOG"; then
    mrun claude plugin marketplace add anthropics/claude-plugins-official
    [ $MCP_TIMEOUT -eq 1 ] && { stop=1; st="$FAIL_STATUS"; }
  fi
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    if mrun claude plugin install "$n@claude-plugins-official" --scope user; then ok "Claude Code: added $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Claude Code: could not add $n"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

add_codex_mcp() {
  local name='MCP (Codex)' dir="${CODEX_HOME:-$HOME/.codex}" file n todo=() bak=''
  have codex || { warn "Codex is not installed. Skipping."; result "$name" 'Skipped' ''; return; }
  file="$dir/config.toml"; mkdir -p "$dir"
  # Make sure codex can read the existing file first; if it cannot, leave it alone and do not report it as already configured
  if [ -s "$file" ] && ! mrun codex mcp list; then fail "Codex cannot read its existing configuration. Nothing was changed: $file"; result "$name" "$FAIL_STATUS" 'Configuration unreadable'; return; fi
  for n in "${MCPS[@]}"; do grep -qsE "^[[:space:]]*\[mcp_servers\.\"?$n\"?\]" "$file" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Codex already has ${MCPS[*]}"; result "$name" 'Existing' "${MCPS[*]}"; return; }
  if [ -f "$file" ]; then bak="$file.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$file" "$bak" || { fail "Codex: could not back up the configuration. Skipping."; mcp_result "$name" "${todo[*]}" "${todo[*]}" 'Failed'; return; }; fi
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   printf '\n[mcp_servers.context7]\nurl = "https://mcp.context7.com/mcp"\n' ;;
      playwright) printf '\n[mcp_servers.playwright]\ncommand = "npx"\nargs = ["-y", "@playwright/mcp@latest", "--browser", "chrome", "--isolated", "--headless"]\n' ;;
      github)     printf '\n[mcp_servers.github]\nurl = "https://api.githubcopilot.com/mcp/"\nbearer_token_env_var = "%s"\n' "$TOKEN_VAR" ;;
    esac >>"$file"
  done
  # Ask codex to read the new file once; restore the original if it cannot
  if mrun codex mcp list; then ok "Codex: added ${todo[*]}"; mcp_result "$name" "${todo[*]}" '' ''
  else
    if [ -n "$bak" ]; then cp -p "$bak" "$file"; else rm -f "$file"; fi
    fail "Codex could not read the new configuration. Restored the original."; mcp_result "$name" "${todo[*]}" "${todo[*]}" "$FAIL_STATUS"
  fi
}

add_agy_mcp() {
  local name='MCP (Antigravity)' n todo=() bad=() stop=0 st='Failed'
  have agy || { warn "Antigravity is not installed. Skipping."; result "$name" 'Skipped' ''; return; }
  mrun agy mcp list || { fail "Antigravity: could not read the MCP list"; result "$name" "$FAIL_STATUS" ''; return; }
  for n in "${MCPS[@]}"; do grep -qE "^[[:space:]]*$n[[:space:]]" "$STEPLOG" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Antigravity already has ${MCPS[*]}"; result "$name" 'Existing' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   mrun agy mcp add context7 https://mcp.context7.com/mcp ;;
      playwright) mrun agy mcp add playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     mrun agy mcp add github -- npx -y mcp-remote https://api.githubcopilot.com/mcp/ --header "Authorization:Bearer \${$TOKEN_VAR}" ;;
    esac
    if [ $? -eq 0 ]; then ok "Antigravity: added $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Antigravity: could not add $n"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

mcp_json_names() {
  local mode="$1" file="$2"
  if have python3; then
    python3 -c '
import json, sys
mode, path = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
if mode == "muse":
    if not isinstance(data, dict) or not isinstance(data.get("servers"), list):
        sys.exit(1)
    items = data["servers"]
else:
    if not isinstance(data, list):
        sys.exit(1)
    items = [s for s in data if isinstance(s, dict) and s.get("scope") == "user" and not s.get("source")]
for s in items:
    if isinstance(s, dict) and isinstance(s.get("name"), str):
        print(s["name"])
' "$mode" "$file" 2>/dev/null
  elif have node; then
    node -e '
const fs = require("fs");
const [mode, file] = process.argv.slice(1);
const data = JSON.parse(fs.readFileSync(file, "utf8"));
const items = mode === "muse"
  ? (data && Array.isArray(data.servers) ? data.servers : null)
  : (Array.isArray(data) ? data.filter((s) => s && s.scope === "user" && !s.source) : null);
if (!items) process.exit(1);
for (const s of items) if (s && typeof s.name === "string") console.log(s.name);
' "$mode" "$file" 2>/dev/null
  else
    warn "Reading this list needs python3 or Node.js. Install one of them first." >&2
    return 1
  fi
}

add_muse_mcp() {
  local name='MCP (Muse Code)' n have_names todo=() bad=() stop=0 st='Failed'
  have muse || { warn "Muse Code is not installed. Skipping."; result "$name" 'Skipped' ''; return; }
  mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp list --user --json || { fail "Muse Code: could not read the MCP list"; result "$name" "$FAIL_STATUS" ''; return; }
  have_names="$(mcp_json_names muse "$STEPLOG")" || { fail "Muse Code: could not read the MCP list"; result "$name" 'Failed' ''; return; }
  for n in "${MCPS[@]}"; do grep -qxF "$n" <<<"$have_names" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Muse Code already has ${MCPS[*]}"; result "$name" 'Existing' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add context7 --url https://mcp.context7.com/mcp --user ;;
      playwright) mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add playwright --user -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add github --url https://api.githubcopilot.com/mcp/ --bearer-token-env-var "$TOKEN_VAR" --user ;;
    esac
    if [ $? -eq 0 ]; then ok "Muse Code: added $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Muse Code: could not add $n"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

grok_mrun() {
  # Run from the empty temp dir $WORK so a project .grok/config.toml cannot shadow user settings; unset the token variable
  local d="$PWD" rc
  cd "$WORK" 2>/dev/null || true
  mrun env -u "$TOKEN_VAR" "$@"; rc=$?
  cd "$d" 2>/dev/null || true
  return $rc
}

add_grok_mcp() {
  local name='MCP (Grok Build)' grok='' n have_names todo=() bad=() stop=0 st='Failed'
  if have grok; then grok=grok
  elif [ -x "$HOME/.grok/bin/grok" ]; then grok="$HOME/.grok/bin/grok"
  else warn "Grok Build is not installed. Skipping."; result "$name" 'Skipped' ''; return; fi
  grok_mrun "$grok" mcp list --json || { fail "Grok Build: could not read the MCP list"; result "$name" "$FAIL_STATUS" ''; return; }
  have_names="$(mcp_json_names grok "$STEPLOG")" || { fail "Grok Build: could not read the MCP list"; result "$name" 'Failed' ''; return; }
  for n in "${MCPS[@]}"; do grep -qxF "$n" <<<"$have_names" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Grok Build already has ${MCPS[*]}"; result "$name" 'Existing' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   grok_mrun "$grok" mcp add --scope user --transport http context7 https://mcp.context7.com/mcp ;;
      playwright) grok_mrun "$grok" mcp add --scope user playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     grok_mrun "$grok" mcp add --scope user --transport http github https://api.githubcopilot.com/mcp/ -H "Authorization: Bearer \${$TOKEN_VAR}" ;;
    esac
    if [ $? -eq 0 ]; then ok "Grok Build: added $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Grok Build: could not add $n"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

set_github_token() {
  # GitHub MCP needs a token. Only a line that asks gh for it at shell startup is written; the token itself is never stored
  local name='GitHub MCP token' rc rcs=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && rcs+=("$HOME/.zshrc")
  if [ -n "${!TOKEN_VAR:-}" ] || grep -qs "$TOKEN_VAR" "${rcs[@]}"; then ok "GitHub MCP token already configured"; result "$name" 'Existing' ''; return; fi
  warn "GitHub MCP needs a token. None is configured."
  if ! have gh || [ ! -t 0 ]; then info "Other MCP servers are unaffected. Run this file again in a terminal to configure the token."; result "$name" 'Skipped' 'Run again to configure'; return; fi
  info "Your shell can load the token from GitHub CLI each time it starts."
  info "Every program in that shell can use the token with your GitHub permissions."
  ask "Enter Y to enable this or any other key to skip: " || { info "Skipped. Other MCP servers are unaffected."; result "$name" 'Skipped' 'Run again to configure'; return; }
  for rc in "${rcs[@]}"; do
    printf '\n# AISetup GitHub MCP token from GitHub CLI\ncommand -v gh >/dev/null 2>&1 && export %s="$(gh auth token 2>/dev/null)"\n' "$TOKEN_VAR" >>"$rc"
  done
  ok "Configured. Restart your terminal."
  gh auth status --hostname github.com >/dev/null 2>&1 </dev/null || warn "GitHub CLI is not signed in. Run gh auth login, then restart your terminal to load the token."
  result "$name" 'Installed' ''
}

say "${C_MAG}============================================================${C_0}"
say "${C_MAG}  AI development environment setup for Linux${C_0}"
say "${C_MAG}============================================================${C_0}"
info "System: $(. /etc/os-release; echo "$PRETTY_NAME")$([ $IS_WSL -eq 1 ] && echo ' (WSL)')"
info "Log file: $LOG"
if [ $UPDATE -eq 1 ]; then info "Update mode"; else info "Install mode (skip existing tools)"; fi

if [ ${#SUDO[@]} -gt 0 ]; then
  have sudo || { fail "Install sudo as root first."; exit 1; }
  info "System packages require sudo. Enter your password if requested."
  sudo -v || { fail "Authentication failed. Stopping."; exit 1; }
  (
    trap 'if [ -n "${sleeper:-}" ]; then kill "$sleeper" 2>/dev/null; fi; exit 0' TERM
    while :; do
      sleep 50 & sleeper=$!
      wait "$sleeper" || exit
      sleeper=''
      sudo -n true || exit
    done
  ) </dev/null >/dev/null 2>&1 & KEEP=$!
fi

step "Prepare package repositories"
apt_update; [ -z "$APT_ERR" ] || warn "Some package lists could not be refreshed. Later steps may fail."
apt_install 'Prerequisites' curl ca-certificates || { fail "Could not install prerequisites. Check your network connection."; exit 1; }
ok "Done"

want git    && tool Git git i_git
want gh     && tool 'GitHub CLI' gh i_gh
want node   && tool 'Node.js LTS' node i_node

if want python; then
  if have python3 && ! python3 -c 'import ensurepip, venv' 2>/dev/null; then
    step Python; st='Installed'; i_python || st="$FAIL_STATUS"; finish Python "$st" "$(ver python3 --version)"
  else tool Python python3 i_python; fi
fi

want uv && tool uv uv i_uv

if want pypackages; then
  step 'Python packages (markdown, pypdf, PySide6)'
  VENV="$HOME/.venvs/ai"
  [ -x "$VENV/bin/python" ] || run 'Create virtual environment' python3 -m venv "$VENV"
  for p in markdown pypdf PySide6; do
    pv() { "$VENV/bin/python" -c "import importlib.metadata as m; print(m.version('$p'))" 2>/dev/null; }
    st='Existing'; FAIL_STATUS='Failed'; old="$(pv)"
    if [ -z "$old" ] || [ $UPDATE -eq 1 ]; then
      if run "Install $p" "$VENV/bin/python" -m pip install -q --upgrade --disable-pip-version-check "$p"; then st='Installed'; else st="$FAIL_STATUS"; fi
      if [ "$st" = 'Installed' ] && [ "$(pv)" = "$old" ]; then run 'Connect to PyPI' curl -fsSI --max-time 30 -o /dev/null https://pypi.org/simple/pip/ || st="$FAIL_STATUS"; fi
    fi
    v="$(pv)"; [ -n "$v" ] || st="$FAIL_STATUS"
    finish "$p" "$st" "$v"
  done
  info "Activate the environment with source ~/.venvs/ai/bin/activate"
fi

if want chrome; then
  if [ "$ARCH" = amd64 ]; then tool 'Google Chrome (Playwright)' google-chrome i_chrome
  else step 'Google Chrome'; warn "Skipping Chrome on arm64."; result 'Google Chrome' 'Skipped' ''; fi
fi

for item in 'vscode|VS Code|code' 'desktop|Claude Desktop|claude-desktop'; do
  IFS='|' read -r key name cmd <<<"$item"
  want "$key" || continue
  if [ $IS_WSL -eq 1 ]; then step "$name"; warn "Use the Windows version with WSL. Skipping."; result "$name" 'Skipped' 'Use the Windows version with WSL'
  elif [ $HAS_DESKTOP -eq 0 ]; then step "$name"; warn "No graphical desktop detected. Skipping."; result "$name" 'Skipped' 'No desktop'
  elif [ "$key" = desktop ]; then
    step "$name"; st='Existing'; FAIL_STATUS='Failed'
    if have "$cmd" && [ $UPDATE -eq 0 ]; then ok "Already installed. Skipping."; elif i_desktop; then st='Installed'; else st="$FAIL_STATUS"; fi
    v="$(dpkg-query -W -f='${Version}' claude-desktop 2>/dev/null)"; [ -n "$v" ] || st="$FAIL_STATUS"
    finish "$name" "$st" "$v"
  else tool "$name" "$cmd" i_vscode; fi
done

TAILSCALE_NEW=0
if want tailscale; then
  if [ $IS_WSL -eq 1 ]; then step Tailscale; warn "Use the Windows version with WSL. Skipping."; result Tailscale 'Skipped' 'Use the Windows version with WSL'
  else
    have tailscale || TAILSCALE_NEW=1
    tool Tailscale tailscale i_tailscale
    have tailscale || TAILSCALE_NEW=0
  fi
fi

want claude && tool 'Claude Code' claude i_claude
want codex  && tool 'Codex CLI' codex i_codex
want agy    && tool 'Antigravity CLI' agy i_agy
want muse   && tool 'Muse Code' muse i_muse 'muse([ -]code)?'
if want grok; then
  # Grok also ships agent. Keep existing commands first on PATH.
  case ":$PATH:" in *":$HOME/.grok/bin:"*) ;; *) PATH="$PATH:$HOME/.grok/bin" ;; esac
  tool 'Grok Build' grok i_grok 'grok([ -]build)?'
fi

if want mcp; then
  step "Configure MCP servers (context7, playwright, github)"
  hash -r
  have npx || warn "Node.js is missing. Playwright, and GitHub on Antigravity, will not start without it"
  add_claude_mcp; add_codex_mcp; add_agy_mcp; add_muse_mcp; add_grok_mcp; set_github_token
fi

step "PATH"
RCS=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && RCS+=("$HOME/.zshrc")
for rc in "${RCS[@]}"; do
  if grep -qs '# AISetup PATH' "$rc"; then ok "Already configured in $rc"
  else printf '\n# AISetup PATH\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' >>"$rc"; ok "Added to $rc"; fi
  if want grok && [ -x "$HOME/.grok/bin/grok" ] && ! grep -qs '\.grok/bin' "$rc"; then
    printf '\n# AISetup Grok PATH\ncase ":$PATH:" in *":$HOME/.grok/bin:"*) ;; *) export PATH="$PATH:$HOME/.grok/bin" ;; esac\n' >>"$rc"
    ok "Added the Grok Build path to $rc"
  fi
done

say ""; say "${C_MAG}=================== Results ===================${C_0}"
for r in "${RESULTS[@]}"; do IFS='|' read -r n s v <<<"$r"
  case "$s" in Failed|Timeout) c=$C_RED ;; Skipped) c=$C_YEL ;; *) c=$C_GRN ;; esac
  say "  ${c}${s}${C_0}  $n${v:+  -  $v}"
done
say ""
if [ $FAILED -gt 0 ]; then
  say "${C_RED}Failed or timed out: $FAILED. See $LOG${C_0}"
  if [ $UPDATE -eq 1 ]; then say "Retry with --update to include tools that still have an older version."
  else say "Fix the issue and rerun to install missing items."; fi
else say "${C_GRN}All done!${C_0}"; fi
say ""; say "${C_CYAN}Next steps${C_0}"
say "  1. Restart your terminal."
say "  2. Run claude, codex, agy, muse and grok to sign in."
say "  3. In Claude Code, run /mcp to sign in to the MCP servers that need it."
say "  4. Optional Claude settings sync - bash Sync-ClaudeConfig.sh"
[ $TAILSCALE_NEW -eq 0 ] || say "  5. Run sudo tailscale up to sign in to Tailscale"
[ $FAILED -eq 0 ]
