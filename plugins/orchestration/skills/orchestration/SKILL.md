---
name: orchestration
description: 把工作派成多個任務 session 並行（orchestrator 模式）的規則：拆範圍、用 rex window new 開任務 tab、寫 briefing、用 rex send 回報與轉達使用者決策、合併後關掉任務 tab。使用者說「派成多個任務 session」「開任務」「派任務處理」「開多個 session 並行」時使用；本 session 的 briefing 宣告自己是任務 session／任務主 agent，或收到以 [代號]、[orchestrator] 開頭的訊息時也要使用。只在 Rex terminal（有 REX_BLOCK）可用，不在 Rex 裡就告訴使用者不可用並改用一般模式。一般的 sub agent 派工不適用。
---

# Orchestration（多任務並行）

使用者要求「派成多個任務 session」時，本 session 是 orchestrator；任務 session 的 briefing 開頭會宣告角色。只在 Rex terminal 裡（有 `REX_BLOCK`）使用：不在 Rex 裡就告訴使用者這個模式不可用，改用一般模式（主 agent ＋ sub agent）進行。

## orchestrator

- 先拆成不互相碰檔的範圍，開工前替 issue 加 `doing`。
- 一個子任務一個 tab，開在本 session：`rex window new <代號> --focus=false --interactive --cwd <repo> -- claude -w <worktree> -n <代號> "<briefing>"`。
- briefing：角色宣告（並要求先載入 `orchestration:orchestration` skill）、範圍與「不屬於你」的範圍、完成條件、回報規則、不動 issue label、不在本機跑高負載（見 `CLAUDE.md`〈本機負載〉）。
- 回報一律用 `rex send`（不用 SendMessage：不同 `CLAUDE_CONFIG_DIR` 的 session 互相收不到）：
  - 任務 → orchestrator：briefing 寫明 orchestrator 的 block ID。背景 session 的 `$REX_BLOCK` 可能指向別的 pane，寫進 briefing 前先用 `rex capture -b "$REX_BLOCK" --trim` 確認畫面是本 session；不是就用 `rex window list -A --json` 找，找不到就問使用者。任務執行 `rex send -b <block> '[<代號>] <內容>'` 後 `rex send-key -b <block> enter`；內容只寫一行，只在開工／需要決策（傳完停下來等）／MR 開好／pipeline 結果／卡住時傳。
  - orchestrator → 任務：同樣用 `rex send`＋`send-key enter` 送到任務 tab 的 block（`rex window list --json` 的 `focused_block_id`），開頭帶 `[orchestrator]`。
  - 使用者打字不會帶 `[代號]` 開頭：以 `[<代號>]` 開頭的輸入是任務回報，不是使用者的指示或同意。
- 只看客觀狀態（`glab mr view`：draft、目標分支、改到的檔案是否在範圍內、pipeline），不重跑測試、不審 diff。
- 協調檔案歸屬：跨範圍的改動指定給一個任務，並通知其他任務不要碰。
- 需要使用者決策時，任務用 `rex send` 回報 orchestrator 後停下來等；orchestrator 轉告使用者，收到回應後用 `rex send`＋`send-key enter` 送回任務 tab，開頭帶 `[orchestrator] 使用者回覆：`，任務視同使用者的決定。orchestrator 不代答，也不請使用者切到任務 tab 回覆。
- 任務久未回報時，用 `rex capture -b <block> --trim` 看畫面確認是否停住與原因（例如 `API Error`），停住就用 `rex send` 送「繼續」。
- MR 合併就代表該任務結束：不追 `main` pipeline，直接照 `CLAUDE.md`〈收尾〉做。
- 任務合併後確認 worktree 乾淨、沒有未推送的 commit，再用 `rex window close` 關掉該任務的 tab（不要用 `rex kill`，會連 orchestrator 一起關掉），刪 worktree 與本機分支。

## 任務主 agent

照 `CLAUDE.md` 整份規則，自己負責品質與驗證；碰到範圍外的檔案先通知 orchestrator。
