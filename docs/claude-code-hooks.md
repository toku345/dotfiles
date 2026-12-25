# Claude Code Hooks

このリポジトリの検証ループ用 hook スクリプト群と、その配線方法・トラブルシューティングをまとめる。AGENTS.md の "Claude Code Hooks" セクションから移設したリファレンスドキュメント。

## 配置原則

- **runtime の入口**: `.claude/hooks/` と `.codex/hooks/` に置き、Stop の共通処理は `scripts/hooks/verify-on-stop-common.sh` に置く (プロジェクト共有 asset)
- **配線**: 検証ループ用の hook (verify-on-stop / fish-syntax-check) は `.claude/settings.local.json` (gitignored / machine-local) で行う。hook 実行は machine-specific 依存 (bats / shellcheck / fish) を持つため local 限定とする。共有配線への移行は #542 で扱う
- **user-global の hook**: `~/.claude/hooks/pin-gh-repo.sh` (SessionStart) は、この文書の検証ループとは別で、`private_dot_claude/settings.json` で全プロジェクトに配線する。`gh-here` が読む repo を開始時に固定する。詳細は [ADR 0002](adr/0002-claude-code-sandbox-gh-investigation.md)
- **例外**: [co-dev 引き渡し検査](#co-dev-引き渡し検査) だけは `.claude/settings.json` (git 管理) で共有配線し、本体も `scripts/hooks/` ではなく各 runtime の `hooks/` に置く

各スクリプトは対象ツール (bats / shellcheck / fish) が未インストールの環境では no-op で抜けるため、複数マシンで安全に共有できる。

## 提供されている hooks

### `.claude/hooks/verify-on-stop.sh`

Stop event hook。`git diff HEAD` と untracked を走査し、`tests/bats/`・`dot_local/bin/executable_*`・`.chezmoiscripts/*.sh`・`.claude/hooks/*.sh`・`.codex/hooks/*.sh`・`scripts/hooks/*.sh`・`dot_local/lib/**/*.sh`・`*.fish` のいずれかが変更されている時のみ対応する gate (shellcheck / `fish -n`) を実行する。

- **Bats suite と補助スクリプトは hook 自身が実行しない**: Stop は turn 終了時に自動発火し、通常のツール呼び出しの permission / sandbox を経由しない。検証はエージェントが最終報告前に `bats tests/bats/` を通常コマンドとして実行する。
- **Bats は非ブロッキング通知**: `tests/bats/` の変更 (追跡済み・未追跡・削除を含む) と Bats の存在を検出した場合、通常の終了許可経路で stdout に `systemMessage` だけを持つ JSON を出し、exit 0 で終わる。追加ターンは要求せず、テスト成否も判定しない。条件を満たす Stop ごとに短い通知を表示し、receipt・通知 counter・重複抑制の状態は作らない。Bats 未インストール時は従来の skip 診断のみを出す。
- **実行する検査の挙動は維持する**: ShellCheck / `fish -n` の失敗は exit 2 + stderr で返し、検査 counter `stop-hook-block-count.<repo-key>` で連続 3 回までブロックする。上限時は検査前に counter を削除して自動許可する。counter を保存できない場合は検査失敗を診断に残して fail open とする。これらの経路や Git enumeration 失敗を通知が上書きすることはない。

最終報告には変更内容、検証コマンドと範囲、結果、skip / 未実行の理由、commit / push 状態、残作業を残す。ユーザー向けの Stop 通知は、エージェントに検証を実行させたり、作成済みの最終報告を修正させたりする仕組みではない。hook の exit 0 は Bats 成功を意味しない。

通知形式は [Codex の共通出力仕様](https://learn.chatgpt.com/docs/hooks#common-output-fields) と [Claude Code の JSON 出力仕様](https://code.claude.com/docs/en/hooks#json-output) に従う。自動テストによる JSON / exit code の確認と、各 runtime の実際の通知表示・追加ターンの有無の確認は区別する。

Stop の共通処理は両 runtime の入口から読み込む。Claude は `CLAUDE_PROJECT_DIR` (未設定なら cwd)、Codex は cwd の Git toplevel を project root とする。検査状態はそれぞれ `claude/project-hooks/` と `codex/project-hooks/` に保持する。stdin は読み捨て、通知用の会話解析は行わない。

旧 `stop-hook-bats-reminder-count.<repo-key>` は存在していても読み書き・自動削除しない。移行処理は不要であり、残存ファイルや不正な値が通知や検査に影響することはない。必要な場合だけ下記の手順で旧 reminder ファイルを清掃する。

CI の ShellCheck は `scripts/hooks/lint-shell-all.sh` で全対象を検査し、Stop は変更対象だけを検査する。両方とも shebang のない hook・共通 helper・Bats helper を検査対象とする。Stop は Bats と補助スクリプトを実行しない。共通回帰 assertion は `tests/bats/test_helper_hooks.bash` に置き、両 runtime suite から各入口を通して検証する。

### `.claude/hooks/fish-syntax-check.sh`

PostToolUse `Edit|Write` hook。編集対象が `*.fish` の時だけ `fish -n` を実行し、構文エラー時は `decision: block` JSON を返す。

### co-dev 引き渡し検査

このリポジトリの Claude Code で使える任意の検査です。Codex 版 ([docs/codex.md](codex.md#dotfiles-の-co-dev-引き渡し検査)) と同じ内容の `.claude/hooks/co-dev-handoff.py` を `--runtime claude` で起動し、合図・記録形式・表示は Codex と共通です。

着手時に使うことを合意し、準備が整ったらユーザーが `co-dev 引き渡し` と入力します。エージェントはそのターンで引き渡し前の確認を行い、最終応答に利用例の試行結果を記録します。hook は必須項目がなければ一度だけ補足を求めます。検査を取り消すには、実行中のターンへの追加入力として `co-dev 引き渡し中止` を送ります。ターンそのものを中断する場合は Esc を使います。

最後の hook 表示が `記録を確認（判定）` なら、記録の項目が揃っています。期待との照合はエージェントが行い、引き渡しの合意はユーザーが行います。hook の `PATH` に `python3` がない場合は検査を省略します。中断・hook の未承認・本体ファイルの欠落などで確認表示がなければ、記録の検査は未確認です。

- **ターンの識別**: Claude Code の hook 入力には `turn_id` がないため `prompt_id` を使う。Claude Code 2.1.337 の実測で、UserPromptSubmit・Stop・Stop hook による再開後の Stop・実行中の追加入力が同じ `prompt_id` を持ち、次の入力で新しい値になることを確認した
- **配線**: `.claude/settings.json` の UserPromptSubmit / Stop。対話型では workspace trust の承認後に有効になる。`claude -p` や SDK でも起動するが、合図と完全一致する入力以外では何もしない
- **本体の置き場所**: `.claude/hooks/co-dev-handoff.py` と `.codex/hooks/co-dev-handoff.py` に同じ内容を置き、各 runtime は自分の側だけを起動する。hook は sandbox 外で動くが、どちらの sandbox も書き込みを防ぐのは自分の `hooks/` だけで、1 か所にまとめると必ず一方から書き換えられるため。変更するときは両方を同時に更新する。一致は `tests/hooks/test_co_dev_handoff.py` で検査する
- **本体や引数に問題があるとき**: 本体がないコミットへ移った場合や配線の引数が誤っている場合は、理由を stderr に出して exit 1 で終わる。exit 2 はブロックになり、全プロンプトが拒否されるため使わない
- **導入前の確認**: `.claude/settings.json` は以前 gitignore されていた (#286)。Git は ignore 対象の既存ファイルを警告なしで上書きするので、取り込む前に各端末で中身を確かめ、端末固有の設定が残っていれば退避する。`git fetch` の後に `git merge --ff-only --no-overwrite-ignore origin/main` を使うと、上書きになる場合は中断する。Linux sandbox が作った 0 バイトの placeholder なら削除してよい
- **残リスク**: もう一方の runtime の本体と配線は書き換えられる (Claude Code の sandbox から `.codex/`、Codex の sandbox から `.claude/`)。既存の hook と同じ構造で、変更は `git diff` に現れる。検証ループ用 hook が読み込む `scripts/hooks/verify-on-stop-common.sh` の置き場所は #542 で検討する

## 配線方法

検証ループ用の hook は `.claude/settings.local.json` に以下を追加 (既存キーは保持)。co-dev 引き渡し検査は `.claude/settings.json` で配線済みなので追加しない:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "PATH=\"/opt/homebrew/opt/bash/bin:/usr/local/opt/bash/bin:/home/linuxbrew/.linuxbrew/opt/bash/bin:$PATH\" \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/verify-on-stop.sh",
            "timeout": 300
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          {
            "type": "command",
            "command": "PATH=\"/opt/homebrew/opt/bash/bin:/usr/local/opt/bash/bin:/home/linuxbrew/.linuxbrew/opt/bash/bin:$PATH\" \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/fish-syntax-check.sh",
            "timeout": 15
          }
        ]
      }
    ]
  }
}
```

## トラブルシューティング

- **Stop hook の検査 counter を手動リセットする**: repo root で `repo_key=$(printf '%s' "$(pwd -P)" | cksum | awk '{print $1}')` を計算し、Claude は `rm -f "${XDG_STATE_HOME:-$HOME/.local/state}/claude/project-hooks/stop-hook-block-count.$repo_key"`、Codex は同じパスの `claude` を `codex` に置き換えて実行する。Bats 通知のためにこの検査 counter をリセットする必要はない。
- **旧 Bats reminder ファイルを任意清掃する**: 同じ repo key を使い、Claude は `rm -f "${XDG_STATE_HOME:-$HOME/.local/state}/claude/project-hooks/stop-hook-bats-reminder-count.$repo_key"`、Codex は `claude` を `codex` に置き換える。ワイルドカードやディレクトリの再帰削除を使わず、検査側 counter を残す。旧パスがディレクトリなら削除を強行せず、そのまま残してよい。これらの例は `HOME` が絶対パスで、`XDG_STATE_HOME` が未設定または絶対パスの場合。相対 `XDG_STATE_HOME` は hook が無視するため、清掃時も `$HOME/.local/state` を使う。
- **hook が動かない**: Claude Code 起動後 `/hooks` で読み込み状態を確認
- **bats が macOS で pass / Ubuntu CI で fail する**: `bats-docker-parity-runner` subagent を呼び出して Docker Ubuntu 24.04 で再走させる
