#!/bin/sh
# 輪詢 GitLab pipeline，直到跑完。合併後要確認 main 的 pipeline 成功、或要等 MR 的 pipeline 跑完時，
# 在背景用它等。要在專案目錄（或其 worktree）裡執行，`glab api` 的 :fullpath 由 git remote 決定。
# 用法：wait-pipeline [--no-retry] <sha|mr|id> <值> [intervalSeconds] [maxSeconds]
#   （plugin 的 bin/ 在 PATH 上；直接執行本檔則用 sh wait-pipeline.sh …）
#   sha <rev>：該 commit 的 pipeline。rev 是 git 解析得到的 commit（origin/main、HEAD、短 sha 都行），
#              解析前要先 git fetch。pipeline 還沒建立時會繼續等，不會誤抓前一個 commit 的結果。
#   mr <iid>：該 MR 最新的 pipeline。
#   id <pipelineId>：指定的 pipeline。
# 等的是 MR 的 pipeline 時，每輪也看 MR 是否有衝突（pipeline 跑到一半時別的 MR 先合併），有就立刻結束，
# 不等 pipeline 跑完；--no-retry 不影響。sha／id 範圍由 pipeline 的 ref 找 MR：refs/merge-requests/<iid>/…
# 直接取 iid；非預設分支的 ref 查該分支開著的 MR（剛好一個才算）；預設分支不查。
#   例：wait-pipeline sha 88d213f
#       wait-pipeline mr 114 15 300
#       wait-pipeline id 49862
# 預設每 20 秒查一次、最多等 1800 秒。找到 pipeline 之後就鎖定它的編號，之後新建的 pipeline 不影響。
# pipeline failed 且失敗的 job 都是 runner 連不到 GitLab 這類暫時性錯誤時，自動 retry 那些 job
# （同名 job 最多 2 次）並繼續等同一條 pipeline，規則見 gitlab-retry.sh；--no-retry 關閉。
# 結束碼：0 success；1 failed（不可自動 retry）／canceled／skipped／manual（輸出狀態與網址）；2 參數錯誤；3 逾時；
#         5 MR 有衝突。
. "$(dirname "$0")/gitlab-retry.sh"
RETRY=1
if [ "$1" = "--no-retry" ]; then
  RETRY=0
  shift
fi
SCOPE="$1"
VALUE="$2"
INTERVAL="${3:-20}"
MAX="${4:-1800}"
usage() {
  echo "usage: wait-pipeline [--no-retry] <sha|mr|id> <value> [intervalSeconds] [maxSeconds]" >&2
  exit 2
}
case "$SCOPE" in
  sha | mr | id) ;;
  *) usage ;;
esac
[ -n "$VALUE" ] || usage
for v in "$INTERVAL" "$MAX"; do
  case "$v" in
    '' | *[!0-9]*) usage ;;
  esac
done
if [ "$INTERVAL" -lt 1 ]; then
  echo "intervalSeconds must be >= 1" >&2
  exit 2
fi

# host 與專案 id 只在啟動時從 git remote 解析一次，之後 cd /：
# 背景執行期間 worktree 被移除（cwd 消失）時，:fullpath 會展開失敗。
HOST=$(git remote get-url origin 2>/dev/null | sed -E 's#^[a-z+]+://([^@/]*@)?##; s#^[^@]*@##; s#[:/].*##')
resolved=$(glab api --hostname "$HOST" "projects/:fullpath" 2>&1)
PROJECT=$(printf '%s' "$resolved" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
if [ -z "$HOST" ] || [ -z "$PROJECT" ]; then
  echo "cannot resolve GitLab project from git remote (host=${HOST:-none}): run inside the repo, or check glab auth/network" >&2
  printf 'glab response: %.300s\n' "$resolved" >&2
  exit 2
fi
P="projects/$PROJECT"
DEFAULT_BRANCH=$(printf '%s' "$resolved" | grep -o '"default_branch":"[^"]*"' | head -1 | cut -d'"' -f4)

PID=""
# MR_IID：要檢查衝突的 MR；MR_DONE=1 表示已經找過（找到或確定沒有），不再查。
MR_IID=""
MR_DONE=0
case "$SCOPE" in
  sha)
    FULL=$(git rev-parse --verify "$VALUE^{commit}" 2>/dev/null) || {
      echo "cannot resolve commit: $VALUE (git fetch first?)" >&2
      exit 2
    }
    LIST="$P/pipelines?sha=$FULL&per_page=1"
    ;;
  mr)
    case "$VALUE" in
      *[!0-9]*) usage ;;
    esac
    LIST="$P/merge_requests/$VALUE/pipelines?per_page=1"
    MR_IID="$VALUE"
    MR_DONE=1
    ;;
  id)
    case "$VALUE" in
      *[!0-9]*) usage ;;
    esac
    PID="$VALUE"
    ;;
esac
cd /

# find_mr <ref>：由 pipeline 的 ref 找出對應的 MR，設定 MR_IID；查清單失敗時不設 MR_DONE，下一輪再找。
find_mr() {
  case "$1" in
    refs/merge-requests/*)
      MR_IID=$(printf '%s' "$1" | cut -d/ -f3)
      case "$MR_IID" in '' | *[!0-9]*) MR_IID="" ;; esac
      MR_DONE=1
      return
      ;;
    '' | "$DEFAULT_BRANCH" | refs/*)
      MR_DONE=1
      return
      ;;
  esac
  # 分支名稱的 URL 編碼：git 分支名稱不含空白，常見需要編的只有這幾個。
  _branch=$(printf '%s' "$1" | sed 's/%/%25/g; s#/#%2F#g; s/#/%23/g; s/&/%26/g; s/+/%2B/g')
  _list=$(glab api --hostname "$HOST" "$P/merge_requests?state=opened&source_branch=$_branch" 2>&1)
  case "$_list" in
    \[*) ;;
    *) return ;;
  esac
  MR_DONE=1
  _iids=$(printf '%s' "$_list" | grep -o '"iid":[0-9]*' | cut -d: -f2)
  [ "$(printf '%s\n' "$_iids" | grep -c .)" = 1 ] && MR_IID="$_iids"
}

elapsed=0
out=""
while :; do
  # 列表由新到舊，第一個 "id" 是最新的 pipeline；找不到（還沒建立、glab 失敗）就下一輪再找。
  if [ -z "$PID" ]; then
    out=$(glab api --hostname "$HOST" "$LIST" 2>&1)
    PID=$(printf '%s' "$out" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
  fi
  status=""
  url=""
  if [ -n "$PID" ]; then
    json=$(glab api --hostname "$HOST" "$P/pipelines/$PID" 2>&1)
    out="$json"
    # 單一 pipeline 物件裡，第一個 "status"、"web_url"、"ref" 都是 pipeline 自己的（後面的是巢狀的 user 等）。
    status=$(printf '%s' "$json" | grep -o '"status":"[a-z_]*"' | head -1 | cut -d'"' -f4)
    url=$(printf '%s' "$json" | grep -o '"web_url":"[^"]*"' | head -1 | cut -d'"' -f4)
    [ "$MR_DONE" = 1 ] || [ -z "$status" ] || find_mr "$(printf '%s' "$json" | grep -o '"ref":"[^"]*"' | head -1 | cut -d'"' -f4)"
  fi
  # 衝突先於 pipeline 狀態判斷：有衝突時 pipeline 就算成功也得 rebase 後重跑。
  if [ -n "$MR_IID" ]; then
    mr_json=$(glab api --hostname "$HOST" "$P/merge_requests/$MR_IID?with_merge_status_recheck=true" 2>&1)
    if printf '%s' "$mr_json" | grep -Eq '"state": *"opened"' && gitlab_mr_has_conflict "$mr_json"; then
      echo "conflict: iid=$MR_IID pipeline=${PID:-none} url=$(gitlab_mr_url "$mr_json")"
      exit 5
    fi
  fi
  case "$status" in
    success)
      echo "success: pipeline=$PID url=$url"
      gitlab_retry_summary
      exit 0
      ;;
    failed | canceled | skipped | manual)
      if [ "$status" = failed ] && [ "$RETRY" = 1 ] && gitlab_retry_transient "$PID"; then
        : # 已 retry，繼續等同一條 pipeline
      else
        echo "$status: pipeline=$PID url=$url"
        gitlab_retry_summary
        exit 1
      fi
      ;;
  esac
  if [ "$elapsed" -ge "$MAX" ]; then
    echo "TIMEOUT after ${elapsed}s: pipeline=${PID:-not found} status=${status:-unknown}"
    # 狀態取不到時附上 glab 最後的回應，避免只看到 unknown。
    [ -n "$status" ] || printf 'last glab response: %.300s\n' "$out"
    exit 3
  fi
  sleep "$INTERVAL"
  elapsed=$((elapsed + INTERVAL))
done
