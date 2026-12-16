#!/usr/bin/env bash
# Palworld 專用伺服器一鍵部署（在 Google Cloud Shell 執行）
#
#   第一次：建立 VM、固定 IP、防火牆、備份 bucket，啟動伺服器
#   之後再跑：更新設定（等同 ./palctl.sh apply），存檔保留
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
parse_yes_flag "$@"

load_config
resolve_project
c_info "專案：$PROJECT　區域：$ZONE　VM：$VM_NAME ($MACHINE_TYPE)"

if vm_exists; then
  echo "VM 已存在：會更新設定；設定有變時遊戲伺服器會「存檔後重開」約 1~2 分鐘，線上玩家會斷線。"
  confirm "繼續更新？"
else
  echo "即將在專案 $PROJECT 建立以下「會產生費用」的資源："
  echo "  - VM $VM_NAME（$MACHINE_TYPE）：開機中約 US\$0.16/小時，24 小時約 US\$4/天（e2-standard-4 參考價）"
  echo "  - ${DISK_SIZE_GB}GB 硬碟、固定 IP、備份 bucket：每月約 US\$5~8"
  echo "  不玩時可 ./palctl.sh stop 關機省錢；不要了用 ./palctl.sh destroy 全部刪除"
  [ "${BUDGET_MONTHLY:-auto}" != "off" ] && echo "  會一併建立每月預算 email 警示（免費，不會自動停機）"
  echo
  echo "新世界會用以下 game.env 設定建立（要改請先 Ctrl+C，編輯 game.env 後再跑一次）："
  show_game_settings
  echo
  confirm "設定與費用都確認了，開始建立？"
fi

# ---------- 0. 帳單檢查 ----------
c_info "檢查帳單"
gcloud services enable cloudbilling.googleapis.com --quiet >/dev/null 2>&1 || true
BILLING="$(gcloud billing projects describe "$PROJECT" --format='value(billingEnabled)' 2>/dev/null || echo unknown)"
case "$BILLING" in
  True|true) c_ok "專案已綁定帳單帳戶" ;;
  False|false) die "這個專案沒有綁定帳單帳戶。請到主控台「帳單」開通免費試用或綁卡後再跑一次" ;;
  *) c_warn "無法確認帳單狀態，繼續執行（若後面出現 billing 錯誤，請先綁定帳單）" ;;
esac

# ---------- 1. API ----------
c_info "啟用需要的 API（第一次約 1 分鐘）"
gcloud services enable compute.googleapis.com storage.googleapis.com iam.googleapis.com \
  logging.googleapis.com iap.googleapis.com --quiet >/dev/null

# ---------- 2. 網路 ----------
if ! gcloud compute networks describe default >/dev/null 2>&1; then
  c_info "建立 default 網路"
  gcloud compute networks create default --subnet-mode=auto --quiet >/dev/null
fi

c_info "固定 IP"
gcloud compute addresses describe palworld-ip --region "$REGION" >/dev/null 2>&1 || \
  gcloud compute addresses create palworld-ip --region "$REGION" --quiet >/dev/null
IP="$(vm_ip)"

c_info "防火牆：UDP 8211 對外（遊戲）、SSH 只開給 Google IAP"
gcloud compute firewall-rules describe palworld-game >/dev/null 2>&1 || \
  gcloud compute firewall-rules create palworld-game --network default --direction INGRESS \
    --allow udp:8211 --target-tags palworld --source-ranges 0.0.0.0/0 --quiet >/dev/null
gcloud compute firewall-rules describe palworld-ssh-iap >/dev/null 2>&1 || \
  gcloud compute firewall-rules create palworld-ssh-iap --network default --direction INGRESS \
    --allow tcp:22 --target-tags palworld --source-ranges 35.235.240.0/20 --quiet >/dev/null

# ---------- 3. 備份 bucket ----------
c_info "備份 bucket：gs://$BUCKET（保留 ${BACKUP_RETENTION_DAYS} 天）"
gcloud storage buckets describe "gs://$BUCKET" >/dev/null 2>&1 || \
  gcloud storage buckets create "gs://$BUCKET" --location "$REGION" --uniform-bucket-level-access --quiet >/dev/null
LIFECYCLE="$(mktemp)"
printf '{"rule":[{"action":{"type":"Delete"},"condition":{"age":%d}}]}' "$BACKUP_RETENTION_DAYS" > "$LIFECYCLE"
gcloud storage buckets update "gs://$BUCKET" --lifecycle-file="$LIFECYCLE" --quiet >/dev/null
rm -f "$LIFECYCLE"

# ---------- 4. VM 專用 service account（最小權限） ----------
c_info "VM service account（只能寫備份 bucket 與日誌）"
if ! gcloud iam service-accounts describe "$SA" >/dev/null 2>&1; then
  gcloud iam service-accounts create "$SA_NAME" --display-name "Palworld VM" --quiet >/dev/null
  sleep 15
fi
gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" \
  --member "serviceAccount:$SA" --role roles/storage.objectAdmin --quiet >/dev/null
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member "serviceAccount:$SA" --role roles/logging.logWriter --condition=None --quiet >/dev/null

# ---------- 4b. 預算警示（免費，只寄 email，不會停機） ----------
if [ "${BUDGET_MONTHLY:-auto}" != "off" ]; then
  c_info "預算警示"
  BA="$(gcloud billing projects describe "$PROJECT" --format='value(billingAccountName)' 2>/dev/null | sed 's#^billingAccounts/##' || true)"
  if [ -z "$BA" ]; then
    c_warn "讀不到帳單帳戶，略過預算警示"
  else
    gcloud services enable billingbudgets.googleapis.com --quiet >/dev/null 2>&1 || true
    CUR="$(gcloud billing accounts describe "$BA" --format='value(currencyCode)' 2>/dev/null || true)"
    AMT="${BUDGET_MONTHLY:-auto}"
    if [ "$AMT" = "auto" ]; then
      case "$CUR" in TWD) AMT=1000 ;; USD) AMT=30 ;; *) AMT="" ;; esac
    fi
    BNAME="palworld-${PROJECT}"; BNAME="${BNAME:0:60}"
    if grep -qxF "$BNAME" < <(gcloud billing budgets list --billing-account="$BA" --format='value(displayName)' 2>/dev/null); then
      c_ok "預算警示已存在（$BNAME），要改金額請到主控台「帳單 → 預算與快訊」"
    elif [ -z "$AMT" ]; then
      c_warn "帳單幣別是 ${CUR:-未知}，無法自動決定金額；請在 config.env 填 BUDGET_MONTHLY 後再跑一次"
    elif gcloud billing budgets create --billing-account="$BA" --display-name="$BNAME" \
          --budget-amount="$AMT" --calendar-period=month --filter-projects="projects/$PROJECT" \
          --credit-types-treatment=exclude-all-credits \
          --threshold-rule=percent=0.5 --threshold-rule=percent=0.9 --threshold-rule=percent=1.0 \
          --threshold-rule=percent=1.0,basis=forecasted-spend --quiet >/dev/null; then
      c_ok "已建立每月預算警示：${AMT} ${CUR}（50%、90%、100%、預測超支時寄 email）"
    else
      c_warn "預算警示建立失敗（可能沒有帳單帳戶權限），不影響伺服器部署；可到主控台「帳單 → 預算與快訊」手動建立"
    fi
  fi
fi

# ---------- 5. 密碼 ----------
mkdir -p "$SECRETS_DIR"; chmod 700 "$SECRETS_DIR"
if [ ! -f "$SECRETS_FILE" ] && [ -f "$HOME/palworld/secrets.env" ]; then
  c_info "沿用舊版腳本產生的密碼（~/palworld/secrets.env）"
  cp "$HOME/palworld/secrets.env" "$SECRETS_FILE"
fi
if [ ! -f "$SECRETS_FILE" ]; then
  {
    echo "SERVER_PASSWORD=${SERVER_PASSWORD:-$(openssl rand -hex 4)}"
    echo "ADMIN_PASSWORD=${ADMIN_PASSWORD:-$(openssl rand -hex 12)}"
  } > "$SECRETS_FILE"
fi
# config.env 有填密碼就以 config 為準
[ -n "${SERVER_PASSWORD:-}" ] && sed -i "s|^SERVER_PASSWORD=.*|SERVER_PASSWORD=${SERVER_PASSWORD}|" "$SECRETS_FILE"
[ -n "${ADMIN_PASSWORD:-}" ]  && sed -i "s|^ADMIN_PASSWORD=.*|ADMIN_PASSWORD=${ADMIN_PASSWORD}|" "$SECRETS_FILE"
chmod 600 "$SECRETS_FILE"

# ---------- 6. VM ----------
if vm_exists; then
  c_info "VM 已存在：更新設定"
  push_metadata
  if [ "$(vm_status)" = "RUNNING" ]; then
    vm_ssh "sudo google_metadata_script_runner startup 2>&1 | grep -E 'container|設定|startup-script exit' || true"
  else
    c_warn "VM 目前沒有開機，新設定會在下次 ./palctl.sh start 時套用"
  fi
else
  c_info "建立 VM（Ubuntu 24.04, ${DISK_SIZE_GB}GB）"
  gcloud compute instances create "$VM_NAME" --zone "$ZONE" \
    --machine-type "$MACHINE_TYPE" \
    --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud \
    --boot-disk-size "${DISK_SIZE_GB}GB" --boot-disk-type pd-balanced \
    --address "$IP" --tags palworld \
    --service-account "$SA" --scopes cloud-platform \
    --metadata-from-file "startup-script=$REPO_DIR/vm/startup.sh,palworld-env=$REPO_DIR/game.env,palworld-secrets=$SECRETS_FILE" \
    --metadata "palworld-bucket=$BUCKET,palworld-image=$IMAGE" --quiet >/dev/null
  FIRST=1
fi

# shellcheck source=/dev/null
source "$SECRETS_FILE"
echo
c_ok "部署完成"
echo "  連線位址  : ${IP}:8211"
echo "  伺服器密碼: ${SERVER_PASSWORD}"
echo "  管理員密碼: ./palctl.sh password 查看"
echo
if [ "${FIRST:-0}" = 1 ]; then
  echo "  第一次開機要安裝 Docker 並下載遊戲，約 5~10 分鐘後才連得上"
  echo "  用 ./palctl.sh status 確認，看到「伺服器回應正常」就能進遊戲"
else
  echo "  約 1 分鐘後用 ./palctl.sh settings 確認新設定"
fi
