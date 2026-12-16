#!/usr/bin/env bash
# Palworld 伺服器管理工具（在 Google Cloud Shell 執行）
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./palctl.sh <指令> [參數]

狀態
  status                 VM、伺服器、線上人數、效能
  settings               伺服器「實際在用」的遊戲設定
  players                線上玩家列表
  logs [行數]            伺服器 log（預設 50 行）
  password               顯示伺服器密碼與管理員密碼

遊戲操作
  announce "訊息"        對所有玩家廣播
  save                   立即存檔
  restart                存檔後重開遊戲伺服器（約 1 分鐘）
  apply                  套用 game.env / config.env 的修改（存檔後重建）

VM（省額度用）
  start                  開機
  stop                   存檔後關機（關機後只收硬碟與固定 IP 的費用）

備份與搬家
  backups                列出 Cloud Storage 上的備份
  backup-now             立即備份到 Cloud Storage
  export-save            下載最新備份到 Cloud Shell（再用「下載」存到電腦）
  import-save <檔案>     用備份檔還原存檔（本機 .tar.gz 或 gs:// 路徑）
EOF
}

api() { vm_ssh "sudo palapi $*"; }
pretty() { python3 -m json.tool --no-ensure-ascii 2>/dev/null || cat; }

cmd="${1:-}"; shift || true
[ -z "$cmd" ] && { usage; exit 0; }
[ "$cmd" = "help" ] || [ "$cmd" = "-h" ] && { usage; exit 0; }

load_config
resolve_project

case "$cmd" in
  status)
    s="$(vm_status)"
    echo "專案      : $PROJECT"
    echo "VM        : $VM_NAME ($ZONE) → $s"
    echo "連線位址  : $(vm_ip):8211"
    [ "$s" = "RUNNING" ] || exit 0
    vm_ssh 'sudo bash -s' <<'REMOTE'
echo "Container : $(docker ps -a -f name='^palworld$' --format '{{.Status}}' || echo 不存在)"
if info="$(palapi GET /v1/api/info 2>/dev/null)"; then
  echo "伺服器    : 回應正常 $(echo "$info" | grep -oE '"version": *"[^"]+"' | cut -d'"' -f4)"
  m="$(palapi GET /v1/api/metrics 2>/dev/null || true)"
  echo "線上人數  : $(echo "$m" | grep -oE '"currentplayernum": *[0-9]+' | grep -oE '[0-9]+$')/$(echo "$m" | grep -oE '"maxplayernum": *[0-9]+' | grep -oE '[0-9]+$')"
  echo "伺服器 FPS: $(echo "$m" | grep -oE '"serverfps": *[0-9]+' | grep -oE '[0-9]+$')　遊戲天數: $(echo "$m" | grep -oE '"days": *[0-9]+' | grep -oE '[0-9]+$')"
else
  echo "伺服器    : 尚未回應（剛開機或還在下載遊戲，稍等幾分鐘）"
fi
echo "記憶體    : $(free -h | awk '/Mem:/{print $3" / "$2}')"
echo "CPU 負載  : $(cut -d' ' -f1-3 /proc/loadavg)（$(nproc) 核）"
echo "硬碟      : $(df -h / | awk 'NR==2{print $3" / "$2" ("$5")"}')"
echo "最後備份  : $(tail -n1 /var/log/palworld-backup.log 2>/dev/null || echo 還沒有)"
REMOTE
    ;;

  settings)
    require_running
    api GET /v1/api/settings | python3 -c '
import json,sys
d=json.load(sys.stdin)
keys=["Difficulty","ExpRate","PalCaptureRate","PalEggDefaultHatchingTime","PalDamageRateAttack","PalDamageRateDefense",
"PlayerDamageRateAttack","PlayerDamageRateDefense","DeathPenalty","BaseCampWorkerMaxNum","bEnableInvaderEnemy",
"CollectionDropRate","EnemyDropItemRate","WorkSpeedRate","DropItemMaxNum","DropItemAliveMaxHours","ServerPlayerMaxNum","ServerName"]
for k in keys:
    if k in d:
        v=d[k]; v=round(v,4) if isinstance(v,float) else v
        print(f"{k:28} {v}")
print("\n（完整清單：./palctl.sh settings-all）")' ;;

  settings-all) require_running; api GET /v1/api/settings | pretty ;;

  players)
    require_running
    api GET /v1/api/players | python3 -c '
import json,sys
p=json.load(sys.stdin).get("players",[])
print(f"線上 {len(p)} 人")
for x in p: print("  {}  Lv{}  ping {}ms".format(x.get("name"), x.get("level"), round(x.get("ping", 0))))' ;;

  logs)
    require_running
    n="${1:-50}"
    vm_ssh "sudo docker logs --tail $n palworld 2>&1 | grep -vE '^[<>*{]|sentry|^content-|^x-|^accept:|HTTP/|REST accessed endpoint /v1/api/(players|metrics|info)'" ;;

  password)
    [ -f "$SECRETS_FILE" ] || die "找不到 $SECRETS_FILE（還沒部署過？）"
    cat "$SECRETS_FILE" ;;

  announce)
    require_running
    [ -n "${1:-}" ] || die '用法: ./palctl.sh announce "訊息"'
    b64="$(python3 -c 'import json,sys,base64;print(base64.b64encode(json.dumps({"message":sys.argv[1]},ensure_ascii=False).encode()).decode())' "$1")"
    api POST /v1/api/announce "b64:$b64" >/dev/null && c_ok "已廣播：$1" ;;

  save)
    require_running
    api POST /v1/api/save >/dev/null && c_ok "已存檔" ;;

  restart)
    require_running
    c_info "存檔並重開遊戲伺服器"
    vm_ssh "sudo palapi POST /v1/api/save >/dev/null 2>&1; sleep 5; sudo docker restart -t 60 palworld >/dev/null"
    c_ok "已重開，約 1 分鐘後可連線" ;;

  apply)
    c_info "推送 game.env / 開機腳本到 VM"
    [ -f "$SECRETS_FILE" ] || die "找不到 $SECRETS_FILE，請先跑 ./deploy.sh"
    push_metadata
    if [ "$(vm_status)" = "RUNNING" ]; then
      vm_ssh "sudo google_metadata_script_runner startup 2>&1 | grep -E 'container|設定|startup-script exit' || true"
      c_ok "已套用，約 1 分鐘後用 ./palctl.sh settings 確認"
    else
      c_warn "VM 沒開機，新設定會在下次 ./palctl.sh start 時套用"
    fi ;;

  start)
    gcloud compute instances start "$VM_NAME" --zone "$ZONE" --quiet
    c_ok "VM 開機中，約 1~2 分鐘後可連線：$(vm_ip):8211" ;;

  stop)
    if [ "$(vm_status)" = "RUNNING" ]; then
      c_info "存檔並備份"
      vm_ssh "sudo palapi POST /v1/api/save >/dev/null 2>&1; sleep 5; sudo docker stop -t 60 palworld >/dev/null; sudo /usr/local/bin/palworld-backup" || true
    fi
    gcloud compute instances stop "$VM_NAME" --zone "$ZONE" --quiet
    c_ok "VM 已關機" ;;

  backups)
    gcloud storage ls -l "gs://$BUCKET/backups/" 2>/dev/null | sort -k2 | tail -n 30 || c_warn "還沒有備份" ;;

  backup-now)
    require_running
    vm_ssh "sudo palapi POST /v1/api/save >/dev/null 2>&1; sleep 5; sudo /usr/local/bin/palworld-backup" ;;

  export-save)
    latest="$(gcloud storage ls "gs://$BUCKET/backups/" 2>/dev/null | sort | tail -n1)"
    [ -n "$latest" ] || die "bucket 裡沒有備份，先跑 ./palctl.sh backup-now"
    mkdir -p "$HOME/palworld-export"
    gcloud storage cp "$latest" "$HOME/palworld-export/" --quiet
    f="$HOME/palworld-export/$(basename "$latest")"
    c_ok "已下載到 Cloud Shell：$f"
    echo "存到自己電腦：Cloud Shell 右上角「⋮」→「下載」，輸入上面的路徑"
    echo "（或執行：cloudshell download $f）" ;;

  import-save)
    require_running
    src="${1:-}"; [ -n "$src" ] || die "用法: ./palctl.sh import-save <備份.tar.gz 或 gs://路徑>"
    if [[ "$src" != gs://* ]]; then
      [ -f "$src" ] || die "找不到檔案 $src"
      grep -q 'SaveGames/' < <(tar -tzf "$src") || die "$src 裡沒有 SaveGames 資料夾，不是這個工具的備份格式"
      gcloud storage cp "$src" "gs://$BUCKET/imports/$(basename "$src")" --quiet
      src="gs://$BUCKET/imports/$(basename "$src")"
    fi
    c_warn "即將用 $src 覆蓋目前的世界（目前存檔會先在 VM 上另存一份）"
    read -r -p "確定要還原嗎？輸入 yes 繼續: " ans
    [ "$ans" = "yes" ] || die "已取消"
    vm_ssh "sudo palworld-restore '$src'" ;;

  *) usage; exit 1 ;;
esac
