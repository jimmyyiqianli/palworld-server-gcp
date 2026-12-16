# shellcheck shell=bash
# deploy.sh 與 palctl.sh 共用的函式

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# gcloud 只輸出錯誤，進度由腳本自己的訊息顯示（輸出精簡，AI 讀起來也省 token）
export CLOUDSDK_CORE_VERBOSITY=error

c_info() { printf '\033[36m>> %s\033[0m\n' "$*"; }
c_ok()   { printf '\033[32m✔ %s\033[0m\n' "$*"; }
c_warn() { printf '\033[33m! %s\033[0m\n' "$*" >&2; }
c_err()  { printf '\033[31m✘ %s\033[0m\n' "$*" >&2; }
die()    { c_err "$*"; exit 1; }

load_config() {
  [ -f "$REPO_DIR/config.env" ] || die "找不到 config.env"
  [ -f "$REPO_DIR/game.env" ]   || die "找不到 game.env"
  # shellcheck source=/dev/null
  source "$REPO_DIR/config.env"
  if grep -nE '^[A-Z_]+=".*"$|^[A-Z_]+='"'"'.*'"'"'$' "$REPO_DIR/game.env" >/dev/null; then
    c_warn "game.env 裡有值加了引號，引號會被當成值的一部分，建議拿掉："
    grep -nE '^[A-Z_]+=".*"$|^[A-Z_]+='"'"'.*'"'"'$' "$REPO_DIR/game.env" >&2
  fi
}

resolve_project() {
  local p="${PROJECT_ID:-}"
  [ -z "$p" ] && p="$(gcloud config get-value project 2>/dev/null || true)"
  if [ -z "$p" ]; then
    local list n
    list="$(gcloud projects list --format='value(projectId)' 2>/dev/null || true)"
    n="$(printf '%s\n' "$list" | grep -c . || true)"
    if [ "$n" = "1" ]; then
      p="$list"
    elif [ "$n" = "0" ]; then
      die "這個帳號底下沒有任何 GCP 專案，請先到主控台建立專案（或開通免費試用）"
    else
      c_err "帳號底下有多個專案，請在 config.env 填 PROJECT_ID，或先執行："
      echo "  gcloud config set project <專案ID>" >&2
      echo "可用的專案：" >&2; printf '  %s\n' $list >&2
      exit 1
    fi
  fi
  PROJECT="$p"
  gcloud config set project "$PROJECT" >/dev/null 2>&1
  BUCKET="${PROJECT}-palworld-backups"
  SA_NAME="palworld-vm"
  # shellcheck disable=SC2034
  SA="${SA_NAME}@${PROJECT}.iam.gserviceaccount.com"
  SECRETS_DIR="$HOME/.palworld"
  SECRETS_FILE="$SECRETS_DIR/${PROJECT}.secrets.env"
}

vm_exists() { gcloud compute instances describe "$VM_NAME" --zone "$ZONE" >/dev/null 2>&1; }
vm_status() { gcloud compute instances describe "$VM_NAME" --zone "$ZONE" --format='value(status)' 2>/dev/null || echo "NOT_FOUND"; }
vm_ip()     { gcloud compute addresses describe palworld-ip --region "$REGION" --format='value(address)' 2>/dev/null || true; }

# 在 VM 上執行指令（透過 IAP，不需要對外開 SSH）
vm_ssh() {
  gcloud compute ssh "$VM_NAME" --zone "$ZONE" --tunnel-through-iap --quiet --command "$1" 2> >(grep -vE 'NumPy|increase the performance|tcp_upload_bandwidth|^WARNING: *$|^$' >&2)
}

require_running() {
  local s; s="$(vm_status)"
  [ "$s" = "RUNNING" ] || die "VM 目前狀態是 $s，請先執行 ./palctl.sh start"
}

# 把設定、密碼、開機腳本推到 VM metadata
push_metadata() {
  gcloud compute instances add-metadata "$VM_NAME" --zone "$ZONE" \
    --metadata-from-file "startup-script=$REPO_DIR/vm/startup.sh,palworld-env=$REPO_DIR/game.env,palworld-secrets=$SECRETS_FILE" \
    --metadata "palworld-bucket=$BUCKET,palworld-image=$IMAGE" >/dev/null
}

# 需要使用者同意的動作。--yes 只能在「人類已經同意」後由 AI/自動化使用
confirm() {
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  [ -t 0 ] || die "這個動作需要使用者確認。請在互動式終端機執行；若是 AI 代理，先取得使用者同意後再加 --yes"
  local a; read -r -p "$1 [y/N]: " a
  [[ "$a" =~ ^[Yy]([Ee][Ss])?$ ]] || die "已取消"
}

# 不可逆的動作：一律要真人在終端機輸入，不接受 --yes 或管線輸入
require_human_tty() {
  [ -t 0 ] || die "這個動作無法復原，必須由使用者本人在終端機執行（不接受自動輸入）"
}

parse_yes_flag() {
  ASSUME_YES=0; ARGS=()
  local a
  for a in "$@"; do
    case "$a" in -y|--yes) ASSUME_YES=1 ;; *) ARGS+=("$a") ;; esac
  done
}

# 列出 game.env 目前的設定（略過註解與空行）
show_game_settings() {
  grep -vE '^\s*(#|$)' "$REPO_DIR/game.env" | sed 's/^/    /'
}
