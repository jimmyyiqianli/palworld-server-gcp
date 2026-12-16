#!/bin/bash
# VM 開機腳本：每次開機（或 palctl.sh apply）都會執行
# - 從 metadata 取得遊戲設定、密碼、備份 bucket
# - 安裝 Docker、管理工具 palapi、每小時備份
# - 設定有變才重建 container（重建前先存檔）
set -euo pipefail

MD="http://metadata.google.internal/computeMetadata/v1/instance/attributes"
md() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/$1"; }

mkdir -p /etc/palworld /palworld
md palworld-env > /etc/palworld/game.env
umask 077
md palworld-secrets > /etc/palworld/secrets.env
umask 022
BUCKET="$(md palworld-bucket)"
IMAGE="$(md palworld-image || echo thijsvanloef/palworld-server-docker:latest)"
echo "BUCKET=${BUCKET}" > /etc/palworld/bucket.env

# ---- Docker ----
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi

# ---- palapi：呼叫伺服器 REST API（只在 VM 內部 127.0.0.1） ----
cat > /usr/local/bin/palapi <<'EOF'
#!/bin/bash
# 用法: sudo palapi GET|POST <path> [json | b64:<base64 json>]
set -e
source /etc/palworld/secrets.env
M="$1"; P="$2"; D="${3:-}"
[[ "$D" == b64:* ]] && D="$(echo "${D#b64:}" | base64 -d)"
URL="http://127.0.0.1:8212${P}"
if [ "$M" = GET ]; then
  curl -fsS -u "admin:${ADMIN_PASSWORD}" "$URL"
elif [ -n "$D" ]; then
  curl -fsS -u "admin:${ADMIN_PASSWORD}" -X POST -H 'Content-Type: application/json' --data-binary "$D" "$URL"
else
  curl -fsS -u "admin:${ADMIN_PASSWORD}" -X POST --data-binary @/dev/null "$URL"
fi
EOF
chmod 755 /usr/local/bin/palapi

# ---- 每小時備份到 Cloud Storage ----
cat > /usr/local/bin/palworld-backup <<'EOF'
#!/bin/bash
export PATH="$PATH:/snap/bin:/usr/local/bin"
source /etc/palworld/bucket.env
SAVE=/palworld/Pal/Saved
[ -d "$SAVE/SaveGames" ] || exit 0
TS="$(date +%Y%m%d_%H%M)"
F="/tmp/palworld_${TS}.tar.gz"
tar -czf "$F" -C "$SAVE" SaveGames Config \
  && gcloud storage cp "$F" "gs://${BUCKET}/backups/" --quiet \
  && echo "$(date -Is) backup ok: palworld_${TS}.tar.gz"
rm -f "$F"
EOF
chmod 755 /usr/local/bin/palworld-backup
rm -f /usr/local/bin/palworld-gcs-backup
echo "0 * * * * root /usr/local/bin/palworld-backup >> /var/log/palworld-backup.log 2>&1" > /etc/cron.d/palworld-backup

# ---- 從備份還原（palctl.sh import-save 會呼叫） ----
cat > /usr/local/bin/palworld-restore <<'EOF'
#!/bin/bash
# 用法: sudo palworld-restore gs://bucket/path/xxx.tar.gz
set -euo pipefail
export PATH="$PATH:/snap/bin:/usr/local/bin"
SRC="$1"; SAVE=/palworld/Pal/Saved
gcloud storage cp "$SRC" /tmp/restore.tar.gz --quiet
grep -q 'SaveGames/' < <(tar -tzf /tmp/restore.tar.gz) || { echo "這個檔案裡沒有 SaveGames，取消"; exit 1; }
palapi POST /v1/api/save >/dev/null 2>&1 || true
sleep 5
docker stop -t 60 palworld >/dev/null 2>&1 || true
if [ -d "$SAVE/SaveGames" ]; then
  KEEP="/palworld/pre-restore_$(date +%Y%m%d_%H%M%S).tar.gz"
  tar -czf "$KEEP" -C "$SAVE" SaveGames Config 2>/dev/null || true
  echo "還原前的存檔已備份到 VM 的 $KEEP"
fi
rm -rf "$SAVE/SaveGames"
mkdir -p "$SAVE"
tar -xzf /tmp/restore.tar.gz -C "$SAVE"
chown -R 1000:1000 /palworld
rm -f /tmp/restore.tar.gz
docker start palworld >/dev/null
echo "還原完成，伺服器重新啟動中（約 1 分鐘）"
EOF
chmod 755 /usr/local/bin/palworld-restore

# ---- Container：設定或 image 有變才重建 ----
HASH="$(cat /etc/palworld/game.env /etc/palworld/secrets.env <(echo "$IMAGE") | sha256sum | cut -c1-16)"
CUR="$(docker inspect -f '{{ index .Config.Labels "palworld.cfg" }}' palworld 2>/dev/null || true)"

if [ "$CUR" != "$HASH" ]; then
  if [ -n "$(docker ps -q -f name='^palworld$')" ]; then
    echo "設定有變更：先存檔再重建 container"
    /usr/local/bin/palapi POST /v1/api/save >/dev/null 2>&1 || true
    sleep 5
    docker stop -t 60 palworld >/dev/null || true
  fi
  docker rm palworld >/dev/null 2>&1 || true
  docker pull "$IMAGE"
  docker run -d --name palworld --restart unless-stopped \
    --label "palworld.cfg=${HASH}" \
    -p 8211:8211/udp -p 127.0.0.1:8212:8212/tcp \
    -v /palworld:/palworld \
    --env-file /etc/palworld/game.env \
    --env-file /etc/palworld/secrets.env \
    -e PUID=1000 -e PGID=1000 -e PORT=8211 \
    -e REST_API_ENABLED=true -e REST_API_PORT=8212 \
    "$IMAGE"
  echo "container 已用新設定啟動"
else
  docker start palworld >/dev/null 2>&1 || true
  echo "設定沒有變更，container 照常執行"
fi
