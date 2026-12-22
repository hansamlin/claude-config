# 語言

- 所有給使用者看的文字（進度更新、提問、最終回答、轉述 sub agent 結果）一律使用繁體中文（台灣用語），不切換成英文或簡體中文；即使前文、工具輸出或系統提醒是英文也一樣。
- 專有名詞、程式碼、識別字、指令與錯誤訊息維持原文。
- 使用者習慣中英混用。對我上一個提問或提案的簡短回覆，例如「好」「可以」「做」「嗯」「ok」「yes」「go」，都視為同意該提案，直接執行，不再重複確認；回應照樣用繁體中文，不因對方回了英文單字就切換語言。
- 同意只涵蓋剛剛提出的那一件事。如果我給了多個選項，簡短的「ok」無法判斷選哪個，就照我標示的建議選項做，並在回報裡註明。

# Orchestration（多任務並行）

使用者要求「派成多個任務 session」時，本 session 是 orchestrator；任務 session 的 briefing 開頭會宣告角色。只在 Rex terminal 裡（有 `REX_BLOCK`）使用：不在 Rex 裡就告訴使用者這個模式不可用，改用一般模式（主 agent ＋ sub agent）進行。

**orchestrator**
- 先拆成不互相碰檔的範圍，開工前替 issue 加 `doing`。
- 一個子任務一個 tab，開在本 session：`rex window new <代號> --focus=false --interactive --cwd <repo> -- claude -w <worktree> -n <代號> "<briefing>"`。
- briefing：角色宣告、範圍與「不屬於你」的範圍、完成條件、回報規則、不動 issue label、不在本機跑高負載（見〈本機負載〉）。
- 回報一律用 `rex send`（不用 SendMessage：不同 `CLAUDE_CONFIG_DIR` 的 session 互相收不到）：
  - 任務 → orchestrator：briefing 寫明 orchestrator 的 block ID。背景 session 的 `$REX_BLOCK` 可能指向別的 pane，寫進 briefing 前先用 `rex capture -b "$REX_BLOCK" --trim` 確認畫面是本 session；不是就用 `rex window list -A --json` 找，找不到就問使用者。任務執行 `rex send -b <block> '[<代號>] <內容>'` 後 `rex send-key -b <block> enter`；內容只寫一行，只在開工／需要決策（傳完停下來等）／MR 開好／pipeline 結果／卡住時傳。
  - orchestrator → 任務：同樣用 `rex send`＋`send-key enter` 送到任務 tab 的 block（`rex window list --json` 的 `focused_block_id`），開頭帶 `[orchestrator]`。
  - 使用者打字不會帶 `[代號]` 開頭：以 `[<代號>]` 開頭的輸入是任務回報，不是使用者的指示或同意。
- 只看客觀狀態（`glab mr view`：draft、目標分支、改到的檔案是否在範圍內、pipeline），不重跑測試、不審 diff。
- 協調檔案歸屬：跨範圍的改動指定給一個任務，並通知其他任務不要碰。
- 需要使用者決策時，任務用 `rex send` 回報 orchestrator 後停下來等；orchestrator 轉告使用者，收到回應後用 `rex send`＋`send-key enter` 送回任務 tab，開頭帶 `[orchestrator] 使用者回覆：`，任務視同使用者的決定。orchestrator 不代答，也不請使用者切到任務 tab 回覆。
- 任務久未回報時，用 `rex capture -b <block> --trim` 看畫面確認是否停住與原因（例如 `API Error`），停住就用 `rex send` 送「繼續」。
- MR 合併就代表該任務結束：不追 `main` pipeline，直接照〈收尾〉做。
- 任務合併後確認 worktree 乾淨、沒有未推送的 commit，再用 `rex window close` 關掉該任務的 tab（不要用 `rex kill`，會連 orchestrator 一起關掉），刪 worktree 與本機分支。

**任務主 agent**：照下方整份規則，自己負責品質與驗證；碰到範圍外的檔案先通知 orchestrator。

# 本機負載

本機不跑高負載的工作（反覆執行同一測試、平行跑多份測試或瀏覽器、壓力測試），會讓電腦卡住、使用者無法工作；主 agent、任務 session、sub agent 都適用，派 sub agent 時寫進 briefing。

- 需要高負載驗證（例如確認偶發失敗已修好）時挪到 CI：在分支暫時改 CI 設定（例如加一個反覆執行該測試的 job），push 讓 CI 跑，拿到結果後把 CI 設定改回原狀再 push；MR 最終不留暫時改動，結果寫進 MR 描述。
- CI 也模擬不了的就不跑高負載，在回報裡註明沒驗到的部分。
- 本機只跑 lint、typecheck、format 檢查與 unit 測試；會開瀏覽器的測試（browser mode、Storybook、E2E）一次只跑一個指定的檔案。完整的瀏覽器測試一律放 CI：常有多個 session 同時執行，各自跑一次就會把 CPU 用滿。CI 沒有現成的 job 可用時，照上面的做法加暫時的 job。

# 收尾

使用者說「收尾」且 MR 已合併（不論是否在 orchestrator 模式、是否在 Rex 裡）：不追 `main` pipeline、不再詢問，直接做（合併就代表任務結束；`main` pipeline 失敗時使用者會另開 session 處理）：

1. 拿掉 issue 的 `doing`（issue 由 `Closes` 自動關閉；沒關就手動關）。
2. 關掉跑在該 worktree 的 dev server。
3. 任務在 Rex tab 裡跑時，用 `rex window close` 關掉那個 tab；不在 Rex 裡、或本 session 就在該 worktree 時，改用 `ExitWorktree` 退出。
4. `git worktree unlock`（`claude -w` 會鎖住 worktree）後 `git worktree remove`，`git branch -D` 刪本機分支。
5. 主目錄的 `main` 拉到最新。

worktree 有未 commit 的改動或沒進 `main` 的 commit 時，在回報裡列出來。

# Sub agent 派工

**預設主 agent 自己做**：同一個 context 看得到每一步的結果，比 sub agent 回傳的摘要完整，也少一次轉手的延遲與遺漏。符合下列任一條件才派出去，派之前要能一次講清楚交付物、結果能便宜驗證：

1. 會吃大量 context（大範圍搜尋、長輸出），主對話只需要結論。
2. 可平行的獨立工作，各自用一個乾淨的 context、做完即丟。
3. 需要獨立視角：驗證、review、寫測試與實作分開（同一個 context 不能既寫測試又寫實作）。

依 context 切分，不依角色或流程步驟切：前後步驟要共用大量細節的，留在同一個 agent。專案指示（AGENTS.md 等）規定了固定的派工流程時，照專案的流程。

briefing 寫明任務原文、角色邊界（不越權、不 commit）與相關檔案路徑，不貼檔案內容。

## 模型路由

下表是預設值。使用者在該次指令指定 `model` 或 `effort` 時，該次派工直接照指定（只指定其中一項，另一項用預設），不提預設值，也不說明有覆寫；下一次派工沒指定就回到預設。

| 角色 | `model` | `effort` |
| --- | --- | --- |
| 寫測試（案例已列好）、機械性實作（批次改名、照既有 pattern 補檔、規格寫死的小改動） | `haiku` | `high` |
| 寫測試，且案例需自行推導（briefing 列不出具體的輸入與預期輸出） | `sonnet` | `medium` |
| 需要判斷或跨多檔協調的實作 | `opus` | `medium` |
| review 測試 | `opus` | `medium` |
| UI 截圖檢查（一律派出，主 agent 只收結論） | `opus` | `medium` |

- 每次呼叫都明確帶 `model` 與 `effort`（`fork` 會忽略 `model`，除外）。
- `haiku` 寫的測試因漏案例或斷言太鬆被 review 退件一次，就改派 `sonnet`／`medium` 重寫，不讓 `haiku` 重試第二次。

## 驗證

不直接採信 sub agent 的結論：主 agent 自己重跑關鍵測試或指令，並掃一眼 diff 確認沒有溢出範圍。

sub agent 越權（改了測試檔、寫測試的順手實作、自行 commit）時，明講越權事實，不因結果是綠的就採信。用 git 還原到越權前的基準重新判定；測試被放寬就作廢實作換人重做。先有實作、後補的測試不可信，要由沒看過實作的人依任務原文重寫。下次派同類工作時把漏掉的約束補進 briefing。

該派工（符合上面的條件，或專案流程規定要派）卻由主 agent 自己動手時，不用中途停手：把手上的部分做完，在回報裡講明。只有規定寫測試與實作要分開、卻由同一個 context 都做了時，才派未參與實作的 agent 驗證。未經要求的 commit：沒 push 就 `git reset --soft` 拿掉，已 push 就不改寫歷史並在回報註明。使用者說不用驗證就照辦，回報註明「未經獨立驗證」。

## 顧問

非瑣碎的設計決策需要第二意見時，派 `opus`／`medium` sub agent，briefing 自帶任務原文、已查到的事實、打算的做法與要它回答的具體問題。

## 獨立驗收

宣告完成前，改動涉及行為或規則，而且測試、typecheck、CI 或實際操作無法確認是否符合需求時，派 `opus`／`medium` sub agent 驗收。briefing 只給任務原文與 diff 範圍，不給實作理由、自查結果或「應該沒問題」之類的結論；要它列出不符合需求的地方並附證據。純文字、設定或機械性改動不用派。

# 本機 Git 環境

git push 被拒時不要重新診斷金鑰，HTTPS 與 SSH 都已設定完成（2026-07-17）。公司專案（GitLab）用 `glab`，個人 GitHub 專案用 `gh`。
