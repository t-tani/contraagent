# Japanese terms

One word, one meaning, as in the root AGENTS.md: each term below is translated the same
way everywhere. Identifiers stay as they are: code names (`OutputContract`,
`max_concurrent`, `Task.kind`), file names, and data the run wrote (kind and
unit names, stop values such as `completed`, model and role names).

| English | 日本語 |
|---|---|
| coding agent | コーディングエージェント |
| model (the LLM a session ran on; the UI never says "LLM") | モデル（「LLM」は使わない） |
| role | ロール |
| agent task / Python task | エージェントタスク/Python タスク |
| task | タスク |
| kind | 種別 |
| unit | ユニット |
| key | キー |
| params | パラメータ |
| run / run group | 実行/実行グループ (a run that is not live: 停止中) |
| running (a task, a run) | 実行中 |
| launch | 起動 |
| round | ラウンド |
| attempt | 試行 |
| retry | リトライ |
| timeline (the overview's tasks on one time axis) / graph | 時間軸/グラフ (never タイムライン) |
| progress (tasks finished of all) | 進捗 |
| hop / failover | ホップ/フェイルオーバー |
| journal | ジャーナル |
| plan | プラン |
| transcript | トランスクリプト |
| contract | コントラクト (input/output contract: 入力コントラクト/出力コントラクト) |
| schema | スキーマ |
| validator | バリデータ |
| output / input | 出力/入力 |
| definition | 定義 |
| plugin | プラグイン |
| panel | カスタムビュー (see below) |
| process | プロセス |
| resume cursor | 再開カーソル |
| stage | ステージ |
| tool call | ツール呼び出し |
| prompt | プロンプト |
| live | ライブ |
| validate, validation | 検証 (not 検査) |
| optional / required (a field) | 任意/必須 |
| sent back with the errors | エラーを返してやり直させる |
| return annotation | 戻り値の型ヒント |
| finished (a task, a run) | 終了した (not 終わった); completed: 完了 |
| earlier tasks / later tasks (the tasks it waits for / that wait for it) | 依存先タスク/後続タスク |
| valid / off-contract (a contract's status) | OK/検証エラー |
| rendered / source (a markdown view) | プレビュー/ソース |
| wall time | 所要時間 |
| snapshot | スナップショット |
| stub agent (a coding agent with scripted replies instead of a model; a stub run's mark) | スタブエージェント |
| replay (a run that played its attempts from recordings) / replay and new sessions (one that also launched) | リプレイ/リプレイと新しいセッション |
| replayed (an attempt played from its recording) / played from a recording | リプレイ/記録から再生 |
| implementation (one way an agent task is done, a kind of its own) / Implementation of (the base kind) | 実装/実装する種別; `kind` の実装 |
| export (the monitor's views written as files, read with no server; `contraagent monitor export`) | 書き出し（「エクスポート」と書かない）; `time` 時点の書き出し |
| hover | ホバー |
| instructions (an agent task with no plugin) | 指示 |
| final message (the agent's last message of a session; an output taken from it) | 最後のメッセージ |
| worker (a WorkQueue place for one concurrent task) | 枠 (idle worker: 空き) |
| launch time (summed wall time of launches; the tile "Agent session time") | エージェントの所要時間 |
| last (time of the last attempt) | 最終試行 |
| items (length of a list) | 要素 N 個 |
| paused (an identity past its usage limit or rule: a quota rest) | 休止中; paused until 14:30: 14:30 まで休止 |
| limit (a quota cap) | 上限 |
| usage rule (the quota rule) | 利用率のルール |
| deadline / finishing time (the grace window after it) | 締め切り/仕上げの猶予 |
| a time box (a deadline over a block of flow code): Past the deadline of `fn`; Past deadline N of `fn`; Deadline N | `fn` の締め切りを過ぎた; `fn` の締め切り N を過ぎた; 締め切り N (a time box is a deadline too: no other word) |
| clean-up (a shield box: its tasks launch past the deadlines outside it) | 後始末 |
| stopped at the deadline (a time box that caught a deferral it caused) | 締め切りで打ち切り |
| question / answer (what an agent task asks flow code while it runs, and the reply) | 質問/回答（「問い」「答え」と書かない） |
| answer round (a round of the same session once flow code answered its question) | 回答ラウンド |

Tabs: overview 概要, tasks タスク, journal 実行履歴, outputs 出力, definitions
定義, processes プロセス, stream タスク詳細. The tab list as a whole (its
label for a screen reader, "Views"): ビュー.

## Words the UI shows for run data

The UI names run data in the reader's terms (`packages/ui/WORDS.md`);
these are their Japanese forms. They take precedence over the code terms above
wherever the UI shows a state or a count to the reader.

| English (UI) | 日本語 |
|---|---|
| done / done after retrying | 完了/リトライ後に完了 |
| partly done (a task or attempt whose output is only part of the work: a placeholder, or what a launch stopped for its time wrote; partial; neither done nor failed) | 一部のみ完了（「部分的に完了」「一部完了」は使わない） |
| failed / not started (a task that could not start: its input, or an earlier task that failed) | 失敗/実行不可（「未実行」は not run だけ） |
| waiting / running / skipped | 待機中/実行中/スキップ |
| cancelled (a task stopped, or never started, because nothing waited for its result any longer) | 取り消し（「キャンセル」「中止」は使わない） |
| status (a task's outcome: done, failed, not started, ...) | 状態 |
| outcome (how one attempt ended) | 結果 |
| attempt N | N 回目（「N 回目の試行」と書かない） |
| error (stop `error`: the process failed without a result) | エラー |
| correction (the agent asked to fix its output in the same session, within a round or in a correction round) | 修正依頼（「差し戻し」は使わない） |
| correction round (a round after the first, the same session resumed with failed checks) | 修正ラウンド |
| model switch (to the next failover hop, after a failure) | モデル切り替え |
| retry (an attempt after a failed attempt of the same task) | リトライ |
| permission denied (stop `denied`) / Denied tool calls (the trends' table; never "refused") | 権限エラー/権限エラーになったツール呼び出し |
| safety stop (a safety classifier stopped part of an agent session, which went on; not "refused by the model", stop `refused`) / N safety stops / Safety stops (the trends' table) | 安全分類器による停止/安全分類器による停止 N 件/安全分類器による停止（「拒否」「ブロック」は使わない） |
| model response / tool request / unrecognized (what a safety stop stopped) / Stopped part | モデルの応答/ツールのリクエスト/内容不明/停止した部分 |
| Done / Tasks done / Done 97% / Attempts not done (the trends' counts of attempts and tasks) | 完了/完了したタスク/完了 97%/完了しなかった試行 |
| Totals of the runs in a period (the trends page's tooltip) | 期間内の実行の合計 |
| checked file / failed checks / passed (a checked file only; attempts and tasks are done: 完了) | 検証対象のファイル/検証エラー/OK |
| JSON Lines / N rows (an output of rows: one JSON object of the row's schema per line) | JSON Lines/N 行 |
| time | 所要時間 |
| agent session | エージェントのセッション |
| running at once | 同時実行 |
| Peak N of M (the most tasks running at once against the limit) / N waiting at the run's limit / N waiting at their kind's limit | 最大 N/M/同時実行の上限で待機 N/種別の上限で待機 N |
| Failed N → done / Model switched / Corrections N (the timeline's short words; their detail in the tooltip) | 失敗 N → 完了/モデル切替/修正 N |
| Breakdowns (the overview's breakdowns, closed under one heading) | 内訳 |
| history (the journal tab) | 実行履歴 |
| task detail (the stream tab) | タスク詳細 |
| scheduled tasks | 登録済みのタスク |
| not running / finished | 実行中ではありません/終了 |
| Finished with 2 tasks failed (how a run that is not running ended) | 終了（失敗したタスク 2 件） |
| Finished with 3 tasks not started | 終了（実行不可のタスク 3 件） |
| Finished with 1 task not done | 終了（未完了のタスク 1 件） |
| defined in Python code | Python コードで定義 |
| custom view (a `monitor.Panel`: an extra view the pipeline's code adds) | カスタムビュー |
| Show table / Show chart (a chart's switch to a table of its values, and back) | 表で表示/グラフで表示 |
| Total (the sum of a stacked bar) / Other (series past the sixth, summed) / Label (a chart table's first column) | 合計/その他/項目 |
| `low` to `high` (a heatmap's colour scale) | `low` 〜 `high` |
| No values (a chart with nothing to draw) / No rows (a table with no rows) | 値なし/行なし |
| Copy / Copied (a code body's button, and what it says after copying) / Wrap lines (a code body's switch) / No text | コピー/コピー済み/行を折り返す/テキストなし |
| First 5,000 of 12,000 lines (a code body cut short) | 全 12,000 行のうち先頭 5,000 行 |
| No items (a tree body with no nodes) / No selection (a tree body's code pane with no node selected) | 項目なし/未選択 |
| custom column (`row_extras`: a journal column the pipeline's code adds; its name is the pipeline's, shown as written) | カスタム列 |
| emitted rows (what a task emits one by one while it runs, before its output) / The run stopped before this task ended (a life of them the run stopped in) | 逐次出力（「行」「途中結果」と書かない: 出したときに確定し、タスクの出力とは別）/タスクの終了前に実行が停止 |
| First run / Resumed run / Resumed run 2 (the rows, questions and notices of one start of the run that ran the task, numbered when the task has several resumed ones; Resumed run also heads the part of an arrival order a resume chose anew) / Start of the run (the choice among them, for a screen reader) | 初回/再開後/2 回目の再開後/実行の回 |
| carried (an emitted row a resumed run of the task kept from the run of it the run stopped in) / Emitted in First run | 引き継ぎ（「繰り越し」「コピー」と書かない）/初回の逐次出力 |
| notice (text sent to a task while it is queued or runs; also the label before its text) / N notices / N emitted rows | 通知/通知 N 件/逐次出力 N 件 |
| From a person / From flow code (who sent a notice; never 送信, as one of flow code may not be sent) | 手動/フロー |
| handed (a session of the task took a notice): with the prompt, with the next round's prompt, after tool calls, as the agent was about to stop, as the task asked / not handed yet / not handed (also a notice of flow code whose life ended first, `untaken`) | 配信（「伝達」「渡した」「受け取り」と書かない: 受け取るのはフロー呼び出し）: 最初のプロンプトで配信、次のラウンドのプロンプトで配信、ツール呼び出し後に配信、停止直前に配信、タスクの読み取りで配信/配信待ち/未配信 |
| not sent (a notice of flow code refused by a cap, after the task ended, or for an id its run of the task gave another text) \| task ended, notice limit, length limit, id reused | 未送信（「拒否」と書かない）; タスク終了済み、件数の上限、長さの上限、ID の重複 |
| id `x` (the id flow code gave a notice) | ID `x`（「識別子」と書かない: ホスト ID と同じ ID） |
| arrival order (the order in which a flow call received the emitted rows and results of several tasks) | 受け取った順（「届いた順」「到着順」と書かない） |
| emitted row N, result (the items of an arrival order; a result is the task's end, done or failed) | 逐次出力 #N、終了（「最終結果」「結果」と書かない） |
| Models (a run's use of each model, `Plan.models`), Share, Measure, Other models (the models past the sixth colour, folded into one part of the bar) | モデル別の内訳、割合、指標、その他のモデル |
| identity (the credential an attempt authenticated as) | 認証情報 |
| worker (the host or container a kind's launches ran on, `[workers.<name>]`) | ワーカー |
| confinement (what a kind's coding agent may read, write and connect to) / Did not hold | 隔離/隔離失敗 |
| default (the built-in credential `ambient`: local credentials) | 既定 |
| No unit (a row for tasks that run once per run, not once per unit) | ユニットなし |
| Locks (a task's claims: the names it holds while it runs) | ロック; tooltip: 実行中にこのタスクが占有する名前（claims） |
| Services (the long-lived helper a lock name stands for: `Plan.services`); its start / its stop | サービス; 開始/停止 (not 起動: that is a launch) |
| reasoning (the model's thinking in a transcript) | 思考 |
| cost (USD, the money a session was charged, as the coding agent reports it; 0 on a subscription); Money charged to the identity: what the coding agent reports on an API key, 0 on a subscription (its tooltip) | 料金; 認証情報に課金された額: API キーではコーディングエージェントが報告した値、サブスクリプションでは 0 |
| not reported (a cost no agent session reported); $1.20 \| 3 not reported (three sessions reported none) | 未報告（「不明」「未取得」と書かない）; $1.20 \| 未報告 3 |
| at list price (the list-price estimate: what sessions on a subscription would cost at the coding agents' list prices, never a cost); $0.42 at list price | 定価換算（「見込み」は forecast の語。「推定料金」「コスト」と書かない）; 定価換算 $0.42 |
| flat rate (in place of the cost of 0 of sessions on a subscription); Flat rate: a subscription, charged no money for each call, as declared in the config / as the coding agent judged from its host (its tooltip) | 定額（料金の欄で $0 の代わり。「定額プラン」と書かない）; 定額: サブスクリプションのため呼び出しごとの課金なし。設定ファイルで指定 / 定額: サブスクリプションのため呼び出しごとの課金なし。コーディングエージェントがホストの状態から判定（「設定」だけでは画面の設定パネルと紛れる） |
| subscription (a flat-rate login: a plan of the coding agent's vendor, charged no money for each call) | サブスクリプション（「定額プラン」と書かない: 「プラン」は実行のプラン） |
| tokens / input / output / cache read / cache write / API calls | トークン/入力/出力/キャッシュ読み込み/キャッシュ書き込み/API 呼び出し |
| input of the first API call (`usage.resident`, a tooltip on an attempt's tokens) | 最初の API 呼び出しの入力 |
| tools (a task definition's coding-agent tools; "none" for a light launch) | ツール（なし） |
| web searches (the queries of the coding agent's web search tool) | Web 検索 |
| query (what a web search searched for) | 検索語 |
| results (the pages a web search returned; not a task's outcome) | 検索結果 |
| changed files (`changes`: what an attempt did under the task's patterns); removed / kept after the failed attempt | 変更したファイル; 試行の失敗後に削除/試行の失敗後も保持 |
| created / modified / deleted (a changed file) | 作成/変更/削除 |
| page (the web page a web fetch read) | ページ |
| unrecognized events (`unread_events`: events from a coding agent that this contraagent could not read: an unknown type, a missing field, a field of another type) | 未対応のイベント |
| Tokens per API call unknown / Tokens unknown (`usage_unknown`: tokens of a launch that could not be read) | API 呼び出しごとのトークンは不明/トークンは不明 |
| 5-hour / weekly usage (a subscription's utilization) | 5 時間枠/週の利用率 |
| 5-hour / weekly (a usage window), weekly (`model`) (a model's own) | 5 時間枠/週、週（`model`） |
| warning threshold (the usage past which the status warns) | 警告のしきい値 |
| extra usage (usage past the limit, billed apart) | 上限を超えた利用（「超過」「オーバーエージ」は使わない） |
| account (the billing account a reading is of, as a digest) | アカウント |
| a value the coding agent reported / read later | 報告した値/値（「報告値」「観測値」は使わない） |
| API request sent again (the agent's own resend after an API error) | 再送（「リトライ」は新しいセッションでの再試行だけ） |
| aborted (stop `aborted`: stopped during a tool call) | ツール実行中に中止（「中断」はトランスクリプトで途中で切れた呼び出しだけ） |
| cost limit reached (stop `budget`) | 料金の上限（「コスト」「予算」は使わない） |
| run cost limit (the run spend cap: what every agent session of the run, its resumes and the runs it resumes from may cost together); $12.30 of the $20.00 run cost limit (the cost tile); $0.70 not reported (what the run counted of sessions that reported no cost); Run cost limit reached (a deferral) | 実行全体の料金上限（一つのセッションの「料金の上限」とは別の語。「上限額」「予算」と書かない）; $12.30/上限 $20.00; 未報告 $0.70; 実行全体の料金上限に達した |
| the runs it resumes from (`resume_from`: the earlier runs a run started from a copy of) | 再開元の実行 |
| Pipeline (the breadcrumb's first level: the layer the graph opens on) | パイプライン |
| function (a node holding the tasks created in a function the flow called) | 関数 |
| flow call (one run of a generator of the flow) | フロー呼び出し |
| loop (a box of the nodes one loop of the flow created) | ループ |
| pass N / up to N passes (`flow[].loops[].pass`: one iteration of one loop; never an attempt) | N 周目/最大 N 周（「回目」は試行だけ） |
| N passes / number of passes / Passes (how many passes a unit ran of a loop) | N 周/周回数/周回数 |
| 1 pass: 4 \| 2 passes: 1 (how many units ran each number of passes; tooltip: units by number of passes) | 1 周: 4 \| 2 周: 1（ツールチップ: ユニットごとの周回数） |
| next pass (a loop box's dotted return from its last layer to its first) | 次の周 |
| has a level below (a function node's layer, a loop box's passes; the legend of their two-card mark) | 下の階層あり |
| Show inside / Hide inside (a function drawn open as a box of its layer, or closed as a node; not "open", which goes into a layer) | 中を表示/中を隠す |
| Show all inside / Hide all inside | すべての中を表示/すべての中を隠す |
| Outline of the flow (the tree of functions and loops beside the graph) | フローの構成 |
| Fold / Unfold (an outline item) | 折りたたむ/展開 |
| Selected item / Clear selection (the inspector beside the pipeline graph) | 選択中の項目/選択を解除 |
| Task detail / Tasks of review / Inside review_loop / Passes of the loop at flow.py:130 (the inspector's links: where each goes) | タスク詳細/review のタスク/review_loop の内部/flow.py:130 のループの各周 |
| No layer X in this run (a link to a layer the run does not have) | この実行には階層 X がありません |
| attempt N \| resumed run (an attempt of a later start of the run, after a resume) | N 回目 \| 再開後 |
| Output of prepare · zeta / File from before the run (where an input file comes from) | prepare · zeta の出力/実行前からあるファイル |
| 2 output files \| 1 read by this task (an earlier task's files, and those this task reads) | 出力ファイル 2 件 \| このタスクの入力 1 件 |
| Sort units / scheduled order / status (a loop's passes) | 並び順/登録順/状態 |
| key hints: next node / next row / marks / earlier and later tasks / open / up a level | 次のノード/次の行/マーク/依存先タスク・後続タスク/開く/1 つ上の階層 |
| View: Graph \| Table (the pipeline's two views of a layer, a loop's passes being its table) | 表示形式: グラフ \| 表 |
| Nested loop (a loop box inside another) | 入れ子のループ |
| given output (a solid edge: `given_from`) / runs after (a dotted edge: `after` alone, order only) / created after result (a dashed edge: `created_from`) | 出力を受け取る/完了を待つ/結果を受けて作成 |
| Unit: alpha / Clear highlight (the unit highlighted across layers) | ユニット: alpha/ハイライトを解除 |
| not run (a task still waiting when the run ended, or deferred; not the same as not started) / 1 not run | 未実行/未実行 1 件 |
| counts by state in one row: 12 done \| 3 failed \| 2 not started (a count only; a cause has its own message) | 完了 12 件 \| 失敗 3 件 \| 実行不可 2 件（状態の語が先、数と「件」が後） |
| N attempts / N tasks (a count) | 試行 N 回/N タスク |
| 29 of 31 tasks done / 5 of 31 tasks not done; review: 1 of 1 done | 31 タスク中 29 件完了/31 タスク中 5 件が未完了; review: 1 件中 1 件完了 |
| Given output of / Runs after / Created after / Later tasks (the graph's table and a node's label) | 入力元/順序のみの依存先/作成元/後続タスク |
| input file (an `InputFile` param) / same content at the start / changed before the start / not checked | 入力ファイル/開始時も同じ内容/開始前に変更された/未確認 |
| input root (`TaskInputFile.root`: a directory, by a name, whose files a task is given) / `2026/x.csv` in the input root `data` | 入力ルート/入力ルート `data` の `2026/x.csv` |
| Checked files it reads (input contracts) | 読み込むファイル（検証あり） |
| This failure stopped X at flow.py:42 / Stopped at flow.py:42 by the failure of Y | この失敗で X が flow.py:42 で停止/Y の失敗により flow.py:42 で停止 |
| unawaited task (no flow awaited it) | 待たれなかったタスク |
| forecast / N more tasks expected | 見込み/あと N 件の見込み |
| divergence (a rerun whose params changed for the same outputs) / Ran again after a resume / Changed | 分岐/再開後に再実行/変更 |
| outside state / the file it fills in (`output_of`) | 外部の状態/書き足す対象のファイル |
| Loop at flow.py:130 / Nested loop at flow.py:130 (a loop named by where it is in the flow's code: file and first line; `line N` when the file is not known; also each loop's level in the breadcrumb) | flow.py:130 のループ/flow.py:130 の入れ子のループ（`line N` は「N 行目」） |
| input X is missing because Y failed (why an input stopped a task) | 入力 X がありません（Y が失敗） |
| input missing / input failed checks (why a task did not start) | 入力ファイルなし/入力ファイルに検証エラー |
| `not started (input missing)` (the stop `invalid_input`) | 実行不可（入力ファイルなし） |
| `not started (input missing and input failed checks)` (both) | 実行不可（入力ファイルなし、入力ファイルに検証エラー） |
| earlier task Y failed (why a task did not start: the failed task it waited for) | 依存先タスク Y が失敗 |
| waits for output of Y / of N earlier tasks (why a waiting task has not run: the earlier tasks that have not finished) | 依存先タスク Y の出力待ち/依存先タスク N 件の出力待ち |
| not written (task failed) (an output file's state, then its cause) | 書き込みなし（タスクが失敗） |
| not written yet (task running) | 書き込み待ち（タスクが実行中） |
| N tasks retried / N tasks with corrections / N tasks with model switches (a tile's sub-line) | リトライしたタスク N 件/修正依頼のあったタスク N 件/モデル切り替えのあったタスク N 件 |
| Must be written during the task: yes / no; Check time: when the task starts (a checked file's conditions) | タスク実行中の書き込みが必須: はい/いいえ; 検証のタイミング: タスクの開始時 |
| monitor / filter | モニター/フィルター |
| No monitor API at URL: the response is HTML, not JSON / the response status is 404 / network error, no response (a request to the API with no JSON answer) | URL にモニター API がありません: 応答が JSON ではなく HTML/HTTP ステータス 404/ネットワークエラーで応答なし |
| host / Hosts (the hosts page, on a hub) / Host h1 / All hosts (the host filter) | ホスト/ホスト一覧/ホスト h1/すべてのホスト |
| up / no report / no report since 10:41:03 (a host's state: its reports keep arriving, or stopped) | 稼働中/報告なし/10:41:03 以降報告なし |
| last report / report interval (when a host last reported; seconds between its reports) | 最終報告/報告間隔 |
| no report from host (a run whose host stopped reporting while it ran: neither running nor finished) / 1 with no report from host | ホストからの報告なし/ホストからの報告なし 1 件 |
| last activity (the time of a run's last record, while its host is not reporting) | 最終更新 |
| 2 runs / 2 hosts / 1 with no report (hosts) | 実行 2 件/ホスト 2 台/報告なし 1 台（ホストは「台」で数える） |
| Trends (the page of what the runs of a period add up to) | 推移 |
| Summary (the Trends page's first tab, beside the tabs a trends panel's `tab` names; those keep the pipeline's own names) | 全体 |
| Period; N days; Dates (the trends' period) | 期間; N 日間; 日付指定 |
| Run starts (by weekday and hour) | 実行の開始時刻 |
| Priority 2 (a task's `priority`: tie-breaker in the queue's order) | 優先度 2 |
| Working directory /repo.worktrees/alpha (a task's own working directory: the directory its task call named) | 作業ディレクトリ /repo.worktrees/alpha |
| Peak context (the largest input of one API call) / context limit / near the context limit (past the warning threshold) | 最大コンテキスト/コンテキストの上限/コンテキストの上限に接近 |
| 71% of the context limit 200k | コンテキストの上限 200k の 71% |
| Model availability (the preflight: one request to each model before the first agent session) / all models available | モデルの利用可否/すべてのモデルが利用可能 |
| Unavailable (a model the preflight dropped) / Model replaced (a kind run on another model before the run; not a model switch) / No available model | 利用不可/モデルの置き換え（「モデル切り替え」は失敗後のホップだけ）/利用できるモデルなし |
| Ended before the first agent session (a run the preflight ended) | 最初のエージェントのセッションの前に終了 |
| replay (a run whose agent sessions were played from recordings; its mark) | リプレイ（「再生」は説明文の中だけ、「再送」と混同しない） |
| Retries: up to 2 / Retried exceptions (a Python task's `retries`, `retry_on`) | リトライ: 最大 2 回/リトライ対象の例外 |
| Must stay unchanged (`preserve`: JSON pointers to parts of the output file) | 変更禁止の箇所 |
| output of draft (`output_of`: another kind's output file this task writes) | draft の出力 |
| Sent and received (the task view of what a task sent while it ran and what it was sent: its emitted rows, its questions and their answers, its notices) / Sent at (its column of times) | 送受信（「やりとり」「メッセージ」と書かない）/時刻 |
| Question #2, Answer, handed (a question in the task view and its answer, which a session of the task took) / N questions | 質問 #2、回答、配信済み/質問 N 件 |
| waiting for an answer (a task stopped until flow code answers its question; a question while its task goes on) / N waiting for an answer | 回答待ち/回答待ち N 件 |
| no reader / no answer (an answer the run sent with no value: no flow call read the task's questions; nothing else would answer it) | 読むフローなし/回答なし（「未回答」は使わない） |
| Question #2 (a question named in the task's header, numbered from 1) | 質問 #2 |
| Answer round 1 / same agent session, after an answer (a transcript's round) | 回答ラウンド 1/回答後の、同じエージェントのセッション |

## Style

A state is a short noun, as 「未実行」「未配信」「未送信」「配信待ち」「実行不可」「開始失敗」, and
never a form in 〜されず or 〜できず. A reason stands after the state as one more fact, with the
separator of facts between them (`未送信 | タスク終了済み`).

**Separators and symbols** are the same in every language (`web/AGENTS.md`, "Text the UI shows"):
`·` only inside a task's name (「review · gamma」); facts in one row are
separated by 「 | 」; 「→」 only for "changed to" or "then", never a link or a
button; ✓ ✕ ◌ only, always next to a word.

**Facts, not narration.** The UI states facts about the run. It never narrates
what the monitor or contraagent does or will do, and never addresses the
reader with what they can do: no 「〜します」「〜しません」「〜させます」
「〜できます」「〜してください」「〜のためです」 about the system. Use a state,
a count, a cause or a value: 「実行不可: 入力 out/review/zeta.json がありません（review ·
zeta が未完了）」「トランスクリプトなし」「修正依頼 2 回」. How the system works
belongs in the documentation. A tooltip may define a term in a short noun
phrase or add a fact about this item, never a policy.

**Nothing obvious, no lists of absences.** Do not state what follows from the
item's kind (a Python task is defined in code), and do not list what it lacks
(「プラグイン、ロール、プロンプトなし」). Show what it has.

Write the Japanese a software engineer uses every day in tools, logs and
technical documentation, as if written from scratch, not translated from the
English. When in doubt, pick the word a Japanese engineer would type in a
review comment or a commit message.

- **No literal translation.** Translate what the English means, not its words
  or sentence structure. Reorder, split or merge clauses freely. Drop English
  habits that read oddly in Japanese (stacked nouns, "the ... of the ...",
  pronouns like "it" and "its", "you").
- **No uncommon kanji compounds.** Use the words engineers use in Japanese
  documentation and UIs. Prefer 「〜を確認する」 to 「〜を検証済とする」,
  「まだありません」 to 「未存在」, 「止まった」 to 「停止状態となった」. A plain
  phrase is better than a compact but stiff 漢語.
- **No metaphors.** Say literally what happens. Where the English uses an
  image ("at a glance", "lands", "walks its chain", "the tail"), write the
  plain fact (「一覧で」, 「届いた」, 「順に切り替える」, 「末尾」).
- Labels, headings, tab and column names are short nouns or noun phrases, no 。.
- Sentences (empty states, tooltips, notes) use です・ます and end with 。 when
  the English ends with a full stop.
- Keep `code` spans, identifiers, file names and `<x .../>` placeholders exactly
  as they are; put Japanese particles around them naturally.

## Themes

The settings behind the header's button: the theme and the language. A theme's
own name stays as it is, in every language: contraagent Dark, contraagent Light, GitHub Dark, GitHub Light, One
Dark, Nord.

| English (UI) | 日本語 |
|---|---|
| Settings (the header's button, and the panel it opens) | 設定 |
| Theme (the list of themes in the settings; a screen reader's name for it) | テーマ |
| System (the theme follows the system's colour scheme) | システム設定に合わせる |
| High contrast | ハイコントラスト |
| Editor themes (the group of themes from code editors) | エディタのテーマ |
