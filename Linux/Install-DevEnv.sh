#!/usr/bin/env bash
# AI development environment setup for Ubuntu or Debian, including WSL.
#
# Usage: bash Install-DevEnv.sh [--update] [--skip ITEM] ...
#   --update           Also update installed tools
#   --skip ITEM        Repeat this option to omit more than one item:
#                      git gh node python pypackages uv chrome vscode desktop claude codex agy
#   --timeout MINUTES  Limit each step to this many minutes (default 15)
set -u

UPDATE=0; TIMEOUT=15; SKIP=" "
bad_option() { echo "Missing or invalid value for $1. See --help." >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --update) UPDATE=1 ;;
    --skip)
      case "${2:-}" in
        git|gh|node|python|pypackages|uv|chrome|vscode|desktop|claude|codex|agy) SKIP="$SKIP$2 " ;;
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
  local name="$1" cmd="$2" installer="$3" status='Existing'
  step "$name"
  if have "$cmd" && [ $UPDATE -eq 0 ]; then ok "Already installed. Skipping."
  else
    FAIL_STATUS='Failed'
    if "$installer"; then status='Installed'; else status="$FAIL_STATUS"; fi
    hash -r
  fi
  if have "$cmd"; then finish "$name" "$status" "$(ver "$cmd" --version)"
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

want claude && tool 'Claude Code' claude i_claude
want codex  && tool 'Codex CLI' codex i_codex
want agy    && tool 'Antigravity CLI' agy i_agy

step "PATH"
RCS=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && RCS+=("$HOME/.zshrc")
for rc in "${RCS[@]}"; do
  if grep -qs '# AISetup PATH' "$rc"; then ok "Already configured in $rc"
  else printf '\n# AISetup PATH\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' >>"$rc"; ok "Added to $rc"; fi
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
say "  2. Run claude, codex and agy to sign in."
say "  3. Optional Claude settings sync - bash Sync-ClaudeConfig.sh"
[ $FAILED -eq 0 ]
