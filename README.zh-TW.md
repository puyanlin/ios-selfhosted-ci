# ios-selfhosted-ci

把你桌上的 Mac 變成所有 iOS app 的 CI：**PR 自動編譯＋unit test、用手機把任意分支打包上 TestFlight、AI 自動 code review**，全部集中在一個 repo 管理。

這個專案負責**基礎設施**這一層：自架 runner、共用 workflow、鑰匙圈隔離、簽章（雲端或手動）。App Store Connect 相關的一切交給 [asc](https://asccli.sh)，行銷截圖交給 [app-store-screenshots](https://github.com/ParthJadhav/app-store-screenshots)。

| 層 | 工具 |
|---|---|
| runner、PR check＋test、任意分支上 TestFlight、簽章、一鍵設定 repo | **本專案** |
| AI PR review | Claude Code、Codex 或 Gemini 的 CLI 跑在你的 Mac（本專案），同一份指示、inline comment |
| 送審、上架資料、TestFlight 群組、審核狀態 | [asc](https://asccli.sh) |
| 行銷截圖 | [app-store-screenshots](https://github.com/ParthJadhav/app-store-screenshots) → `asc screenshots upload` |

[English →](README.md)

## 為什麼

獨立開發者、手上有好幾個 private iOS app 的情況：

| | 每月費用（約 12 個 app） | AI review | GitHub 必過檢查 | 手機打任意分支 |
|---|---|---|---|---|
| **本專案（自己的 Mac）** | 約 $0 | ✅ Claude，算在你的訂閱 | ✅ | ✅ |
| Xcode Cloud | 25 小時免費，超過 $49.99 起 | ❌ | ❌ | ✅ |
| Codemagic／Bitrise | 約 $50 起 | ❌ | ✅ | ✅ |
| GitHub 代管 macOS | 約 $60 起 | ✅ | ✅ | ✅ |

功能：

- **PR check**：每個 PR 在你的 Mac 上跑 unit test（跳過 UI test；沒有 test 就只編譯，也可以改編不簽章的實機版），搭配 ruleset 強制「通過才能 merge」。
- **隨時隨地打 TestFlight**：*Actions › TestFlight › Run workflow*，輸入**任何**分支、tag 或 commit（那個分支甚至不需要包含 workflow）。build 號預設 `YYMMDD01`，撞號時 Xcode 會自動往上加。
- **AI review**：每個 PR 由 Claude、Codex 或 Gemini（你用哪家就用哪家）留 inline comment 和總結，跑在專用 runner 上，不會卡住 build。
- **不用管憑證檔**：Xcode 雲端簽章＋App Store Connect API 金鑰；不用把 p12、profile 放進 secrets，也不用 fastlane match。（已經在用 fastlane？見 [docs/fastlane.md](docs/fastlane.md)。）
- **新 app 一個指令設好**：`scripts/bootstrap-repo.sh MyApp`，runner、workflow、ruleset 一次到位，並跑一次編譯驗證。
- **Android 也能一起**：App 有 Android 版的話，同一台 Mac 也能跑它的 PR 檢查、簽章並上傳 Google Play 測試軌，見 [docs/android.md](docs/android.md)（英文）。
- **改一次、全部生效**：app repo 只呼叫這裡的共用 workflow；prompt、模型、流程都在這裡改。

> ⚠️ **只能用在 private repo。** self-hosted runner 掛在 public repo 上，任何人發的 PR 都能在你的 Mac 上執行程式。腳本會拒絕 public repo。開始前請先讀 [docs/security.md](docs/security.md)。

## 建議環境

| | 建議 |
|---|---|
| 機器 | Apple silicon Mac mini，16GB 以上記憶體（同時跑 VM／容器建議 24GB 以上），SSD 至少留 256GB |
| macOS 使用者 | 最好**另外開一個 CI 專用的一般使用者**（見安全說明）；設定自動登入、永不睡眠 |
| 電源 | 系統設定 › 能源：防止睡眠、停電後自動開機 |
| Xcode | 正式版放在 `/Applications/Xcode.app`；beta 放別處，只在需要時明確指定 |
| 工具 | [GitHub CLI](https://cli.github.com)（`gh auth login`）、Claude Code（`claude`）、[bun](https://bun.sh)（讓 review 快速啟動）、[asc](https://asccli.sh)（`brew install asc`） |
| GitHub | private repo 要用 ruleset 需要 **GitHub Pro**（個人）或 Team（組織）；其他功能 Free 就能用 |
| 網路 | 建議有線網路；review workflow 指定本機的 `claude`／`bun`，避免每次重新下載 |

## 誰可以設定

**App Store Connect**（API 金鑰放在 runner 那台 Mac 上）：

| 步驟 | 需要的角色 | 說明 |
|---|---|---|
| 為團隊開通 App Store Connect API（只有第一次） | **帳號持有人** | 「使用者與存取權限 › 整合」頁的「要求權限」按鈕 |
| 建立**團隊** API 金鑰 | **管理**（或帳號持有人） | 其他角色打不開「團隊金鑰」頁 |
| 本專案使用的金鑰角色 | **管理** | 這裡所有功能都實測過：自動簽章 archive、雲端管理發佈簽章、上傳 TestFlight、用 asc 送審 |
| 只用 asc（建版本、填新功能、送審） | 「App 管理」應該就夠 | 本專案沒有實測；回覆使用者評論需要「管理」 |
| 個人 API 金鑰 | ❌ 不支援 | Apple 文件寫明個人金鑰不能用 Provisioning 相關 API（簽章需要），而且腳本需要 Issuer ID |

雲端管理的發佈簽章，帳號持有人和「管理」預設就能用；「開發者」要另外勾選 *Access to Cloud Managed Distribution
Certificate* 權限。「App 管理」角色的**金鑰**能不能雲端簽章，官方沒有寫清楚，沒實測過之前請用「管理」。

如果 app 屬於另一個團隊，而你在那邊只是「App 管理」或「開發者」（公司帳號常見的情況），請用
**[手動簽章](docs/manual-signing.zh-TW.md)**：由團隊的「管理」角色提供 Apple Distribution 憑證和 App Store 描述檔
（或從你平常上架用的那台 Mac 匯出），上傳用「App 管理」金鑰或你的 Apple ID＋App 專用密碼，完全不需要「管理」金鑰。
不然也可以只用 PR check 和 Claude review（`--no-testflight`）。

**GitHub**：要有 app repo 的管理員權限（runner、secret、ruleset）。**private** repo 要用 ruleset，個人帳號需要
GitHub Pro，組織需要 Team 方案。

**Mac**：runner 使用者的登入鑰匙圈裡要有該團隊的 *Apple Development* 憑證（Xcode › Settings › Accounts 會建立），
`ci-signing-setup.sh keychain` 會把它複製進 `ci.keychain`。

來源：[Creating API keys](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api) ·
[Cloud-managed certificates](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/) ·
[Program roles](https://developer.apple.com/help/account/access/roles/)

## 設定步驟（約 20 分鐘）

### 1. 取得這個 repo

可以直接引用（`puyanlin/ios-selfhosted-ci@v1`），或 **fork 一份**（建議，更新由你控制）。fork 的話，把 `.github/workflows/*.yml` 裡的 `puyanlin/ios-selfhosted-ci` 換成你的 fork，並設定下面的 `CI_REPO`。fork 成 private 時要開放存取：*fork › Settings › Actions › General › Access →「Accessible from repositories owned by the user」*。

```bash
git clone https://github.com/puyanlin/ios-selfhosted-ci ~/ios-selfhosted-ci
mkdir -p ~/.config/ios-selfhosted-ci
cp ~/ios-selfhosted-ci/config.example ~/.config/ios-selfhosted-ci/config
open -e ~/.config/ios-selfhosted-ci/config      # 填 GH_OWNER、TEAM_ID、CI_REPO…
```

### 2. 簽章（每台 Mac 一次）

1. **簽章憑證**：先確認 Xcode 已經建立你的 *Apple Development* 憑證（Xcode › Settings › Accounts），然後：
   ```bash
   scripts/ci-signing-setup.sh keychain     # macOS 會跳視窗要一次登入密碼
   ```
   會建立只放簽章憑證的 `ci.keychain`。job 只會解鎖它，碰不到你的登入鑰匙圈。
2. **App Store Connect API 金鑰**：App Store Connect › 使用者與存取權限 › 整合 › App Store Connect API › 團隊金鑰 › **＋**，存取權限選「**管理**」（雲端管理的發佈簽章需要）。下載 `.p8`（只能下載一次！）並記下 Issuer ID：
   ```bash
   scripts/ci-signing-setup.sh asc ~/Downloads/AuthKey_XXXXXXXXXX.p8 <Issuer ID>
   scripts/ci-signing-setup.sh status
   ```

### 3. 每個 app repo

```bash
scripts/bootstrap-repo.sh MyApp
# 一個 repo 兩個 app、分在不同分支：
scripts/bootstrap-repo.sh MyApp --scheme "MyApp MyAppPro" --branch pro
# SDK 沒有 arm64 模擬器版本：
scripts/bootstrap-repo.sh MyApp --destination device
# review 用繁體中文留言（或在設定檔設 REVIEW_LANGUAGE）：
scripts/bootstrap-repo.sh MyApp --review-language "Traditional Chinese (Taiwan)"
# 只要 PR check＋review，不要 TestFlight：
scripts/bootstrap-repo.sh MyApp --no-testflight
# 先不要 ruleset（預設分支還編不過時）：
scripts/bootstrap-repo.sh MyApp --no-ruleset
# PR check 只編譯（test 暫時壞掉時）／跳過部分 test：
scripts/bootstrap-repo.sh MyApp --no-test
scripts/bootstrap-repo.sh MyApp --skip-testing "MyAppTests/SlowTests"
# 同一個 repo 還有網站、Android（monorepo）：PR 沒改到 iOS 就不編譯（跳過也算通過，不會卡住必要檢查）：
scripts/bootstrap-repo.sh MyApp --paths-ignore "web/** android/** **/*.md"
```

已經設好的 repo 重跑也安全：只會更新有變動的呼叫檔，不會重複建立 ruleset。在設定檔設 `XCODE_BETA_APP`，TestFlight 的 Xcode 選單就會多出 beta 選項。

> 用 Claude Code 的話：`ln -s ~/ios-selfhosted-ci/skills/ios-ci-setup ~/.claude/skills/ios-ci-setup`，之後直接說「幫 MyApp 設 CI」，[ios-ci-setup skill](skills/ios-ci-setup/SKILL.md) 會幫你跑這些步驟。

### 4. Claude review 的 token（一次，之後每個新 repo 再設一次）

在**你自己的終端機**執行（不要透過 AI agent，token 才不會留在對話紀錄）：

```bash
claude setup-token                       # 複製 sk-ant-oat 開頭的 token
scripts/set-claude-token.sh              # 設定所有有 runner 的 repo；或：set-claude-token.sh MyApp
```

GitHub 個人帳號沒有「全帳號共用」的 Actions secret，所以每個 repo 都要設。

## 日常使用

- **開 PR**：`pr-check / build` 和 `review / review` 會同時開始跑。
- **打包上 TestFlight**：*Actions › TestFlight › Run workflow*，填分支（任何 ref）、是否上傳、Xcode、build 號。手機 GitHub app 也可以。
  ```bash
  gh workflow run testflight.yml -R you/MyApp -f branch=feature/x          # 終端機
  gh workflow run testflight.yml -R you/MyApp -f branch=main -f upload=false  # 試跑
  ```
- **Mac Catalyst App**：同一個 target 開了 Mac Catalyst 的話，
  - PR check 加 `mac-catalyst: true`：iOS 編譯／測試完再編一次 Mac 版（不簽章、不跑測試）。沒有 Mac 版的套件（例如 AdMob）要在 target 裡設成只連結 iOS。
  - TestFlight 加 `platform: macCatalyst`：打包 Mac 版、雲端簽章、上傳到 App Store Connect 的 macOS 平台（匯出 `.pkg`；需先在 App Store Connect 替 App 加上 macOS 平台）。目前只支援雲端簽章。
- **Apple TV App**：tvOS 通常是另一個 target／scheme。TestFlight 加 `platform: tvOS`，`scheme` 填 Apple TV 的 scheme（例如 `MyAppTV`）：打包 tvOS 版、雲端簽章、上傳到 App Store Connect 的 tvOS 平台（匯出 `.ipa`；需先在 App Store Connect 替 App 加上 tvOS 平台）。目前只支援雲端簽章。
- **修改流程**：改這裡的 `.github/workflows/*`，合併到 `main` 後發版：`scripts/release.sh 1.4.0 --draft` 列出上次發版後的 commit，寫好 release notes 再跑 `scripts/release.sh 1.4.0 notes.md "簡短標題"`。它會打 `v1.4.0` tag、發布 GitHub release，並把 `v1` 移過去，所有 app 下次執行就會用新版。（把 caller 釘在 `vX.Y.Z` tag 或 SHA 只會固定 workflow 檔本身，它裡面呼叫的 action 仍然是 `@v1`。）
- **檢查 runner 的 Mac**：`scripts/doctor.sh` 會列出 job 實際會用到的 Xcode、模擬器 runtime、工具、簽章與 runner，並標出有問題的地方（設定檔裡的路徑已經不存在、clone 落後 `v1`、硬碟快滿）。

## 多台 Mac

第二台 Mac（例如筆電）也可以一起接 job。照同樣的方式設定：clone 這個 repo、複製
`~/.config/ios-selfhosted-ci/config`、做第 2 步（簽章），再對同樣的 repo 跑 `scripts/runner-add.sh`。
runner 名稱以該台的 LocalHostName 開頭，不會撞名；標籤則相同。

GitHub 怎麼分派：

- job 會交給該 repo **任何一個閒著、在線上**、標籤相符的 runner。沒有優先順序，也不看效能——兩台都閒著時哪台都有可能；兩台都在忙，就等先空出來的那台。
- 睡眠或關機的 Mac 會顯示**離線**，直接略過。
- **跑到一半**離線（例如闔上筆電），那個 job 會失敗，GitHub 不會改派到另一台，要手動 Re-run。

兩台環境要一致，不然同一個 PR 會在這台過、那台不過：

```bash
scripts/doctor.sh --compare other-mac      # ssh 的 host（用金鑰登入），不一致的項目標 ≠
```

| 必須一致 | 說明 |
|---|---|
| Xcode build 號——**每一個**有裝的 | `xcode: 27.1` 和 `.xcode-version` 會從 Spotlight 找得到的 Xcode 挑最新的，所以丟在 `~/Downloads` 的也算。兩台用同一種方式安裝（例如 [xcodes](https://github.com/XcodesOrg/xcodes)），放在相同路徑。 |
| 模擬器 runtime | PR check 會挑跟 Xcode SDK 對應的 runtime |
| 設定檔 | 數值相同，包括 `XCODE_APP`／`XCODE_BETA_APP` 路徑 |
| 這個 repo 的 clone | 兩台都在 `v1`（`git pull --ff-only`） |
| Distribution 憑證、API 金鑰 | Development 憑證本來就每台不同，沒關係 |

一台升級 Xcode → 下一個 PR 之前另一台也要升，或先用 `.xcode-version` 釘在舊版。筆電也會跟你自己的工作搶 CPU；
不想讓它跑 TestFlight，可以給常駐那台的 runner 多加一個標籤（*repo › Settings › Actions › Runners*），再用 `runner-label` 指定。

## 上架 App Store（用 asc）

這個專案本身不直接呼叫 App Store Connect API，請用 **[asc](https://asccli.sh)**（App Store Connect CLI，MIT）。送審、上架資料、截圖、
TestFlight 群組、審核狀態都能做，用的是同一把 API 金鑰：

```bash
brew install asc
asc telemetry disable                  # 選用：預設會回傳匿名使用統計
asc install-skills                     # 選用：25 個 agent skill（asc-release-flow、asc-whats-new-writer…）
scripts/ci-signing-setup.sh asc …      # 幫 runner 安裝金鑰，同時登入 asc
```

TestFlight workflow 上傳 build 之後，典型的上架流程：

```bash
asc release stage --app APP_ID --version 1.4.0 --build BUILD_ID --metadata-dir ./metadata/version/1.4.0 --dry-run
asc release stage --app APP_ID --version 1.4.0 --build BUILD_ID --metadata-dir ./metadata/version/1.4.0 --confirm
asc validate --app APP_ID --version 1.4.0 --platform IOS
asc review submit --app APP_ID --version 1.4.0 --build BUILD_ID --confirm
asc review status --app APP_ID
```

只需要 API 金鑰，不用 Apple ID 密碼（`asc web auth login` 是選用的，只給 Apple 沒開放 API 的額外檢查用）。
行銷截圖用 [app-store-screenshots](https://github.com/ParthJadhav/app-store-screenshots) 設計，再用 `asc screenshots upload` 上傳。

## AI review：換提供者

每個 repo 的 `.github/workflows/ai-review.yml` 用 `provider:` 選提供者，**runner 的主人訂哪家就用哪家**。三家都用自己的 CLI
**跑在你的 Mac 上**，共用同一份 review 指示（`review/prompt.md`）和輸出格式，留言方式也一樣：一個 PR review，問題會在對應的行留
**inline comment**，再加一段總結。

| `provider` | runner 上的 CLI | 登入方式（擇一） |
|---|---|---|
| `claude`（預設） | `claude` | secret `CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` → `scripts/set-claude-token.sh`） |
| `codex` | `codex`（`npm i -g @openai/codex`） | 在 runner 上 `codex login`（ChatGPT 帳號），或 secret `OPENAI_API_KEY` |
| `gemini` | `gemini`（`npm i -g @google/gemini-cli`） | 在 runner 上執行一次 `gemini` 登入 Google 帳號，或 secret `GEMINI_API_KEY` |

每個 job 只把登入憑證複製到一個乾淨的暫存設定目錄，你自己的設定、外掛、MCP 都不會在 CI 裡載入。新 repo 的預設值用設定檔的
`REVIEW_PROVIDER`，或 `bootstrap-repo.sh MyApp --review-provider codex`；模型用 `model:` 指定（只影響那個 repo；全部 repo 的 Claude
預設模型只寫在 `review/run.sh` 的 `DEFAULT_CLAUDE_MODEL`）。也可以設
`runner: '"ubuntu-latest"'` 跑在 GitHub 代管機器（會自動安裝 CLI，但一定要設 API 金鑰的 secret）。Codex 和 Gemini 在這裡的實戰經驗比 Claude 少。

## 指定 Xcode 版本

所有 workflow 用同一套規則選 Xcode（見 `xcode.sh`）：

1. `xcode` 參數：可以填路徑（`/Applications/Xcode-beta.app`），**也可以填版本號**（`27.1`，或 `27`＝已安裝的最新 27.x，優先正式版）；
2. 沒填就看 repo 裡的 **`.xcode-version`** 檔（xcodes／fastlane 的慣例，內容例如 `27.1`）；
3. 都沒有就用 runner 預設（`/Applications/Xcode.app`）。

可以用 [xcodes](https://github.com/XcodesOrg/xcodes) 並存安裝多個版本，再用 `.xcode-version` 讓各 repo 固定版本。

參數說明見 [README.md 的 inputs 表](README.md#reusable-workflow-inputs)。

## 延伸閱讀

- [docs/security.md](docs/security.md)：威脅模型與加固建議
- [docs/troubleshooting.md](docs/troubleshooting.md)：實際踩過的坑與解法
- [docs/fastlane.md](docs/fastlane.md)：沿用既有的 fastlane lane
- [docs/android.md](docs/android.md)：Android 版的 PR 檢查與 Google Play 上傳（英文）
- [docs/manual-signing.zh-TW.md](docs/manual-signing.zh-TW.md)：公司團隊、沒有「管理」金鑰時的手動簽章

## 授權

MIT
