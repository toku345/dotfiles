# Codex 設定の管理方針

このリポジトリでは `~/.codex` を丸ごと管理しない。

Codex / Claude Code の共通の停止点、自動審査と人の合意の違い、sandbox 例外の棚卸し、管理外ルールの清掃案は [permission 方針](agent-permissions.md) を参照。

設計判断 (per-key pin/seed/free と `modify_` script) の詳細は [ADR 0037](adr/0037-codex-config-per-key-policy.md) を参照。ADR 0024 の 3-file 構成と hash gate は ADR 0037 が置き換えた。

## codex-fugu の廃止

codex-fugu（Sakana API を使う、分離した Codex 環境）は repo の管理対象から外した。通常版の `~/.codex`、`policy.toml`、`cx`、review profile はそのまま残る。廃止の記録は [ADR 0038](adr/0038-fugu-home-config-policy.md)、[ADR 0039](adr/0039-fugu-static-user-files.md)、[ADR 0040](adr/0040-codex-launch-entry-points.md) の Status にある。

`chezmoi apply` は、source から消した `~/.codex-fugu` を消さない。このディレクトリにはセッションと履歴がある。次の apply が消すのは、`.chezmoiremove` に載せた `~/.local/bin/codex-fugu` だけである。

公式のアンインストーラーはそのまま実行しない。記録上、`~/.local/bin/codex-fugu` を消すことがある。使う場合は、先に内容と対象の HOME を確かめる。

### 手元の片付け

この手順はマージ後、必要な端末で本人が行う。削除の直前に中身を確かめる。このリポジトリの変更だけでは実行しない。

1. codex-fugu のセッションと、専用 HOME を使うプロセスをすべて終了する。
2. 残すものを決める。`~/.codex-fugu` には `sessions/`、`history.jsonl`、`memories/`、Memory などの SQLite、`rules/default.rules`、`skills/`、`backups/` がある。残すものは、プロセスの終了後に退避する。`.env` は退避先に含めない。
3. Sakana の API キーを今後どこでも使わないなら、提供元で失効させる。ファイルを消してもキーは失効しない。
4. この廃止を含む chezmoi source に切り替える。古い source で apply すると、ラッパーが再び配置される。opt-in が有効な古い source では、`~/.codex-fugu` の管理対象ファイルも作り直される。
5. `~/.local/bin/codex-fugu` は `.chezmoiremove` にある。次の `chezmoi apply` がこのファイルを消す。`~/.codex-fugu` は自動では消さない。消す場合は、中の `AGENTS.md`、`agents`、`rules/managed.rules` が `~/.codex` への symlink であることを先に確かめる。リンクだけを外し、リンク先の通常版のファイルは消さない。`agents/` のように末尾に `/` を付けない。
6. 分離前の環境の残りが `~/.codex` にあれば片付ける。`~/.codex` 自体は消さない。
   - `config.toml` の `# >>> fugu:… >>>` から `# <<< fugu:… <<<` までのブロックと、不要になった Fugu clone の `[projects."…"]`。先に、ほかの設定がその provider を使っていないことを確かめる。このブロックは `chezmoi apply` では消えない。
   - `fugu.config.toml`、`fugu.json`、`.fugu/`
   - `.env` の `SAKANA_API_KEY` の行だけ。ほかのキーは残す。値を表示したりログに残したりしない。
7. `~/.config/chezmoi/chezmoi.toml` の `codexFugu` を消す。`.chezmoi.toml.tmpl` からプロンプトを外したので、`chezmoi init` で config file を再生成する。
8. Fugu の clone が不要なら、未コミットや未 push の変更がないことを確かめてから消す。

## 管理するもの

- `dot_agents/skills/teach/` -> `~/.agents/skills/teach/`（明示的な `$teach` で実装の仕組みと設計背景を調べる。Claude Code の `~/.claude/skills/teach/` は同じ正本から生成し、`/teach` で使う。参照元・著作者・改変内容は [source.md](../dot_agents/skills/teach/references/source.md)、MIT 全文は [LICENSE](../dot_agents/skills/teach/LICENSE)）

- `dot_agents/skills/plan-review-handoff/` -> `~/.agents/skills/plan-review-handoff/`（[人が編集する計画レビュー](plan-review-handoff.md)の共通入口と手順）
- `private_dot_codex/AGENTS.md` -> `~/.codex/AGENTS.md`
- `private_dot_codex/modify_private_config.toml` -> `~/.codex/config.toml` の per-key 更新（chezmoi の `modify_` target）
- `private_dot_codex/private_review.config.toml` -> `~/.codex/review.config.toml`
- `private_dot_codex/private_review_deep.config.toml` -> `~/.codex/review_deep.config.toml`
- `private_dot_codex/private_review_audit.config.toml` -> `~/.codex/review_audit.config.toml`
- `private_dot_codex/private_quick.config.toml` -> `~/.codex/quick.config.toml`（`cx quick`）
- `private_dot_codex/private_work.config.toml` -> `~/.codex/work.config.toml`（`cx work`）
- `private_dot_codex/rules/managed.rules` -> `~/.codex/rules/managed.rules`
- `dot_local/bin/executable_cx` -> `~/.local/bin/cx`

## 管理しないもの

- `~/.codex/auth.json`
- `~/.codex/history.jsonl`
- `~/.codex/sessions/`
- `~/.codex/state_*.sqlite`
- `~/.codex/logs_*.sqlite*`
- `~/.codex/cache/`
- `~/.codex/rules/default.rules` (Codex UI が更新する user-local allow rules)
- `~/.codex/config.toml` の `free` キー: `plugins` / `mcp_servers` / `projects` / `notice` / `hooks.state` / `notify` / `service_tier` / `sandbox_workspace_write.writable_roots`

## 運用

`~/.codex/config.toml` は chezmoi の `modify_` target として管理する。`private_dot_codex/modify_private_config.toml` は stdin の live TOML を、同じ source checkout 内の Python 更新処理へ渡す。結果の検証が成功した場合だけ chezmoi が書き戻す。

### 初回準備・依存更新

Homebrew で uv を用意し、初回の `status` / `diff` / `apply` **より前**に source directory で次を実行する（例は POSIX shell / Bash）。asdf の Python プラグインや Python のビルド依存は不要。

```sh
sh scripts/codex-config/setup.sh
```

setup は `scripts/codex-config/.python-version` の系列（現在は 3.14）を使う。初回だけ uv が Python を取得し、`${XDG_DATA_HOME:-$HOME/.local/share}/codex-config-policy/python` に配置する。専用 venv は同じ親ディレクトリの `venv` に置く。グローバルの PATH、asdf の選択、他用途の Python は変更しない。別プロジェクトの `.python-version` や activate 済み venv にも依存しない。

通常の再実行は既存 venv の Python を再利用し、`uv sync --locked --no-python-downloads` で依存だけを同期する。Python のパッチ版を自動更新せず、正常な venv を退避・再作成しない。依存更新が失敗したら、原因を解消して同じ setup を再実行する。この経路では依存の自動ロールバックは行わない。

TOML Kit は `pyproject.toml` と `uv.lock` で管理する。Dependabot の `uv` ecosystem による更新 PR を確認・取り込んだ後も、同じ setup を実行する。通常更新の cooldown は7日間で、セキュリティ更新は対象外。uv 本体は [Homebrew 更新手順](homebrew-update.md) で更新する。取得可能な Python の版は uv に組み込まれているため、新しいパッチを取得するには uv の更新が必要な場合がある。

通常の `status` / `diff` / `apply` は専用 venv を直接使い、uv の呼び出し・通信・依存導入はしない。環境がない、または TOML Kit の版が lock と異なる場合は停止して setup を案内する。

### GitHub plugin の初回導入

plugin は端末ごとの local-only 設定として管理する。このリポジトリの policy は GitHub plugin を新規環境で自動的に有効化しない。既存の `plugins` 設定は、有効・無効の選択を含めて保持する。

GitHub plugin を使う場合は、Codex CLI を起動して `/plugins` を開き、GitHub を選択してインストールする。表示される接続・認証手順を完了し、新しいセッションを開始して利用する。詳細は [公式の plugin 導入手順](https://learn.chatgpt.com/docs/plugins#install-and-use-a-plugin) を参照する。

### Python の更新・既存環境からの移行

Python の最新パッチへの更新、外部 Python を使う旧 venv からの移行、壊れた venv の再作成には次を使う。

```sh
sh scripts/codex-config/setup.sh --upgrade-python
```

uv は宣言された系列内の最新パッチを専用ディレクトリに取得する。選択した interpreter が変わる、または既存 venv の Python が起動不能な場合だけ、旧 venv を `venv.backup` に退避して元の配置先で再作成する。Python が同じで venv も正常なら依存同期だけを行う。通常の setup は、外部 Python・異なる系列・起動不能を検出しても黙って切り替えず、この更新コマンドを案内する。

新しい Python の取得・起動確認は退避前に行う。再作成後の interpreter・依存・設定更新処理の検証が成功したら退避 venv を削除する。再作成・検証の失敗や捕捉可能な中断では旧 venv を元の場所へ戻し、非ゼロ終了する。Python 本体の旧版は自動削除しない。

復元するのは旧 venv の内容であり、ソースの lock が変更済みの場合や旧環境が元から壊れていた場合に、modifier の動作まで復旧するとは限らない。setup と `chezmoi status/diff/apply` は並行実行しない。

CI・互換性検証では `sh scripts/codex-config/setup.sh /absolute/path/to/python` も使える。この経路は Python 3.11 以上を受け付け、Python を取得しない。既存 venv と interpreter が異なる場合は停止するため、別の XDG ディレクトリで検証する。`--upgrade-python` との併用はできない。

### 強制終了後の復旧

setup 同士の二重実行は `setup.lock` ディレクトリで拒否する。強制終了で残ったロック・退避データは自動削除しない。

1. setup が動いていないことを確認する。
2. エラーに表示された専用ディレクトリの `venv` と `venv.backup` を確認する。退避があれば、作成途中の `venv` を別名へ移して保護し、`venv.backup` を元の `venv` へ戻す。退避した位置では venv を実行しない。
3. 復元が済んだら空の `setup.lock` を `rmdir` で除去し、setup を再実行する。旧環境が壊れている、または移行が必要なら `--upgrade-python` を付ける。

復元自体に失敗した場合も両方のパスとロックを残す。内容を確認する前に削除しない。

### 設定の変更

- 編集先は `scripts/codex-config/policy.toml`（通常版 `~/.codex/config.toml`）。`[pin]` / `[pin.features]` 等は毎回再適用する値、`[seed]` は未設定時だけ投入する初期値。宣言されていないキーは、次項の移行対象を除き free。
- サブエージェントは `agents.enabled = true` を pin する。非推奨の `features.multi_agent` は、この pin があるポリシーで apply のたびに除去する。既存値は bool の場合だけ移行し、型不正や installer 管理ブロックの変更が必要な場合はエラーにする。警告が残る場合は `/daemon` からバックグラウンドサーバーを再起動する。
- seed の現在値が宣言と異なる場合は保持し、stderr にキー名だけ警告する。宣言値が現在値とは限らない。
- 通常版は `model = "gpt-6.3-astra"` / `model_reasoning_effort = "medium"` / `plan_mode_reasoning_effort = "xhigh"` を pin とする。起動設定を端末間で揃え、計画時の検討を重視するため、Codex 側のデフォルト追従から明示設定へ変更した。TUI で保存した異なる値も次回 apply で戻る。
- 反映は次節の対象限定 diff / dry-run・承認・apply の手順に従う。マージ前の worktree でも検証できる。hash gate・ACK・手動 merge は不要。
- 旧 baseline / hash state が残る場合は、内容を確認して `rm -f ~/.codex/config.chezmoi.toml ~/.codex/.baseline-hash` で削除する。

TOML Kit で構文を解析し、値と型で比較する。出力前に再解析し、pin の値、既存 seed と全 free キーの保持、installer のマーカーブロック不変性を確認する。構文不正・ポリシー衝突・構造衝突は非ゼロ終了し、stdout に部分的な設定を出さない。変更不要なら入力をそのまま返す。未設定の root キーはファイル先頭に追加し、installer が所有するブロックの内側へは入れない。コメントと配列の書式は保持するが、TOML Kit が一部の array-of-tables の配置を正規化するため、変更時のファイル全体のバイト一致は保証しない。

### 通常起動の設定を適用する

2026-10-01 の「root の3項目を削除してデフォルト追従へ切り替える」手順は旧方針。現在は手動削除せず、modifier で3項目を追加・置換する。Codex が設定を書き戻す可能性があるため、live apply は通常版の Codex セッションを閉じて別の端末で行う。

1. 使用する source directory または worktree の絶対パスを決める。chezmoi 評価前に、ルート `AGENTS.md` に従って生の Git 差分・関連する設定・テンプレート・modifier・hook をレビューし、source の絶対パス・HEAD・ファイルの内容と種類と権限の manifest を source 外へ記録する。未追跡ファイルと評価に必要な ignore 対象も含め、未確認のコードは評価しない。
2. Bash で source と対象を指定する。通常版の `config.toml` だけを更新する場合は、次の1ファイルを指定する。

   ```bash
   validation_source="/absolute/path/to/selected-source"
   validation_targets=("$HOME/.codex/config.toml")
   ```

   全プロファイルのモデルを更新する場合は、`cx` と5つの profile を同じ配列に追加する。ランチャーが quick／work の内容を照合するため、7ファイルをまとめて適用する。

   ```bash
   validation_targets+=(
     "$HOME/.local/bin/cx"
     "$HOME/.codex/quick.config.toml"
     "$HOME/.codex/work.config.toml"
     "$HOME/.codex/review.config.toml"
     "$HOME/.codex/review_deep.config.toml"
     "$HOME/.codex/review_audit.config.toml"
   )
   ```

   同じ source と対象で配置先・差分・dry-run を確認する。

   ```bash
   chezmoi --source "$validation_source" target-path "$validation_source/private_dot_codex/modify_private_config.toml"
   chezmoi --source "$validation_source" diff --exclude=scripts "${validation_targets[@]}"
   chezmoi --source "$validation_source" apply --dry-run --verbose --exclude=scripts "${validation_targets[@]}"
   ```

3. `validation_targets` の対象・差分・復元方法を示して live apply の明示承認を得る。配列に含まれる全対象の内容・権限・symlink・不存在状態を保存する。バックアップは機密設定を含むためアクセスを制限する。失敗時や検証状態を戻す場合は、同じ対象を保存した内容と権限・symlink 状態（元が不存在なら不存在）へ復元する。
4. apply 直前に source の絶対パス・HEAD・ファイル一覧・manifest を再照合する。変化があれば停止し、レビューと承認をやり直す。一致を確認してから適用し、設定を読み返して対象限定 diff が空であることを確認する。

   ```bash
   chezmoi --source "$validation_source" apply --verbose --exclude=scripts "${validation_targets[@]}"
   chezmoi --source "$validation_source" diff --exclude=scripts "${validation_targets[@]}"
   ```

5. 通常起動・`cx quick`・`cx work` は、明示上書きのない新規セッションで通常・Plan 各1ターンの実効モデルと effort を[起動入口の表](#ターミナルの起動入口-cx)と照合する。レビュー用の3入口は [review profile](#review-profile) の手順で確認する。自動テスト・live 適用・実行確認の結果は分けて報告し、検証状態を維持したか復元したかも記載する。apply の承認に PR のマージ承認は含まれない。

GPT-6.3 Astra の試用では、通常起動・`cx quick`・`cx work` の実行確認は日常利用時に行う。マージ前の試用中に旧設定の source から apply するとモデルが元に戻る。

pin は apply 時の再設定であり、起動時の強制ではない。profile・trusted project config・CLI 引数による明示上書きは引き続き利用できる。

### 隔離した検証

実端末の venv を更新しないよう、一時ディレクトリで依存を準備する。

```sh
policy_test_root=$(mktemp -d)
export UV_CACHE_DIR="$policy_test_root/cache"
XDG_DATA_HOME="$policy_test_root/data" sh scripts/codex-config/setup.sh
export CODEX_CONFIG_TEST_PYTHON="$policy_test_root/data/codex-config-policy/venv/bin/python"
"$CODEX_CONFIG_TEST_PYTHON" -B tests/codex/test_config_policy.py
"$CODEX_CONFIG_TEST_PYTHON" -B tests/codex/test_config_setup.py
bats tests/bats/test_codex_config_policy.bats
```

Python テストには `chezmoi` が必要。Bats は依存未準備を skip せず失敗として扱う。テスト内の HOME・XDG・chezmoi source/destination/state はすべて一時領域を使う。

## ターミナルの起動入口: `cx`

`dot_local/bin/executable_cx` を `~/.local/bin/cx` に配置する。既存の fish / Bash の PATH を使い、shell ごとの function は追加しない。

| 入口 | 選び方 | モデル | 通常モードの effort | Plan mode の effort |
| --- | --- | --- | --- | --- |
| `codex` | 通常の作業 | `gpt-6.3-astra` | `medium` | `xhigh` |
| `cx quick` | 方針・範囲・検証方法が明確で、やり直しやすい作業 | `gpt-6.3-astra` | `low` | `medium` |
| `cx work` | 不確実な作業、迷う場合 | `gpt-6.3-astra` | `high` | `xhigh` |

quick は変更行数の少なさや Fast モードを意味しない。Plan mode でも選択したモデルを使い、effort は profile の `plan_mode_reasoning_effort` から選ぶ。通常起動の Plan effort は共通設定で `xhigh` に固定する。profile 選択は Plan への切替ではない。`deep`、自動選択、自動昇格、独自の選択メニューは提供しない。

```bash
cx quick '確認済みの方針で修正して'
cx work 'Issue を確認して'
cx work resume <known-openai-session-id>
cx --help
```

選択した profile（`${CODEX_HOME:-$HOME/.codex}/<mode>.config.toml`）が `cx` の期待する管理内容とバイト単位で一致しない場合、Codex を起動せず exit 1 で停止する。先頭の sentinel は `# CX_PROFILE_quick_V1` / `# CX_PROFILE_work_V1`。`V1` は形式の版であり、モデル変更だけでは更新しない。sentinel が一致していても、古いモデル・effort、キー欠落・追加、空白・コメント・改行の変更を拒否する。管理内容は sentinel と3項目を空行なし・LF・末尾改行1つで記載する。

配置ファイルは `grep` と `cmp` に直接渡し、変数への読み込みで末尾改行や NUL を失わないようにする。repo 側の `verify_pr_review_bundle.py` も `read_bytes()` で正規形式を確認し、launcher テストは実際の管理元ファイルで起動スクリプトとの一致を確認する。モデル・effort を見直す場合は profile と `cx` の期待値を同じ変更で更新する。help は同じ期待値定義からモデル ID と effort を表示する。

不一致時の復旧は main への merge 後に、起動スクリプトと両 profile をまとめて適用する。

```bash
chezmoi apply -v "$HOME/.local/bin/cx" "$HOME/.codex/quick.config.toml" "$HOME/.codex/work.config.toml"
```

非標準の `CODEX_HOME` を指定する場合は、そのディレクトリにも適用済みの両 profile を同一内容で配置する。chezmoi の通常の配置先は `~/.codex` なので、`apply` だけでは別ディレクトリの profile は更新されない。profile の手編集による変更は起動前チェックで拒否する。意図的な上書きには project config や `cx quick -c 'model_reasoning_effort="high"'` などの明示引数を使う。

`codex` / `grep` / `cmp` が PATH に無い場合は exit 127。読み取り・比較の失敗も exit 1 として診断し、Codex を起動しない。help はこれらのコマンドや profile の配置を必要としない。

対応対象は対話起動・初期プロンプト・同じ provider の既知のセッションIDによる resume。picker / `--last` は未検証で、provider が同じとは仮定しない。provider 間の履歴移行や自動引き継ぎは行わない。

### 設定レイヤーと対応範囲

quick / work profile は `model` / `model_reasoning_effort` / `plan_mode_reasoning_effort` の 3 key だけを持つ。独立環境ではなく、同じ `CODEX_HOME` の共通設定・認証・履歴を利用する。既存 review profile と同じ直接管理方式なので、config policy（`policy.toml`）の対象ではない。

関係する優先順位は共通設定 → 選択 profile → trusted project config → CLI override。`cx` は profile を選ぶだけで、project の model / effort や明示的な Codex 引数による上書きを防がない。`cf` のような別ランチャーは作らない。codex-fugu は廃止した。後始末は [codex-fugu の廃止](#codex-fugu-の廃止) を参照する。

## local-only とする section

- `[projects."..."]`
- `[mcp_servers.*]`
- `[notice.*]`
- `[plugins.*]`
- `[marketplaces.*]`
- `[desktop]`

必要に応じて、ローカル provider や一時的な実験設定も `~/.codex/config.toml` 側にのみ置く。

## 実験的コンテキスト管理

長い対話で制約や設計判断の理由を保持する機能を試すため、以下を `pin` に含めている。[公式設定リファレンス](https://learn.chatgpt.com/docs/config-file/config-reference) ではこの機能を現在利用不可としている（2026-11-18 確認）。

```toml
[features.context_management]
experimental_mode = true
```

2026-09-12 時点の手順では、[公式 changelog](https://learn.chatgpt.com/docs/changelog) に記載された Codex CLI 0.154.0 を確認対象とし、ChatGPT でサインインして `codex --model gpt-6-astra` で新規タスクを開く想定だった。実機での機能動作は未検証だった。

この設定を一時的に無効化するには、live の同じキーを `false` にして新規タスクを開始する。次回 `chezmoi apply` で pin の `true` に戻る。全端末で無効にする場合は pin を `false` に変更して適用する。 [Codex の設定手順](https://learn.chatgpt.com/docs/config-file/config-basic)

## 人が編集する計画レビュー

`$plan-review-handoff` に `prepare` / `review` / `assess` と対象を添えると、相手向け依頼文の準備、受け取った計画のレビュー、元の作成元での指摘の採否判断を行う。[共通手順と依頼文](plan-review-handoff.md)を参照。

Codex の入口は `~/.agents/skills/plan-review-handoff/` に配置する。Claude Code の入口と手順は同じ正本から生成する。対象環境・実際に確認した読み込み・未検証範囲は [Issue #418](https://github.com/toku345/dotfiles/issues/418)に分けて記録する。既存の `~/.codex/skills/` は移行しない。

## teachとco-devの使い分け

振る舞いの正本は [teach](../dot_agents/skills/teach/SKILL.md) の「Working with co-dev」と [co-dev](../dot_agents/skills/co-dev/SKILL.md) の「teachとの併用」に置く。co-devの停止点は会話上の手順であり、権限や承認UIを追加する機能ではない。通常の操作権限・承認要件は引き続き適用する。

CIのtemplate検証はincludeの解決・構文、Bats（`tests/bats/test_claude_skill_wrappers.bats`）はClaude Code用wrapperの網羅性と`disable-model-invocation`の注入、Security Checksはsecretや設定の静的検査を確認する。クイズのタイミングや承認との区別など、モデルの対話上の遵守は保証しない。実環境では、対象sourceと配置内容を確認してから、Codex・Claude Codeそれぞれの新規セッションで次を確認する（live applyは[AGENTS.md](../AGENTS.md#chezmoi-operations)の別途承認手順に従う）。

- teach単独：コード説明と追加質問に応じ、クイズ・コード変更・開発承認要求がない。
- co-dev単独：実装前の1問と補足後に着手合意を扱い、回答だけで着手しない。
- 併用：説明中の質問にクイズを追加せず、実装直前だけ1問を出す。正解だけで着手せず、承認後の同じ範囲の追加説明では停止点を繰り返さない。重要な方針変更では再合意し、引き渡し前にはクイズを出さない。
- Codexの明示起動設定とClaude Codeの呼び出し・配置を別々に確認する。片方の成功をもう片方の動作保証にしない。

### dotfiles の co-dev 引き渡し検査

このリポジトリの対話型 Codex で使える任意の検査です。着手時に使うことを合意し、準備が整ったらユーザーが `co-dev 引き渡し` と入力します。エージェントはそのターンで引き渡し前の確認を行い、最終応答に利用例の試行結果を記録します。hook は必須項目がなければ一度だけ補足を求めます。

検査を取り消すには、実行中のターンへの追加入力として `co-dev 引き渡し中止` を送ります。ターンそのものを中断する場合は Esc を使います。

最後の hook 表示が `記録を確認（判定）` なら、記録の項目が揃っています。期待との照合はエージェントが行い、引き渡しの合意はユーザーが行います。初回と hook の変更後は `/hooks` でこのプロジェクトの hook を確認します。hook の `PATH` に `python3` がない場合は検査を省略します。中断・hook の未承認などで確認表示がなければ、記録の検査は未確認です。検査本体は `.codex/hooks/co-dev-handoff.py` です。Claude Code でも、同じ内容の `.claude/hooks/co-dev-handoff.py` で同じ検査を使えます ([docs/claude-code-hooks.md](claude-code-hooks.md#co-dev-引き渡し検査))。他のリポジトリでは通常の co-dev 手順を使います。

## cc-session-finder CLI

cc-session-finder は任意の手動導入ツール。dotfiles は CLI の導入・更新・version pin・再導入・MCP 登録を管理しない。必要な環境だけで利用者が [upstream の導入案内](https://github.com/jugyo/cc-session-finder) を確認し、版と導入方法を選ぶ。既存 binary、MCP 登録、履歴・索引は自動削除しない。共通の agent 指示や Skill は追加せず、必要なときに利用者が CLI の使用を明示する。

### 明示依頼での検索

以下は CLI 1.2.0 で確認した利用例。手動導入した版の `--help` を確認し、`finder` には実際の binary の絶対 path を指定する。shell 実行時は通常の承認手順に従う。

```sh
finder=/absolute/path/to/cc-session-finder
"$finder" sessions search '検索語' --limit 5
"$finder" sessions overview '検索結果のid'
"$finder" sessions messages '検索結果のid' --limit 5
"$finder" sessions search-messages '検索結果のid' '確認したい語句' --limit 5
```

検索はタイトル・本文等から候補を返す。overview は first/latest message 等の概要であり、会話全体の要約ではない。`messages --after <message_index>` で続きを参照でき、`search` の `next_cursor` は `sessions search --cursor <cursor>` に渡せる。必要なら `--cwd <absolute-path> --cwd-only` や `--since` / `--until` で絞る。

評価時の upstream では `sessions` は MCP-shaped query の **debug harness** と位置づけられていた。手動で導入・更新した版で同じ操作が使えるとは保証しない。検索時の索引更新に失敗しても、stderr に警告を出して古い索引を検索し、終了コード 0 を返す場合がある。終了コード 0 や検索 0 件だけでは、最新ログを検索できた証拠にしない。`--no-update` は索引コピー等の意図的な読み取りに限って使う。

対象はその端末の `~/.claude/projects` と `~/.codex` にあるログ・state DB、および既存のローカル索引であり、端末間同期は行わない。評価時の版は tool process の HOME を基準にこれらを解決していた。手動導入版でも既定以外の home が自動的に対象になるとは扱わず、対象を確認する。元ログが消えて索引だけに残る archive もある。`prune` / `--reset` はその内容を失い得るため、通常の検索・移行・復旧の第一手には使わない。会話本文や索引は公開 Issue / PR に転載しない。

### 既存端末の MCP 登録を移行する

既存登録の整理は端末ごとの任意の手動操作。source の変更だけでは既存登録は消えない。Codex の `mcp_servers` は引き続き config policy の `free` キーなので、今回も自動削除されない。CLI、元ログ、索引は保持する。live apply と登録解除は別途承認を得て行い、単に検証するために merge を必須としない。

端末ごとに次のチェックリストを使う。文書やコードの完成を、全端末の移行完了と混同しない。

- [ ] 対象端末で実際に使用する chezmoi source / HEAD を確認し、旧 cc-session-finder setup script を含まない版へ同期する。旧 source からの apply は再導入・再登録を起こし得る。worktree を使う場合は source を明示する。live apply を行う場合は [AGENTS.md](../AGENTS.md#chezmoi-operations) に従い別途承認を得る。source script の廃止を確認するためだけの live apply は不要。
- [ ] 実行 binary の path と各 client の home / scope / command / args / env 等を確認する。既定以外の project や custom home の登録を推測しない。不明な登録は解除せず確認待ちにする。
- [ ] 対象設定を permission / symlink 状態ごと私的に退避し、復元に必要な entry を記録する。credential を含む設定や backup をコミット・公開しない。
- [ ] 現行 CLI の help を確認して、対象 entry だけを解除する。既定 home / Claude user scope の例は次のとおり。project / custom home にそのまま適用しない。

  ```sh
  claude mcp remove cc-session-finder -s user
  codex mcp remove cc-session-finder
  ```

- [ ] 設定を読み返し、対象 entry の不在と無関係な設定の保持を確認する。client session を再起動し、明示依頼による CLI 検索を確認する。使用 source に自動登録処理が残っていないことを確認する。
- [ ] 対象端末について完了 / 未実施 / 未確認を記録する。実ログ、index/cache、binary は削除しない。

rollback は、記録した元の home / scope に対象 entry だけを戻す。既定 user scope で `args = ["mcp"]` だった場合の例は `claude mcp add --scope user cc-session-finder -- /recorded/absolute/path mcp` / `codex mcp add cc-session-finder -- /recorded/absolute/path mcp`。追加の args / env があった場合も元の値を復元する。設定全体を戻して無関係な変更を上書きせず、permission / symlink 状態を含めて読み返す。client を再起動する。再導入や索引 reset は不要。

## rules

`~/.codex/rules/default.rules` は Codex の承認 UI が書き換えるため chezmoi 管理しない。安全側の上書きが必要なものだけ `~/.codex/rules/managed.rules` で管理する。Codex は複数 rule を merge し最も制限的な decision を採用するため、`default.rules` に広い `allow` が追加されても `managed.rules` の `prompt` で外部副作用や履歴作成を再確認できる。この most-restrictive-wins は Codex CLI 0.142.0 で確認済み（`requirements.toml` に `allow` を書くと "Codex merges these rules with other config and uses the most restrictive result (use 'prompt' or 'forbidden')" で拒否される）。再検証は `strings (command -v codex) | grep 'most restrictive result'`。

現在 `managed.rules` では以下を prompt に戻す。

- `gh api graphql`: query と mutation を prefix rule だけでは区別できないため
- `git add`: secret や無関係ファイルの staging を避けるため
- `git commit`: 履歴作成と commit trailer の確認を挟むため（prefix match のため `-m` / `-F` / `--amend` / editor 形を一律 prompt。ただし `git -C <path> commit` のように subcommand 前に flag が入る形は prefix 不一致で対象外）

## status line

Codex CLI の TUI footer は `pin` で最小限の常時表示にする。

- `model-with-reasoning`
- `current-dir`
- `git-branch`
- `context-remaining`
- `five-hour-limit`
- `codex-version`
- `pull-request-number`
- `branch-changes`
- `run-state`
- `task-progress`

status line の項目ごとの色表示は `status_line_use_colors = true` で有効にする。

`used-tokens` は長時間セッションの診断には有用だが、常時表示ではノイズになりやすいため `pin` には入れない。必要な時は `/status` または `/statusline` で確認する。

## review profile

レビュー用の3つの profile は chezmoi で直接管理する。GPT-6.3 Astra に揃え、用途に応じて reasoning effort を変える。

- `review.config.toml`: `gpt-6.3-astra` / `medium`
- `review_deep.config.toml`: `gpt-6.3-astra` / `high`
- `review_audit.config.toml`: `gpt-6.3-astra` / `xhigh`

これらの profile は `agents.enabled = true` でサブエージェントを有効にする。runtime はモデル名から推測せず、新規プロセスが公開する tool schema で V1/V2 の対応を確認する。`approval_policy = "on-request"`、`sandbox_workspace_write.network_access = false`、`features.network_proxy = true` は `~/.codex/config.toml` の `pin` から継承し、review profile 側では上書きしない。`~/.codex/config.toml` の local-only section は持たず、`~/.codex/<profile>.config.toml` として直接管理するため、profile の更新は pin/seed ポリシーの対象ではない。通常 session のポリシーは `scripts/codex-config/policy.toml` が管理する。`sandbox_mode` は各 review profile にも同じ値を明示する。static verifier は checked-in の継承構造を固定し、Codex CLI が実際に layer した値は isolated smoke の turn context で確認する。

multi-agent version は session 開始時に固定されるため、既存 session 内で model や profile を切り替えず、新しい Codex process として起動する。`$pr-review` は実際に公開された tool schema を検査し、V1/V2 のどちらにも対応する。

V2 scheduler は canonical `FINAL_ANSWER` に加え、明示的な `completed` または qualified retirement lifecycle evidence を要求する。qualified retirement は、成功した full-tree snapshot から canonical task が消え、かつ事前に running を観測済み、またはその canonical sender の有効 FINAL を記録済みの場合だけ成立する。退役が FINAL より先行した場合は60秒以内に FINAL が届かなければ fail-closed とし、running と有効 FINAL のどちらもない task の消失・error/interrupted・conflicting FINAL は許容しない。

レビューは Stage 1 の specialist 群、条件付き Stage 2 `code-simplifier`、Stage 3 `finding-verifier` の順に進む。Stage 3 は正規化済み Critical/Important 候補を1件ずつ同じ immutable scope と packet hash で検証し、`confirmed` / `refuted` / `needs-verification` のいずれかを返す。新しい finding の探索や severity の再分類は行わない。期待した candidate ID が欠落・重複した場合や結果 JSON が契約不一致の場合は partial aggregation せず fail-closed する。`confirmed` / `refuted` の citation は verdict 適用前に同梱 validator が immutable `HEAD_REF` の Git tree/blob へ照合し、path 不在・非通常ファイル・binary・行範囲外を fail-closed にする。current worktree は証拠境界に使わない。

```bash
codex exec --profile review -C <repo> '$pr-review --base <base>'
```

base を省略した auto-PR 経路では、`gh pr view` と fresh fetch をまず通常 sandbox で試す。sandbox/network policy や保護された `.git/FETCH_HEAD` に拒否された場合だけ、同一 command を approval 付きの scoped escalation で1回再試行する。profile 全体の network access や sandbox 権限は広げず、通常の Git/auth/ref error は昇格しない。offline または approval なしで実行する場合は immutable commit OID を `--base` に指定する。

checked-in の legacy V1 profile は置かない。

通常起動と `review` はモデルと effort が同じなので、読み込み漏れを検出するには検証用に複製した `CODEX_HOME` の共通 `model_reasoning_effort` だけを `low` にして3つの profile を試す。

runtime smoke は credentials と server-side model catalog に依存するため CI ではなく手動で行う。プロファイル名や終了コードだけで成功とせず、親子の実効モデル・effort・sandbox・承認設定と、実際の collaboration 呼び出し・結果受領・終了を確認する。存在しない profile でも既定値で起動する場合があるため、実効設定の不一致は検証失敗として扱う。merge 前は原則として isolated `CODEX_HOME` と `/tmp` の fixture を使う。実環境での検証が必要なら、ルート `AGENTS.md` の手順に従い、対象・source・復元方法を示して明示承認を得たうえで、マージ前でも対象限定の `chezmoi apply` を実行できる。apply・動作確認の承認は PR のマージ承認を含まない。

通常起動の effort は `medium`、Plan mode は `xhigh` とする。review profile は Plan effort を指定していないため、Plan mode に切り替えると共通設定の `xhigh` を継承する。通常モードのレビューでは各 profile の model / effort を使用する。専用 profile の置き換え検討は [Issue #420](https://github.com/toku345/dotfiles/issues/420) で扱う。

- `review`: 通常レビュー・dogfood iteration 用
- `review_deep`: 複雑な PR や main pre-merge review 用
- `review_audit`: security / release / cutover audit 用

`xhigh` の出力は自動修正キューではなく triage input として扱う。反復修正ループは通常 `medium` か `high` で 1-2 周に抑える。

## commit attribution

Codex CLI 0.131 系で `codex_git_commit` feature flag と `commit_attribution` config は削除された。ポリシー表ではこれらの削除済み config は扱わず、個人 preference として `~/.codex/AGENTS.md` に実行時の model ID を含む Co-authored-by trailer 指示を置く。

## 通知

macOS の desktop notification は今後の検討事項。`notify = [...]` は helper の存在や OS 差分に依存するため、`pin` として固定する前に template / opt-in / availability check の方針を決める。
