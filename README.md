# palworld-server-gcp

在 Google Cloud 上一鍵架設《幻獸帕魯 Palworld》專用伺服器。
全程在瀏覽器的 **Cloud Shell** 完成，不用在自己電腦裝任何東西；換一個新的 GCP 帳號，也是 clone 下來再跑一次就好。

- 一個指令完成：VM、固定 IP、防火牆、每小時自動備份到 Cloud Storage
- 遊戲設定全部寫在 `game.env`，改完 `./palctl.sh apply` 就套用（會先存檔）
- `palctl.sh` 管理工具：查狀態、廣播、存檔、重開、開關機、匯出／匯入存檔（搬家用）
- 只對外開遊戲埠 UDP 8211；SSH 走 Google IAP，管理 API 只在 VM 內部

> 用 AI 助手（Claude、ChatGPT、Gemini、Copilot…）操作？請它先讀 [`AGENTS.md`](AGENTS.md)。

<details>
<summary>English quick start</summary>

One-command Palworld dedicated server on Google Cloud. In the GCP console, enable billing, open **Cloud Shell** (`>_` icon), then:

```bash
git clone https://github.com/jimmyyiqianli/palworld-server-gcp.git
cd palworld-server-gcp
./deploy.sh          # prints IP:8211 and server password
./palctl.sh status   # wait 5–10 min on first boot until the server responds
```

Edit `game.env` (no quotes) then `./palctl.sh apply` to change game settings. `./palctl.sh` lists all commands; `./palctl.sh destroy` removes all billable resources. Script output is in Traditional Chinese. AI assistants: read [`AGENTS.md`](AGENTS.md).
</details>

---

## 安全須知

- **官方來源只有** <https://github.com/jimmyyiqianli/palworld-server-gcp>。這個工具會用你 GCP 帳號的權限執行，請只從這裡取得；別人轉傳的修改版（fork）可能被加料。
- 腳本都是純文字，執行前可以先看過（主要是 `deploy.sh`、`vm/startup.sh`）。
- 想要固定在某個驗證過的版本：`git clone` 後執行 `git checkout <版本 tag 或 commit>`，不會自動跟著新修改走。
- 伺服器 image 預設固定在特定版本（見 `config.env` 的 `IMAGE`）；遊戲本體仍會在開機時自動更新。

## 快速開始

### 1. 準備 GCP 帳號
1. 用 Google 帳號登入 <https://console.cloud.google.com>
2. 開通免費試用（US$300、90 天）或綁定付款方式
   開通後會自動建立「My First Project」專案，直接用它就可以

### 2. 打開 Cloud Shell，部署
主控台右上角的 `>_` 圖示 → 開啟 Cloud Shell，執行：

```bash
git clone https://github.com/jimmyyiqianli/palworld-server-gcp.git
cd palworld-server-gcp
./deploy.sh
```

> 帳號底下有多個專案時，先執行 `gcloud config set project <專案ID>`，或在 `config.env` 填 `PROJECT_ID`。

第一次部署大約 3 分鐘，跑完會顯示**連線位址**與**伺服器密碼**。
VM 第一次開機要安裝 Docker、下載遊戲，**約 5~10 分鐘後**才連得上：

```bash
./palctl.sh status     # 看到「伺服器 : 回應正常」就可以進遊戲
```

### 3. 進遊戲
「加入多人遊戲」→ 輸入 `連線位址:8211` → 輸入伺服器密碼。

---

## 修改遊戲設定

編輯 `game.env`（Cloud Shell 可用 `nano game.env`，或右上角「開啟編輯器」），然後：

```bash
./palctl.sh apply      # 先存檔，再用新設定重建伺服器（約 1 分鐘）
./palctl.sh settings   # 確認伺服器「實際在用」的值
```

`game.env` 格式注意事項：
- 一行一個 `KEY=VALUE`，**值不要加引號**，有空白也直接寫（例：`SERVER_NAME=My Server`）
- 註解只能獨立一行，不能寫在值後面
- 可用的設定名稱見 [palworld-server-docker 的 Environment variables](https://github.com/thijsvanloef/palworld-server-docker)

基礎設施（機型、區域、硬碟、備份保留天數、密碼）在 `config.env`。
改機型／硬碟需重建 VM，建議用「搬家」流程處理。

---

## palctl.sh 指令

| 指令 | 說明 |
|---|---|
| `./palctl.sh status` | VM 狀態、伺服器是否回應、線上人數、FPS、記憶體、最後備份時間 |
| `./palctl.sh settings` | 伺服器實際在用的主要設定（`settings-all` 看全部） |
| `./palctl.sh players` | 線上玩家 |
| `./palctl.sh logs [行數]` | 伺服器 log |
| `./palctl.sh password` | 伺服器密碼／管理員密碼 |
| `./palctl.sh announce "訊息"` | 對所有玩家廣播 |
| `./palctl.sh save` | 立即存檔 |
| `./palctl.sh restart` | 存檔後重開遊戲伺服器 |
| `./palctl.sh apply` | 套用 `game.env` 的修改 |
| `./palctl.sh start` / `stop` | VM 開機／存檔＋備份後關機（省費用） |
| `./palctl.sh backups` | 列出 Cloud Storage 上的備份 |
| `./palctl.sh backup-now` | 立即備份 |
| `./palctl.sh export-save` | 下載最新備份到 Cloud Shell |
| `./palctl.sh import-save <檔案>` | 用備份還原世界 |
| `./palctl.sh destroy` | 刪除 VM、固定 IP、防火牆等所有收費資源（會先備份，備份 bucket 可選擇保留） |

會斷線或產生費用的動作（`deploy.sh`、`apply`、`restart`、`stop`）會先問 `y/N`；加 `--yes` 可略過（給自動化／AI 在你同意後使用）。
`destroy`、`import-save` 無法復原，一定要本人在終端機輸入確認，不接受自動輸入。

遊戲內管理員：聊天輸入 `/AdminPassword <管理員密碼>`。

---

## 搬家：把世界移到另一台伺服器

適用於換 GCP 專案、換帳號、換區域或機型等情況。

**原本的伺服器（Cloud Shell）**
```bash
cd palworld-server-gcp
./palctl.sh backup-now
./palctl.sh export-save
cloudshell download ~/palworld-export/palworld_XXXXXXXX_XXXX.tar.gz   # 存到自己電腦
```

**新的伺服器（Cloud Shell）**
```bash
git clone https://github.com/jimmyyiqianli/palworld-server-gcp.git
cd palworld-server-gcp
./deploy.sh
# 等 ./palctl.sh status 顯示「回應正常」後
# Cloud Shell 右上角「⋮」→「上傳」，選剛剛下載的 .tar.gz
./palctl.sh import-save ~/palworld_XXXXXXXX_XXXX.tar.gz
```

新伺服器的 IP 與伺服器密碼會不同，記得通知朋友。
（想沿用舊密碼：在 `config.env` 填 `SERVER_PASSWORD`）

> 只支援「專用伺服器 → 專用伺服器」的存檔搬移。單人／合作模式的世界搬到專用伺服器，角色資料需要另外轉換。

---

## 費用參考

asia-east1、e2-standard-4、8 人以內實測（2026/12）：

| 項目 | 約略費用 |
|---|---|
| VM（開機中） | 約 NT$5.1 / 小時 |
| 硬碟 50GB | 約 NT$5 / 天 |
| 玩家流量 | 每天幾元 |
| 24 小時開機 | 約 NT$130 / 天 |

部署時會自動建立**每月預算 email 警示**（`config.env` 的 `BUDGET_MONTHLY`；TWD 帳戶預設 1000、USD 帳戶預設 30），花到 50%／90%／100% 或預測會超支時寄信通知。只是通知、不會自動關機；功能本身免費。

沒人玩的時段用 `./palctl.sh stop` 關機，可以省下大部分 VM 費用（關機時只收硬碟與固定 IP）。
實際費用請以 GCP 主控台「帳單」頁為準。

---

## 架構

```
玩家 ──UDP 8211──▶ VM (Ubuntu 24.04, 固定 IP)
                    └─ Docker: thijsvanloef/palworld-server-docker
                         ├─ /palworld        世界存檔（VM 硬碟）
                         └─ REST API 8212    只綁 127.0.0.1（palapi 在 VM 內呼叫）
                    └─ cron 每小時 → gs://<專案>-palworld-backups/backups/
Cloud Shell ──IAP──▶ SSH（防火牆只開 Google IAP 網段）
```

- 遊戲設定（`game.env`）、密碼、開機腳本（`vm/startup.sh`）透過 VM metadata 傳遞；每次開機都會套用
- 設定沒變就不會重建 container；有變才「存檔 → 停止 → 用新設定重建」
- VM 使用專用 service account，只能寫備份 bucket 與日誌
- 密碼只存在 Cloud Shell 的 `~/.palworld/<專案ID>.secrets.env` 與 VM metadata，**不會進 git**

## 疑難排解

| 狀況 | 處理 |
|---|---|
| `./palctl.sh status` 一直「尚未回應」 | 第一次開機下載遊戲需要 5~10 分鐘；超過 15 分鐘看 `./palctl.sh logs` |
| 改了設定但遊戲裡沒變 | `./palctl.sh settings` 看實際值。若存檔資料夾有 `WorldOption.sav`（從單人世界搬來的存檔常見），它會蓋掉大部分設定，需刪除 |
| 已經在孵的蛋時間沒變 | 從孵蛋器拿出來再放回去 |
| 部署時出現 billing 錯誤 | 專案沒綁帳單，到主控台「帳單」開通試用或綁卡 |
| 有多個專案 | `gcloud config set project <專案ID>` 後再執行 |

## 給 AI 助手

- `AGENTS.md`：給 AI 看的精簡說明（任務對應指令、檔案用途、常見錯誤），多數 AI 程式工具會自動讀取
- `CLAUDE.md`、`GEMINI.md`：只有一行 `@AGENTS.md`，讓 Claude Code、Gemini CLI 也讀同一份

在網頁版 ChatGPT／Claude／Grok 對話時，可以直接貼這個連結請它先讀：
`https://raw.githubusercontent.com/jimmyyiqianli/palworld-server-gcp/main/AGENTS.md`

## 授權

[MIT License](LICENSE)：可自由使用、修改、散布，請保留版權聲明；本工具不提供任何保證，GCP 費用由使用者自行負擔。

## 致謝

伺服器 container 使用 [thijsvanloef/palworld-server-docker](https://github.com/thijsvanloef/palworld-server-docker)。
