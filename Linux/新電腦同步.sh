#!/usr/bin/env bash
# 新電腦同步（Linux）：把 GitHub 上的 Claude 設定接到 ~/.claude，並接上 MCP
#
# 用法：bash 新電腦同步.sh [--yes] [--skip-mcp]
#   --yes       覆蓋前不詢問（仍會備份）
#   --skip-mcp  不接 MCP
# 首次執行請輸入自己的私人設定庫、Git 名稱和電子郵件。也可設定
# AISETUP_REPO_URL、AISETUP_GIT_NAME、AISETUP_GIT_EMAIL 和 AISETUP_CONFIG_DIR。
set -u

YES=0; SKIP_MCP=0
for a in "$@"; do
  case "$a" in
    --yes) YES=1 ;; --skip-mcp) SKIP_MCP=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "不認得的參數：$a（用 --help 看說明）"; exit 2 ;;
  esac
done

CONFIG_DIR="${AISETUP_CONFIG_DIR:-$HOME/.claude}"
REPO_URL="${AISETUP_REPO_URL:-}"
GIT_NAME="${AISETUP_GIT_NAME:-}"
GIT_EMAIL="${AISETUP_GIT_EMAIL:-}"
MCPS=(context7 playwright github); TOKEN_VAR=GITHUB_PERSONAL_ACCESS_TOKEN

if [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" -eq 0 ]; then echo "請不要用 sudo 執行。"; exit 1; fi
# WSL 會接進 Windows 的 PATH，先拿掉，避免用到 Windows 的 codex、gh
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
  [ "$YES" -eq 0 ] || stop "缺少 $1，請提供 $3 或移除 --yes"
  printf '    %s: ' "$2"
  IFS= read -r value && [[ "$value" =~ [^[:space:]] ]] || stop "未輸入 $1，已停止"
  printf -v "$1" '%s' "$value"
}
credential_safe() {
  # 每次同步都檢查索引與忽略規則。
  if g ls-files --error-unmatch .credentials.json >/dev/null 2>&1; then fail "登入憑證 .credentials.json 已經被 git 追蹤，請先處理，不要同步"; return 1; fi
  if ! g check-ignore -q .credentials.json; then fail ".gitignore 沒有排除登入憑證 .credentials.json，同步可能會把它上傳，已停止"; return 1; fi
  ok "登入憑證不會被上傳"
}

set_retention() {
  # 對話紀錄保留 3650 天（Claude Code 預設 30 天會自動刪除）。一定要在下載最新設定之後才改，避免拿舊設定去改而衝突
  have node || { warn "找不到 Node.js，沒有設定 Claude 對話保留天數（不影響同步）"; return; }
  node - "$CONFIG_DIR" <<'RETENTION_JS' || { warn "無法設定 Claude 對話保留天數，請確認 Node.js 和 settings.json（不影響同步）"; return; }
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
  ok "Claude 對話保留天數：3650 天"
}

check() {
  # 檢查常見設定檔和本機分支。
  step "檢查"
  local f
  for f in CLAUDE.md settings.json skills memory; do if [ -e "$CONFIG_DIR/$f" ]; then ok "$f"; else warn "沒有 $f"; fi; done
  if [ "$(g rev-parse HEAD)" = "$(g rev-parse origin/main)" ]; then ok "與 origin/main 相同"; else warn "與 origin/main 不同"; fi
  if [ -z "$(g status --porcelain)" ]; then ok "沒有還沒上傳的修改"; else warn "有本機變更。要新增同步檔案，請先檢查內容再用 git add 指定檔案。"; fi
  if [ -f "$CONFIG_DIR/.credentials.json" ]; then ok "已登入 Claude"; else warn "還沒登入 Claude，請執行 claude 登入"; fi
  if grep -qsiE 'powershell|pwsh|\.ps1|[a-z]:\\\\' "$CONFIG_DIR/settings.json"; then
    warn "settings.json 裡有 Windows 專用的設定（例如 PowerShell hook），在 Linux 可能會出錯"
  fi
}

add_claude_mcp() {
  have claude || { warn "Claude Code：還沒安裝，略過"; return; }
  local n todo=() list; list="$(claude plugin list 2>/dev/null)"
  for n in "${MCPS[@]}"; do grep -q "$n@" <<<"$list" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Claude Code：已經有 ${MCPS[*]}"; return; }
  claude plugin marketplace list 2>/dev/null | grep -q claude-plugins-official || claude plugin marketplace add anthropics/claude-plugins-official >/dev/null 2>&1 </dev/null
  for n in "${todo[@]}"; do
    if claude plugin install "$n@claude-plugins-official" --scope user >/dev/null 2>&1 </dev/null; then ok "Claude Code：已接上 $n"; else fail "Claude Code：$n 沒有接上"; fi
  done
}

add_codex_mcp() {
  have codex || { warn "Codex：還沒安裝，略過"; return; }
  local dir="${CODEX_HOME:-$HOME/.codex}" file n todo=() bak=''
  file="$dir/config.toml"; mkdir -p "$dir"
  for n in "${MCPS[@]}"; do grep -qsE "^[[:space:]]*\[mcp_servers\.\"?$n\"?\]" "$file" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Codex：已經有 ${MCPS[*]}"; return; }
  if [ -f "$file" ]; then bak="$file.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$file" "$bak" || { fail "Codex：備份設定失敗，略過"; return; }; fi
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   printf '\n[mcp_servers.context7]\nurl = "https://mcp.context7.com/mcp"\n' ;;
      playwright) printf '\n[mcp_servers.playwright]\ncommand = "npx"\nargs = ["-y", "@playwright/mcp@latest", "--browser", "chrome", "--isolated", "--headless"]\n' ;;
      github)     printf '\n[mcp_servers.github]\nurl = "https://api.githubcopilot.com/mcp/"\nbearer_token_env_var = "%s"\n' "$TOKEN_VAR" ;;
    esac >>"$file"
  done
  if codex mcp list >/dev/null 2>&1 </dev/null; then ok "Codex：已接上 ${todo[*]}"
  else if [ -n "$bak" ]; then cp -p "$bak" "$file"; else rm -f "$file"; fi; fail "Codex：讀不了新的設定，已還原成原本的"; fi
}

add_agy_mcp() {
  have agy || { warn "Antigravity：還沒安裝，略過"; return; }
  local n todo=() list; list="$(agy mcp list 2>/dev/null </dev/null)"
  for n in "${MCPS[@]}"; do grep -qE "^[[:space:]]*$n[[:space:]]" <<<"$list" || todo+=("$n"); done
  [ ${#todo[@]} -eq 0 ] && { ok "Antigravity：已經有 ${MCPS[*]}"; return; }
  for n in "${todo[@]}"; do
    case "$n" in
      context7)   agy mcp add context7 https://mcp.context7.com/mcp ;;
      playwright) agy mcp add playwright -- npx -y @playwright/mcp@latest --browser chrome --isolated --headless ;;
      github)     agy mcp add github -- npx -y mcp-remote https://api.githubcopilot.com/mcp/ --header "Authorization:Bearer \${$TOKEN_VAR}" ;;
    esac >/dev/null 2>&1 </dev/null && ok "Antigravity：已接上 $n" || fail "Antigravity：$n 沒有接上"
  done
}

set_github_token() {
  # github MCP 需要 token。這裡只寫「開終端機時向 gh 拿」，不把 token 本身存進檔案
  local rc rcs=("$HOME/.bashrc"); [ -f "$HOME/.zshrc" ] && rcs+=("$HOME/.zshrc")
  if [ -n "${!TOKEN_VAR:-}" ] || grep -qs "$TOKEN_VAR" "${rcs[@]}"; then ok "github MCP 的 token 已經設好"; return; fi
  warn "github MCP 需要 token，這台還沒設定。"
  [ $YES -eq 1 ] && { info "再執行一次（不加 --yes）就可以設定。"; return; }
  info "可以直接用 GitHub CLI 的登入，每次開終端機時自動帶入。"
  info "在終端機執行的程式都讀得到，權限等同你的 GitHub 登入。"
  ask "輸入 Y 設定，其他鍵略過：" || { info "已略過，其他 MCP 不受影響。"; return; }
  for rc in "${rcs[@]}"; do
    printf '\n# AISetup：github MCP 的 token，取自 GitHub CLI 的登入\ncommand -v gh >/dev/null 2>&1 && export %s="$(gh auth token 2>/dev/null)"\n' "$TOKEN_VAR" >>"$rc"
  done
  ok "已設定，重新開啟終端機後生效"
}

mcp() {
  [ $SKIP_MCP -eq 1 ] && return
  step "接上 MCP"
  have npx || warn "找不到 Node.js，playwright 和 Antigravity 的 github 會無法啟動，請先執行 bash 安裝開發環境.sh"
  add_claude_mcp; add_codex_mcp; add_agy_mcp; set_github_token
}

# ================================================================ 開始
printf '\e[35m============================================================\n  新電腦同步（Claude 設定，Linux）\n============================================================\e[0m\n'
info "設定資料夾：$CONFIG_DIR"

have git || stop "找不到 Git，請先執行 bash 安裝開發環境.sh"
ORIGIN=''; HAS_HEAD=0; IS_REPO=0
if [ -e "$CONFIG_DIR/.git" ]; then
  IS_REPO=1
  g rev-parse --git-dir >/dev/null 2>&1 || stop "設定資料夾的 Git 狀態異常"
  g rev-parse --verify -q HEAD >/dev/null 2>&1 && HAS_HEAD=1
  ORIGIN="$(g config --get remote.origin.url)"
  [ "$HAS_HEAD" -eq 0 ] || [ -n "$ORIGIN" ] || stop "現有設定庫缺少 origin，已停止"
  [ -n "$REPO_URL" ] || REPO_URL="$ORIGIN"
  [ -n "$GIT_NAME" ] || GIT_NAME="$(g config --local user.name)"
  [ -n "$GIT_EMAIL" ] || GIT_EMAIL="$(g config --local user.email)"
fi
[ -n "$REPO_URL" ] || prompt REPO_URL "自己的私人設定庫網址（請勿包含帳密或 token）" AISETUP_REPO_URL
IS_GITHUB=0
if [[ "$REPO_URL" =~ ^https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$ ]]; then
  IS_GITHUB=1
elif [[ "$REPO_URL" =~ ^git@github\.com:[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/?$ ]]; then
  :
elif [[ "$REPO_URL" != /* || ! -d "$REPO_URL" ]]; then
  stop "請輸入 GitHub HTTPS、SSH 網址或本機設定庫的絕對路徑"
fi
if [ -n "$ORIGIN" ]; then
  [ "$(norm "$ORIGIN")" = "$(norm "$REPO_URL")" ] || stop "現有 origin 與輸入的設定庫不同，已停止"
fi
if [ "$HAS_HEAD" -eq 1 ]; then
  [ "$(g symbolic-ref -q --short HEAD)" = main ] && [ ! -d "$CONFIG_DIR/.git/rebase-merge" ] && [ ! -d "$CONFIG_DIR/.git/rebase-apply" ] && [ ! -e "$CONFIG_DIR/.git/MERGE_HEAD" ] || stop "請先完成合併或 rebase 並切換至 main"
fi
[ -n "$GIT_NAME" ] || prompt GIT_NAME "Git 提交名稱" AISETUP_GIT_NAME
[ -n "$GIT_EMAIL" ] || prompt GIT_EMAIL "Git 提交電子郵件（可用 GitHub noreply）" AISETUP_GIT_EMAIL
[[ "$GIT_NAME" =~ [^[:space:]] && "$GIT_NAME" != *[\<\>]* && "$GIT_NAME" != *[[:cntrl:]]* && "$GIT_EMAIL" =~ ^[^@\<\>[:space:]]+@[^@\<\>[:space:]]+$ ]] || stop "Git 名稱或電子郵件格式錯誤"
info "設定來源：$REPO_URL"
if [ "$IS_GITHUB" -eq 1 ]; then
  have gh || stop "找不到 GitHub CLI，請先執行 bash 安裝開發環境.sh"
  if ! gh auth status --hostname github.com >/dev/null 2>&1; then
    [ "$YES" -eq 0 ] && gh auth login --hostname github.com --git-protocol https --web || stop "請先執行 gh auth login"
  fi
  gh auth setup-git --hostname github.com || stop "無法設定 GitHub 登入"
fi
if [ "$HAS_HEAD" -eq 0 ]; then
  git ls-remote --exit-code "$REPO_URL" refs/heads/main >/dev/null || stop "讀不到設定庫的 main，請確認網址、登入和權限"
  mkdir -p "$CONFIG_DIR" || stop "無法建立設定資料夾"
  [ "$IS_REPO" -eq 1 ] || g init -q -b main || stop "git init 失敗"
  [ -n "$ORIGIN" ] || g remote add origin "$REPO_URL" || stop "無法設定遠端"
fi
[ "$(g remote get-url --push --all origin)" = "${ORIGIN:-$REPO_URL}" ] || stop "上傳與下載的網址不同，已停止"
g fetch -q origin refs/heads/main:refs/remotes/origin/main || stop "下載設定失敗"
tree="$(g ls-tree -r --name-only origin/main)" || stop "無法讀取遠端檔案清單"
if grep -qixF '.credentials.json' <<<"$tree"; then stop "遠端追蹤了 .credentials.json，已停止"; fi
grep -qxF '.gitignore' <<<"$tree" || stop "請在設定庫加入 .gitignore 並排除 .credentials.json。"
g config --local -- user.name "$GIT_NAME" && g config --local -- user.email "$GIT_EMAIL" || stop "無法寫入 Git 身分"

if [ "$HAS_HEAD" -eq 1 ]; then
  step "同步設定"
  credential_safe || exit 1
  # 只提交已追蹤或使用者明確暫存的變更，不要把歷史紀錄等新檔案一起上傳。
  g add -u || stop "無法暫存修改"
  if ! g diff --cached --quiet; then g commit -q -m "Update Claude settings" || stop "git commit 失敗"; fi
  g rebase -q origin/main || stop "合併衝突，請處理 rebase。沒有上傳任何檔案。"
  credential_safe || exit 1
  set_retention
  if ! g diff --quiet -- settings.json; then
    g commit -q -m "Keep chat history for 3650 days" -- settings.json || stop "git commit 失敗"
  fi
  if [ "$(g rev-parse HEAD)" != "$(g rev-parse origin/main)" ]; then
    history="$(g log -1 --format=%H origin/main..HEAD -- .credentials.json)" || stop "無法檢查提交紀錄"
    [ -z "$history" ] || stop "待上傳的提交包含憑證，已停止"
    g push -q origin HEAD:main || stop "上傳失敗"
  fi
  ok "同步完成"
  check; mcp
  exit 0
fi

step "第一次設定，備份會被覆蓋的檔案"
if [ "$YES" -eq 0 ] && pgrep -x claude >/dev/null 2>&1; then
  ask "Claude 正在執行。關閉後輸入 Y 繼續：" || stop "已取消"
fi

# 比對：本機已有、而且內容和 repo 不同的檔案才會被覆蓋
OVERWRITE=()
while IFS= read -r -d '' line; do
  meta="${line%%$'\t'*}"; rel="${line#*$'\t'}"
  read -r mode type sha <<<"$meta"
  [[ "$type" == blob && "$mode" == 100* ]] || stop "設定庫中有符號連結、子模組或無法處理的路徑。"
  part="$rel"
  while :; do
    f="$CONFIG_DIR/$part"
    if [ -L "$f" ] || { [ "$part" = "$rel" ] && [ -d "$f" ]; } || { [ "$part" != "$rel" ] && [ -f "$f" ]; }; then
      stop "有檔案或目錄會阻擋設定檔，請先移開再重試: $part"
    fi
    [[ "$part" == */* ]] || break
    part="${part%/*}"
  done
  [ -f "$CONFIG_DIR/$rel" ] || continue
  [ "$(g hash-object --path="$rel" -- "$CONFIG_DIR/$rel")" = "$sha" ] || OVERWRITE+=("$rel")
done < <(g ls-tree -r -z origin/main)
if [ ${#OVERWRITE[@]} -eq 0 ]; then ok "沒有檔案會被覆蓋，不需要備份"
else
  warn "這台有 ${#OVERWRITE[@]} 個檔案會被 repo 的版本覆蓋："; printf '         %s\n' "${OVERWRITE[@]}"
  if [ $YES -eq 0 ]; then ask "會先備份再覆蓋。輸入 Y 繼續，其他鍵取消：" || { info "已取消，沒有覆蓋任何檔案。"; exit 1; }; fi
  BACKUP="${CONFIG_DIR%/}-backup-$(date +%Y%m%d-%H%M%S)"
  for f in "${OVERWRITE[@]}"; do
    mkdir -p "$(dirname "$BACKUP/$f")" && cp -p "$CONFIG_DIR/$f" "$BACKUP/$f" || { fail "備份失敗，已停止，沒有覆蓋任何檔案。"; exit 1; }
  done
  ok "已備份到：$BACKUP"
fi

step "套用設定"
g checkout -q -f -B main --track origin/main || { fail "拉設定失敗，請看上面的訊息。"; exit 1; }
ok "設定已套用"
credential_safe || exit 1
set_retention
check; mcp
info "完成。請開啟 Claude Code 檢查設定，並在 /mcp 完成需要的登入。"
exit 0
