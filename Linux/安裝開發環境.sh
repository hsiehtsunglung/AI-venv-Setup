#!/usr/bin/env bash
# AI 開發環境自動安裝（Ubuntu / Debian，含 WSL）
#
# 用法：bash 安裝開發環境.sh [--update] [--skip 項目] ...
#   --update        已安裝的工具也更新到最新版
#   --skip 項目     跳過指定項目，可重複使用：
#                   git gh node python pypackages uv chrome vscode desktop tailscale claude codex agy muse grok mcp
#   --timeout 分鐘  每個步驟的逾時（預設 15）
set -u

UPDATE=0; TIMEOUT=15; SKIP=" "
bad_option() { echo "$1 的參數錯誤或缺少值，請用 --help 看說明。" >&2; exit 2; }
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
    *) echo "不認得的參數：$1（用 --help 看說明）"; exit 2 ;;
  esac
  shift
done

# ---------------------------------------------------------------- 執行前檢查
if [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" -eq 0 ]; then
  echo "請不要用 sudo 執行，直接執行 bash 安裝開發環境.sh 即可，需要時會自己問密碼。"; exit 1
fi
if ! command -v apt-get >/dev/null; then echo "目前只支援 Ubuntu / Debian（需要 apt）。"; exit 1; fi
case "$(uname -m)" in x86_64|aarch64) ;; *) echo "只支援 64 位元（x86_64 / arm64）。"; exit 1 ;; esac
ARCH="$(dpkg --print-architecture)"

IS_WSL=0; grep -qi microsoft /proc/version 2>/dev/null && IS_WSL=1
HAS_DESKTOP=0
if [ $IS_WSL -eq 0 ] && { [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || compgen -G '/usr/share/xsessions/*.desktop' >/dev/null || compgen -G '/usr/share/wayland-sessions/*.desktop' >/dev/null; }; then HAS_DESKTOP=1; fi

# WSL 會把 Windows 的 PATH 接進來，會誤把 Windows 的 node、codex 當成 Linux 的，所以先拿掉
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

RESULTS=(); FAILED=0; FAIL_STATUS='失敗'
result() { RESULTS+=("$1|$2|$3"); case "$2" in 失敗|逾時) FAILED=$((FAILED+1)) ;; esac; }
want()   { case "$SKIP" in *" $1 "*) return 1 ;; *) return 0 ;; esac; }
have()   { command -v "$1" >/dev/null 2>&1; }
ver()    { "$@" 2>/dev/null | head -n1; }

# 執行一個步驟：輸出寫進紀錄檔；失敗時把最後幾行顯示出來
run() {
  local label="$1" rc; shift
  printf '\n--- RUN %s: %s\n' "$label" "$*" >>"$LOG"
  timeout --foreground -k 15 "${TIMEOUT}m" "$@" </dev/null >"$STEPLOG" 2>&1; rc=$?
  cat "$STEPLOG" >>"$LOG"
  FAIL_STATUS='失敗'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then FAIL_STATUS='逾時'; fail "$label 超過 $TIMEOUT 分鐘沒有完成，已跳過"
  elif [ $rc -ne 0 ]; then fail "$label 失敗（代碼 $rc）"; tail -n 4 "$STEPLOG" | sed 's/^/         /'; fi
  return $rc
}
SUDO=(); [ "$(id -u)" -ne 0 ] && SUDO=(sudo)
# sudo 要包在 timeout 裡面會殺不掉 root 的程序，所以讓 timeout 跟著用 root 執行
srun() { local label="$1" rc; shift
  printf '\n--- SUDO %s: %s\n' "$label" "$*" >>"$LOG"
  "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a timeout --foreground -k 15 "${TIMEOUT}m" "$@" </dev/null >"$STEPLOG" 2>&1; rc=$?
  cat "$STEPLOG" >>"$LOG"
  FAIL_STATUS='失敗'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then FAIL_STATUS='逾時'; fail "$label 超過 $TIMEOUT 分鐘沒有完成，已跳過"
  elif [ $rc -ne 0 ]; then fail "$label 失敗（代碼 $rc）"; tail -n 4 "$STEPLOG" | sed 's/^/         /'; fi
  return $rc
}
# 來源連不上時，apt-get update 只會警告、照樣回傳 0，之後 install 也會說「已是最新版」。
# 所以記下沒抓到的來源，更新時再用 apt_fresh 確認這個套件自己的來源有抓到，才算更新成功
APT_ERR=''
apt_update() {
  local rc; srun "apt update" env LC_ALL=C apt-get -o DPkg::Lock::Timeout=300 update; rc=$?
  APT_ERR="$(grep '^Err:' "$STEPLOG")"; [ $rc -ne 0 ] && [ -z "$APT_ERR" ] && APT_ERR='全部'
  return $rc
}
apt_fresh() {
  [ $UPDATE -eq 1 ] && [ -n "$APT_ERR" ] || return 0
  local uri; for uri in $(apt-cache policy "$1" | grep -oE '[a-z+]+:/[^ ]+' | sort -u); do
    [ "$APT_ERR" = '全部' ] || grep -qF " $uri " <<<"$APT_ERR" || continue
    fail "套件來源 $uri 沒有更新成功，無法確認 $1 是不是最新版"; return 1
  done
}
apt_install() { local label="$1"; shift; srun "安裝 $label" apt-get -o DPkg::Lock::Timeout=300 install -y "$@"; }
fetch()       { run "下載 $1" curl -fsSL --retry 3 -o "$3" "$2"; }

# 顯示並記錄：名稱 狀態 版本。安裝或更新沒成功時，就算還有舊版可用也要算失敗
finish() {
  case "$2" in
    失敗|逾時) [ -z "$3" ] || warn "沒有安裝或更新成功，目前的版本：$1 $3" ;;
    *) ok "$1 $3" ;;
  esac
  result "$1" "$2" "$3"
}

# 通用流程：tool 名稱 指令 安裝函式。先看安裝函式的結束代碼，再確認指令在不在
tool() {
  local name="$1" cmd="$2" installer="$3" pattern="${4:-}" status='已存在'
  FAIL_STATUS='失敗'
  step "$name"
  if have "$cmd" && [ $UPDATE -eq 0 ]; then
    [ -n "$pattern" ] || ok "已安裝，略過"
  else
    if "$installer"; then status='已安裝'; else status="$FAIL_STATUS"; fi
    hash -r
  fi
  if [ -n "$pattern" ]; then
    local output version rc
    output="$(MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 timeout -k 5 30 "$cmd" --version </dev/null 2>/dev/null)"; rc=$?
    version="$(grep -Eim1 "^[[:space:]]*$pattern([ -]cli)?[[:space:]]+v?[0-9]+[.][0-9]+" <<<"$output")"
    if [ "$rc" -eq 0 ] && [ -n "$version" ]; then
      finish "$name" "$status" "$version"
    else
      if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then FAIL_STATUS='逾時'; fi
      fail "無法確認 $name 版本，請檢查 $cmd --version 和 PATH"
      result "$name" "$FAIL_STATUS" ''
    fi
  elif have "$cmd"; then finish "$name" "$status" "$(ver "$cmd" --version)"
  else fail "找不到 $cmd"; result "$name" "$FAIL_STATUS" ''; fi
}

# ---------------------------------------------------------------- 各項目的安裝方式
i_git() { apt_install Git git && apt_fresh git; }
i_gh() {
  fetch 'GitHub CLI 金鑰' https://cli.github.com/packages/githubcli-archive-keyring.gpg "$WORK/gh.gpg" || return 1
  srun '設定 GitHub CLI 來源' install -D -m 644 "$WORK/gh.gpg" /etc/apt/keyrings/githubcli-archive-keyring.gpg || return 1
  echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" >"$WORK/github-cli.list"
  srun '設定 GitHub CLI 來源' install -D -m 644 "$WORK/github-cli.list" /etc/apt/sources.list.d/github-cli.list || return 1
  apt_update && apt_install 'GitHub CLI' gh
}
i_node() {
  fetch 'Node.js 來源設定' https://deb.nodesource.com/setup_lts.x "$WORK/node.sh" || return 1
  srun '設定 Node.js 來源' bash "$WORK/node.sh" || return 1
  apt_install 'Node.js' nodejs
}
i_python() { apt_install Python python3 python3-venv python3-pip && apt_fresh python3; }
i_uv()     { fetch uv https://astral.sh/uv/install.sh "$WORK/uv.sh" && run '安裝 uv' env UV_NO_MODIFY_PATH=1 sh "$WORK/uv.sh"; }
i_chrome() { fetch 'Google Chrome' https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb "$WORK/chrome.deb" && apt_install 'Google Chrome' "$WORK/chrome.deb"; }
i_vscode() {
  local a=x64; [ "$ARCH" = arm64 ] && a=arm64
  fetch 'VS Code' "https://update.code.visualstudio.com/latest/linux-deb-$a/stable" "$WORK/code.deb" && apt_install 'VS Code' "$WORK/code.deb"
}
i_desktop() {
  have gpg || apt_install gnupg gnupg || return 1
  fetch 'Claude Desktop 金鑰' https://downloads.claude.ai/claude-desktop/key.asc "$WORK/claude.asc" || return 1
  if ! gpg --show-keys --with-colons "$WORK/claude.asc" 2>/dev/null | grep -q '^fpr:*31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE:'; then
    fail "Claude Desktop 的金鑰和官方公布的不符，為了安全已停止"; return 1
  fi
  srun '設定 Claude Desktop 來源' install -m 644 "$WORK/claude.asc" /usr/share/keyrings/claude-desktop-archive-keyring.asc || return 1
  echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" >"$WORK/claude.list"
  srun '設定 Claude Desktop 來源' install -m 644 "$WORK/claude.list" /etc/apt/sources.list.d/claude-desktop.list || return 1
  apt_update && apt_install 'Claude Desktop' claude-desktop
}
i_tailscale() { # 官方安裝程式的 apt update 抓不到來源也會回報成功，更新時要自己再確認
  fetch Tailscale https://tailscale.com/install.sh "$WORK/tailscale.sh" && srun '安裝 Tailscale' sh "$WORK/tailscale.sh" || return 1
  [ $UPDATE -eq 0 ] || { apt_update; apt_install Tailscale tailscale && apt_fresh tailscale; }
}
i_claude() { fetch 'Claude Code' https://claude.ai/install.sh "$WORK/claude.sh" && run '安裝 Claude Code' bash "$WORK/claude.sh" latest; }
i_codex()  { fetch Codex https://chatgpt.com/codex/install.sh "$WORK/codex.sh" && run '安裝 Codex' env CODEX_NON_INTERACTIVE=1 sh "$WORK/codex.sh"; }
i_agy()    { # 官方安裝程式偵測到既有檔案就不會重裝，更新時先移開，失敗再放回來
  local bin="$HOME/.local/bin/agy" rc
  fetch Antigravity https://antigravity.google/cli/install.sh "$WORK/agy.sh" || return 1
  [ -f "$bin" ] && mv -f "$bin" "$bin.old"
  run '安裝 Antigravity' bash "$WORK/agy.sh"; rc=$?
  if [ $rc -eq 0 ] && [ -f "$bin" ]; then rm -f "$bin.old"
  elif [ -f "$bin.old" ]; then mv -f "$bin.old" "$bin"; [ $rc -ne 0 ] || rc=1; fi
  return $rc
}
i_muse()   { # MUSE_LOGIN=0：下載被拒時不要停下來等人登入
  fetch 'Muse Code' https://dev.meta.ai/install.sh "$WORK/muse.sh" && run '安裝 Muse Code' env MUSE_LOGIN=0 MUSE_NO_MODIFY_PATH=1 bash "$WORK/muse.sh"
}
# SHELL=/bin/sh：官方安裝程式就不會改 .bashrc/.zshrc（它會把 Grok 排到 PATH 最前面，蓋掉別的 agent），PATH 由後面的步驟加在尾端
i_grok()   { fetch 'Grok Build' https://x.ai/cli/install.sh "$WORK/grok.sh" && run '安裝 Grok Build' env SHELL=/bin/sh bash "$WORK/grok.sh"; }

# ---------------------------------------------------------------- MCP（只補缺少的，不動已經有的設定）
MCPS=(context7 playwright github); TOKEN_VAR=GITHUB_PERSONAL_ACCESS_TOKEN
# AI 工具的設定指令：輸入直接關閉、最多等 3 分鐘，工具停下來等人回答時不會卡住整個安裝。輸出留在 $STEPLOG
# 寫進紀錄檔前遮掉看起來像權杖的內容，分享紀錄檔時才不會外洩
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
  # 成功時不記錄輸出（清單指令會列出使用者現有的設定）；失敗時才記，並先遮掉權杖
  if [ $rc -eq 0 ]; then echo ok >>"$LOG"; else { echo "rc=$rc"; redact <"$STEPLOG"; } >>"$LOG"; fi
  MCP_TIMEOUT=0; FAIL_STATUS='失敗'
  if [ $rc -eq 124 ] || [ $rc -eq 137 ]; then MCP_TIMEOUT=1; FAIL_STATUS='逾時'; fi
  return $rc
}
# 結果表一個工具一列：mcp_result 名稱 "要接的" "沒接上的" 失敗狀態。有沒接上的就算失敗
mcp_result() {
  if [ -n "$3" ]; then result "$1" "$4" "沒接上：$3"; else result "$1" '已安裝' "$2"; fi
}
ask() { local r; read -r -p "    $1" r; case "$r" in [Yy]*) return 0 ;; *) return 1 ;; esac; }

add_claude_mcp() {
  # Claude Code：用官方 marketplace 的外掛，MCP 和外掛內的 skill 會一起裝好
  local name='MCP (Claude Code)' n todo=() bad=() stop=0 st='失敗'
  have claude || { warn "Claude Code：還沒安裝，略過"; result "$name" '略過' ''; return; }
  mrun claude plugin list || { fail "Claude Code：讀不到外掛清單"; result "$name" "$FAIL_STATUS" ''; return; }
  for n in "${MCPS[@]}"; do grep -q "$n@" "$STEPLOG" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Claude Code：已經有 ${MCPS[*]}"; result "$name" '已存在' "${MCPS[*]}"; return; }
  mrun claude plugin marketplace list
  if ! grep -q claude-plugins-official "$STEPLOG"; then
    mrun claude plugin marketplace add anthropics/claude-plugins-official
    [ $MCP_TIMEOUT -eq 1 ] && { stop=1; st="$FAIL_STATUS"; }
  fi
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    if mrun claude plugin install "$n@claude-plugins-official" --scope user; then ok "Claude Code：已接上 $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Claude Code：$n 沒有接上"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

add_codex_mcp() {
  local name='MCP (Codex)' dir="${CODEX_HOME:-$HOME/.codex}" file n todo=() bak=''
  have codex || { warn "Codex：還沒安裝，略過"; result "$name" '略過' ''; return; }
  file="$dir/config.toml"; mkdir -p "$dir"
  # 先確認 codex 讀得了現有的設定；讀不了就不要動它，也不能當成「已存在」
  if [ -s "$file" ] && ! mrun codex mcp list; then fail "Codex：讀不了現有的設定檔，沒有更動：$file"; result "$name" "$FAIL_STATUS" '設定檔讀不了'; return; fi
  for n in "${MCPS[@]}"; do grep -qsE "^[[:space:]]*\[mcp_servers\.\"?$n\"?\]" "$file" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Codex：已經有 ${MCPS[*]}"; result "$name" '已存在' "${MCPS[*]}"; return; }
  if [ -f "$file" ]; then bak="$file.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$file" "$bak" || { fail "Codex：備份設定失敗，略過"; mcp_result "$name" "${todo[*]}" "${todo[*]}" '失敗'; return; }; fi
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   printf '\n[mcp_servers.context7]\nurl = "https://mcp.context7.com/mcp"\n' ;;
      playwright) printf '\n[mcp_servers.playwright]\ncommand = "npx"\nargs = ["-y", "@playwright/mcp@latest", "--browser", "chrome", "--isolated", "--headless"]\n' ;;
      github)     printf '\n[mcp_servers.github]\nurl = "https://api.githubcopilot.com/mcp/"\nbearer_token_env_var = "%s"\n' "$TOKEN_VAR" ;;
    esac >>"$file"
  done
  # 寫完請 codex 讀一次，讀不了就還原
  if mrun codex mcp list; then ok "Codex：已接上 ${todo[*]}"; mcp_result "$name" "${todo[*]}" '' ''
  else
    if [ -n "$bak" ]; then cp -p "$bak" "$file"; else rm -f "$file"; fi
    fail "Codex：讀不了新的設定，已還原成原本的"; mcp_result "$name" "${todo[*]}" "${todo[*]}" "$FAIL_STATUS"
  fi
}

add_agy_mcp() {
  local name='MCP (Antigravity)' n todo=() bad=() stop=0 st='失敗'
  have agy || { warn "Antigravity：還沒安裝，略過"; result "$name" '略過' ''; return; }
  mrun agy mcp list || { fail "Antigravity：讀不到 MCP 清單"; result "$name" "$FAIL_STATUS" ''; return; }
  for n in "${MCPS[@]}"; do grep -qE "^[[:space:]]*$n[[:space:]]" "$STEPLOG" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Antigravity：已經有 ${MCPS[*]}"; result "$name" '已存在' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   mrun agy mcp add context7 https://mcp.context7.com/mcp ;;
      playwright) mrun agy mcp add playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     mrun agy mcp add github -- npx -y mcp-remote https://api.githubcopilot.com/mcp/ --header "Authorization:Bearer \${$TOKEN_VAR}" ;;
    esac
    if [ $? -eq 0 ]; then ok "Antigravity：已接上 $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Antigravity：$n 沒有接上"; fi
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
    warn "讀取這個清單需要 python3 或 Node.js，請先安裝其中一個" >&2
    return 1
  fi
}

add_muse_mcp() {
  local name='MCP (Muse Code)' n have_names todo=() bad=() stop=0 st='失敗'
  have muse || { warn "Muse Code：還沒安裝，略過"; result "$name" '略過' ''; return; }
  mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp list --user --json || { fail "Muse Code：讀不到 MCP 清單"; result "$name" "$FAIL_STATUS" ''; return; }
  have_names="$(mcp_json_names muse "$STEPLOG")" || { fail "Muse Code：讀不到 MCP 清單"; result "$name" '失敗' ''; return; }
  for n in "${MCPS[@]}"; do grep -qxF "$n" <<<"$have_names" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Muse Code：已經有 ${MCPS[*]}"; result "$name" '已存在' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add context7 --url https://mcp.context7.com/mcp --user ;;
      playwright) mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add playwright --user -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     mrun env MUSE_NO_AUTO_UPDATE=1 MUSE_LOGIN=0 muse mcp add github --url https://api.githubcopilot.com/mcp/ --bearer-token-env-var "$TOKEN_VAR" --user ;;
    esac
    if [ $? -eq 0 ]; then ok "Muse Code：已接上 $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Muse Code：$n 沒有接上"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

grok_mrun() {
  # 在暫存空目錄 $WORK 執行，避免目前資料夾的 .grok/config.toml 遮蔽使用者設定；並移除權杖環境變數
  local d="$PWD" rc
  cd "$WORK" 2>/dev/null || true
  mrun env -u "$TOKEN_VAR" "$@"; rc=$?
  cd "$d" 2>/dev/null || true
  return $rc
}

add_grok_mcp() {
  local name='MCP (Grok Build)' grok='' n have_names todo=() bad=() stop=0 st='失敗'
  if have grok; then grok=grok
  elif [ -x "$HOME/.grok/bin/grok" ]; then grok="$HOME/.grok/bin/grok"
  else warn "Grok Build：還沒安裝，略過"; result "$name" '略過' ''; return; fi
  grok_mrun "$grok" mcp list --json || { fail "Grok Build：讀不到 MCP 清單"; result "$name" "$FAIL_STATUS" ''; return; }
  have_names="$(mcp_json_names grok "$STEPLOG")" || { fail "Grok Build：讀不到 MCP 清單"; result "$name" '失敗' ''; return; }
  for n in "${MCPS[@]}"; do grep -qxF "$n" <<<"$have_names" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Grok Build：已經有 ${MCPS[*]}"; result "$name" '已存在' "${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    [ $stop -eq 1 ] && { bad+=("$n"); continue; }
    case "$n" in
      context7)   grok_mrun "$grok" mcp add --scope user --transport http context7 https://mcp.context7.com/mcp ;;
      playwright) grok_mrun "$grok" mcp add --scope user playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     grok_mrun "$grok" mcp add --scope user --transport http github https://api.githubcopilot.com/mcp/ -H "Authorization: Bearer \${$TOKEN_VAR}" ;;
    esac
    if [ $? -eq 0 ]; then ok "Grok Build：已接上 $n"
    else st="$FAIL_STATUS"; stop=$MCP_TIMEOUT; bad+=("$n"); fail "Grok Build：$n 沒有接上"; fi
  done
  mcp_result "$name" "${todo[*]}" "${bad[*]-}" "$st"
}

set_github_token() {
  # github MCP 需要 token。這裡只寫「開終端機時向 gh 拿」，不把 token 本身存進檔案
  local name='GitHub MCP token' rc rcs=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && rcs+=("$HOME/.zshrc")
  if [ -n "${!TOKEN_VAR:-}" ] || grep -qs "$TOKEN_VAR" "${rcs[@]}"; then ok "github MCP 的 token 已經設好"; result "$name" '已存在' ''; return; fi
  warn "github MCP 需要 token，這台還沒設定。"
  if ! have gh || [ ! -t 0 ]; then info "其他 MCP 不受影響。之後在終端機再執行一次這個檔案就可以設定。"; result "$name" '略過' '再執行一次可設定'; return; fi
  info "可以直接用 GitHub CLI 的登入，每次開終端機時自動帶入。"
  info "在終端機執行的程式都讀得到，權限等同你的 GitHub 登入。"
  ask "輸入 Y 設定，其他鍵略過：" || { info "已略過，其他 MCP 不受影響。"; result "$name" '略過' '再執行一次可設定'; return; }
  for rc in "${rcs[@]}"; do
    printf '\n# AISetup：github MCP 的 token，取自 GitHub CLI 的登入\ncommand -v gh >/dev/null 2>&1 && export %s="$(gh auth token 2>/dev/null)"\n' "$TOKEN_VAR" >>"$rc"
  done
  ok "已設定，重新開啟終端機後生效"
  gh auth status --hostname github.com >/dev/null 2>&1 </dev/null || warn "GitHub CLI 還沒登入：執行 gh auth login 後，重新開啟終端機才拿得到 token"
  result "$name" '已安裝' ''
}

# ================================================================ 開始
say "${C_MAG}============================================================${C_0}"
say "${C_MAG}  AI 開發環境自動安裝（Linux）${C_0}"
say "${C_MAG}============================================================${C_0}"
info "系統：$(. /etc/os-release; echo "$PRETTY_NAME")$([ $IS_WSL -eq 1 ] && echo '（WSL）')"
info "紀錄檔：$LOG"
if [ $UPDATE -eq 1 ]; then info "模式：更新"; else info "模式：安裝（已安裝的會略過）"; fi

if [ ${#SUDO[@]} -gt 0 ]; then
  have sudo || { fail "這台沒有 sudo，請先用 root 安裝 sudo。"; exit 1; }
  info "安裝系統套件需要你的密碼："
  sudo -v || { fail "密碼驗證失敗，已停止。"; exit 1; }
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

step "準備套件來源"
apt_update; [ -z "$APT_ERR" ] || warn "有套件來源沒有更新成功，後面的項目可能會受影響"
apt_install '基本工具' curl ca-certificates || { fail "裝不了基本工具，已停止，請確認網路。"; exit 1; }
ok "完成"

want git    && tool Git git i_git
want gh     && tool 'GitHub CLI' gh i_gh
want node   && tool 'Node.js LTS' node i_node

if want python; then
  # 有 python3 但沒有 venv 模組時也要補裝
  if have python3 && ! python3 -c 'import ensurepip, venv' 2>/dev/null; then
    step Python; st='已安裝'; i_python || st="$FAIL_STATUS"; finish Python "$st" "$(ver python3 --version)"
  else tool Python python3 i_python; fi
fi

want uv && tool uv uv i_uv

if want pypackages; then
  # Ubuntu / Debian 不允許把套件直接裝進系統 Python，所以放在獨立的虛擬環境
  step 'Python 套件（markdown、pypdf：轉 PDF 用，PySide6：視窗程式用）'
  VENV="$HOME/.venvs/ai"
  [ -x "$VENV/bin/python" ] || run '建立虛擬環境' python3 -m venv "$VENV"
  for p in markdown pypdf PySide6; do
    pv() { "$VENV/bin/python" -c "import importlib.metadata as m; print(m.version('$p'))" 2>/dev/null; }
    st='已存在'; FAIL_STATUS='失敗'; old="$(pv)"
    if [ -z "$old" ] || [ $UPDATE -eq 1 ]; then
      if run "安裝 $p" "$VENV/bin/python" -m pip install -q --upgrade --disable-pip-version-check "$p"; then st='已安裝'; else st="$FAIL_STATUS"; fi
      # 連不上 PyPI 時，pip 會說已裝的版本「已符合」並回傳 0，所以版本沒變就要確認連得到
      if [ "$st" = '已安裝' ] && [ "$(pv)" = "$old" ]; then run '連線到 PyPI' curl -fsSI --max-time 30 -o /dev/null https://pypi.org/simple/pip/ || st="$FAIL_STATUS"; fi
    fi
    v="$(pv)"; [ -n "$v" ] || st="$FAIL_STATUS"
    finish "$p" "$st" "$v"
  done
  info "使用前先執行：source ~/.venvs/ai/bin/activate"
fi

if want chrome; then
  if [ "$ARCH" = amd64 ]; then tool 'Google Chrome（playwright 用）' google-chrome i_chrome
  else step 'Google Chrome'; warn "沒有 arm64 版，略過"; result 'Google Chrome' '略過' ''; fi
fi

for item in 'vscode|VS Code|code' 'desktop|Claude Desktop|claude-desktop'; do
  IFS='|' read -r key name cmd <<<"$item"
  want "$key" || continue
  if [ $IS_WSL -eq 1 ]; then step "$name"; warn "WSL 請用 Windows 版，略過"; result "$name" '略過' 'WSL 請用 Windows 版'
  elif [ $HAS_DESKTOP -eq 0 ]; then step "$name"; warn "這台沒有桌面環境，略過"; result "$name" '略過' '沒有桌面環境'
  elif [ "$key" = desktop ]; then
    step "$name"; st='已存在'; FAIL_STATUS='失敗'
    if have "$cmd" && [ $UPDATE -eq 0 ]; then ok "已安裝，略過"; elif i_desktop; then st='已安裝'; else st="$FAIL_STATUS"; fi
    v="$(dpkg-query -W -f='${Version}' claude-desktop 2>/dev/null)"; [ -n "$v" ] || st="$FAIL_STATUS"
    finish "$name" "$st" "$v"
  else tool "$name" "$cmd" i_vscode; fi
done

TAILSCALE_NEW=0
if want tailscale; then
  if [ $IS_WSL -eq 1 ]; then step Tailscale; warn "WSL 請用 Windows 版，略過"; result Tailscale '略過' 'WSL 請用 Windows 版'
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
  # Grok 也提供 agent，保留現有指令的優先順序。
  case ":$PATH:" in *":$HOME/.grok/bin:"*) ;; *) PATH="$PATH:$HOME/.grok/bin" ;; esac
  tool 'Grok Build' grok i_grok 'grok([ -]build)?'
fi

if want mcp; then
  step "接上 MCP（context7、playwright、github）"
  hash -r
  have npx || warn "找不到 Node.js，playwright 和 Antigravity 的 github 會無法啟動"
  add_claude_mcp; add_codex_mcp; add_agy_mcp; add_muse_mcp; add_grok_mcp; set_github_token
fi

# ---------------------------------------------------------------- PATH
step "PATH"
RCS=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && RCS+=("$HOME/.zshrc")
for rc in "${RCS[@]}"; do
  if grep -qs '# AISetup PATH' "$rc"; then ok "已經設好：$rc"
  else printf '\n# AISetup PATH\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' >>"$rc"; ok "已加入：$rc"; fi
  if want grok && [ -x "$HOME/.grok/bin/grok" ] && ! grep -qs '\.grok/bin' "$rc"; then
    printf '\n# AISetup Grok PATH\ncase ":$PATH:" in *":$HOME/.grok/bin:"*) ;; *) export PATH="$PATH:$HOME/.grok/bin" ;; esac\n' >>"$rc"
    ok "已加入 Grok Build 的路徑：$rc"
  fi
done

# ---------------------------------------------------------------- 結果
say ""; say "${C_MAG}=================== 安裝結果 ===================${C_0}"
for r in "${RESULTS[@]}"; do IFS='|' read -r n s v <<<"$r"
  case "$s" in 失敗|逾時) c=$C_RED ;; 略過) c=$C_YEL ;; *) c=$C_GRN ;; esac
  say "  ${c}${s}${C_0}  $n${v:+  —  $v}"
done
say ""
if [ $FAILED -gt 0 ]; then
  say "${C_RED}有 $FAILED 個項目失敗或逾時，詳情請看：$LOG${C_0}"
  if [ $UPDATE -eq 1 ]; then say "處理後請再加 --update 執行一次；不加的話，沒更新到的舊版會直接略過。"
  else say "處理後再執行一次即可，已裝好的會自動略過。"; fi
else say "${C_GRN}全部完成！${C_0}"; fi
say ""; say "${C_CYAN}下一步：${C_0}"
say "  1. 關閉並重新開啟終端機"
say "  2. 分別執行 claude、codex、agy、muse、grok 完成首次登入"
say "  3. 在 Claude Code 輸入 /mcp，完成需要登入的 MCP"
say "  4. 要同步 Claude 設定：bash 新電腦同步.sh"
[ $TAILSCALE_NEW -eq 0 ] || say "  5. 執行 sudo tailscale up 登入 Tailscale"
[ $FAILED -eq 0 ]
