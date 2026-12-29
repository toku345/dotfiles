# toku345/dotfiles

toku345's dotfiles managed by chezmoi.

## Setup

Every machine runs the same bootstrap. The Codex CLI step is optional and
per machine.

### 1. Install prerequisites

- [chezmoi](https://www.chezmoi.io/install/)
- age, Bash 5+, and uv

   ```sh
   brew install age bash uv
   ```

   Managed tools such as `brew-reviewed-upgrade` and `ghostty-theme` require
   Homebrew Bash 5 or newer on both macOS and Linux. POSIX sh, pre-Homebrew
   bootstrap commands, and the OS login shell are outside this runtime policy.
   Linux uses apt and Linuxbrew; see [docs/linux-setup.md](docs/linux-setup.md).
   For existing machines, see [Bash runtime migration](docs/linux-setup.md#managed-bash-runtime).

### 2. Bootstrap the dotfiles

```sh
chezmoi init toku345
cd "$(chezmoi source-path)"
sh scripts/codex-config/setup.sh
DOTFILES_INSTALL_PACKAGES=1 chezmoi apply
```

新規端末でのみ、上のコマンドに `DOTFILES_INSTALL_PACKAGES=1` を付けます。通常は
未設定のままにしてください。初期導入後は [Homebrew 版 gh の確認](docs/mise.md#gh-の確認)を行います。既存端末では設定反映前に [gh の移行](docs/mise.md#gh-の移行)と[direnv からの移行](docs/mise.md#direnv-からの移行)
を確認してからシェル設定を反映してください。

`setup.sh` installs a dedicated Python with uv and prepares the locked config
dependencies before the first status/diff/apply; see
[runtime setup and updates](docs/codex.md#初回準備依存更新). The bootstrap above
installs the remaining packages, deploys the dotfiles, and applies the
`~/.codex/config.toml` per-key policy. A previously deployed
`~/.local/bin/codex-fugu` is removed by that apply. `~/.codex-fugu` is not.

For validation from a linked or unmerged worktree, explicitly select that source with `chezmoi --source <worktree-path>` for target-path resolution, diff, dry-run, apply, and read-back checks. Follow the canonical [Chezmoi Operations policy](AGENTS.md#chezmoi-operations), including review before evaluation and source-manifest verification. Live apply requires explicit approval, backup/restore planning, script exclusion unless separately approved, and read-back verification. Merge and live-apply approvals are separate; merging is not a prerequisite for validation. After `.chezmoi.toml.tmpl` changes, `chezmoi init` must be re-run to regenerate the config file.

### 3. Answer the per-machine prompts

`chezmoi init` asks these once per machine and stores the answers in
`~/.config/chezmoi/chezmoi.toml`. A stored answer is never asked again: to
change one, set the value in that file (or delete the key to be asked again)
and re-run `chezmoi init` so the config file is regenerated. `chezmoi init
--prompt` forces the questions and needs an interactive terminal.

| Key | Default | Enables |
| --- | --- | --- |
| `vpn_check` | no | VPN status in the starship prompt |

### 4. Install the Codex CLI (optional)

```sh
brew install codex          # or: npm install -g @openai/codex
codex login
```

`~/.codex/config.toml` is managed per key by
`scripts/codex-config/policy.toml` (pin / seed / free). `auth.json`, history,
and sessions are never managed; see [Codex 設定の管理方針](docs/codex.md).

### 5. Remove a leftover codex-fugu install

codex-fugu is no longer managed. Do this on a machine that still has it, after
you merge the retirement and switch to that source. Check the contents before
you delete anything. The full procedure is
[codex-fugu の廃止](docs/codex.md#codex-fugu-の廃止).

1. Stop every codex-fugu session and every process that uses `~/.codex-fugu`.
2. Decide what to keep. `~/.codex-fugu` holds `sessions/`, `history.jsonl`,
   `memories/`, Memory SQLite files, `rules/default.rules`,
   `skills/`, and `backups/`.
   Copy keepers out after the processes stop. Do not include `.env` in that copy.
3. Revoke the Sakana API key at the provider if you will not use it anywhere.
   Deleting the file does not revoke the key.
4. Switch chezmoi to the source that no longer contains codex-fugu. Applying an
   older source puts the wrapper back. An older source with the opt-in on also
   recreates the managed files under `~/.codex-fugu`.
5. The next `chezmoi apply` removes `~/.local/bin/codex-fugu` because that path
   is in `.chezmoiremove`. It does not remove `~/.codex-fugu`. If you delete
   that directory, `AGENTS.md`, `agents`, and `rules/managed.rules` inside it
   are symlinks to `~/.codex`. Unlink them without a trailing slash.
   `rm agents/` follows the symlink and can delete the normal Codex files.
6. Remove leftovers inside `~/.codex`. Do not delete `~/.codex` itself.
   - In `config.toml`, remove each `# >>> fugu:… >>>` … `# <<< fugu:… <<<`
     block and any Fugu clone `[projects."…"]` entry you no longer need.
     First check that nothing else uses that provider. `chezmoi apply` does
     not remove these blocks.
   - Remove `fugu.config.toml`, `fugu.json`, and `.fugu/`.
   - In `.env`, remove only the `SAKANA_API_KEY` line. Leave every other key.
     Do not print the value or write it to a log.
7. Remove `codexFugu` from `~/.config/chezmoi/chezmoi.toml`, then run
   `chezmoi init` so the config file is regenerated.
8. Delete a Fugu clone only after you confirm it has no uncommitted or
   unpushed changes.

Do not run the upstream uninstaller as-is. It has been recorded to delete
`~/.local/bin/codex-fugu`. If you use it, read it first and confirm which
`HOME` it targets.

### 6. Restore and updates

- Recovery needs GitHub access, 1Password access, and the `key.txt.age`
  password: [docs/backup-restore.md](docs/backup-restore.md).
- Update policy for Codex: [docs/codex.md](docs/codex.md).
- DSH を新規環境で使う: [時雨堂 fork のビルドと初回セットアップ](docs/dsh.md)。

## Additional Setup

### Herdr App layout (macOS)

管理している `bottom-tabs` レイアウトは、タブ行をターミナルの下に置きます。Herdr App 0.1.20 の `main` レイアウトの複製で、`work` 列の先頭にあったタブ行を末尾に移し、ターミナルの上に 8px の帯 `work-top` を置いています。`main` と同じくステータス行はなく、エージェント数は Agents の見出しに出ます。出荷版の `main` レイアウトは変更していません。

タブ行には、出荷版の `sheet-tabs` モッドを複製して上下を反転した `sheet-tabs-bottom` を使います。アクティブなタブはシートの下端からつながり、下側の角が丸くなります。ウィンドウボタン用の余白はタブ行に取りません。サイドバーを隠したとき、または現在のズームでサイドバーがウィンドウボタンより狭いとき（ズーム 1 未満で rail にしたときなど）は、ボタンがシートに重ならないよう、モッドが `work-top` を 46px に広げます。アクティブなタブにはホバー時の色を付けません（シートとつなぐ「足」の色とずれるため）。変更箇所には、`main.js` に `bottom:` コメントを付けています。

Herdr は複製を更新しません。Herdr を更新したら、`main` と `bottom-tabs.json`、出荷版の `sheet-tabs` と `sheet-tabs-bottom` をそれぞれ比べ（出荷版は `~/.config/herdr-app` から読む）、`bottom:` の変更を残したまま上流の変更を取り込みます。ノード id の `work-top`、`sheet-left-margin`、`sidebar`、`panel`、`panel-body` はレイアウトとモッドで共有しており、`tests/herdr-bottom-tabs.test.cjs` で確認しています。

Settings › Look には `main` と同じ設定項目（Pane gaps、Sidebar button、Space marks、Helpers）があります。Herdr は選択値を `settings.json` の `layouts.bottom-tabs` に保存しますが、`settings.json` は chezmoi で管理しているので、Settings で変えただけの値は次の `chezmoi apply` で戻ります。既定値と違う値を残すときは、管理元の `settings.json` にも書きます。また Settings で何かを変えると、Herdr は省略していた既定値も書き足します。これは `chezmoi diff` に差分として出ますが、`chezmoi apply` で戻しても見た目は変わりません。

`sheet-side` と `sheet-pane` モッドを使うため、Herdr App 0.1.19 以上が必要です。適用前に Herdr を更新してください。通常の `chezmoi apply` は `layouts/` を `mods/` より先に書くので、Herdr が一瞬だけ `sheet-tabs-bottom` の無い状態でレイアウトを読むことがあります。適用後に `herdr-app status` がレイアウトのエラーを出していたら、もう一度レイアウトを切り替えるか、Herdr を再起動してください。

dotfiles を適用したら、起動中の Herdr App でレイアウトを選びます。

```sh
herdr-app do layout.switch '{"name":"bottom-tabs"}'
```

標準のレイアウトに戻すときは、同じコマンドで `main` に切り替えます。選んだレイアウトや `shared.json` のほかの実行時の状態は各マシンに残り、chezmoi では管理しません。

ウィンドウの色はアクティブな Space の色に合わせて変わります。小さな `space-theme` モッドが、アクティブな Space が変わると `space-ansi1` から `space-ansi6` の 6 つのテーマのいずれかに切り替えます。出荷版のパネルは変更していないので、Herdr の更新を受け取れます。各テーマは組み込みの `moss` テーマを元に、`chrome`、`canvas`、`raised` の 3 色を Space の色（Space アイコンと同じ `ansi6` `#22a99a`、`ansi3` `#e3814f`、`ansi4` `#5b8def`、`ansi5` `#8b7cf6`、`ansi2` `#3fae6a`、`ansi1` `#d9649a`）へ 35% 寄せ、さらに黒へ 25% 寄せたものです。色相を保ったまま明度を下げています。ターミナルの色は `moss` のままです。ダークテーマだけを用意しています。

色は Herdr がローカルに持つ `space.colors` の割り当てに従います。16 進の色を選んだ Space と、アクティブな Space が無いウィンドウは、素の `moss` を使います。自動で割り当てられる 6 色は重複することがあり、色は Space の ID に結び付くので、作り直した Space や別のマシンでは色が変わることがあります。テーマピッカーで選んだテーマは、次に Space を切り替えるか、アプリを再起動するか、レイアウトを再読み込みするまで有効です。

テーマファイルは Herdr App 0.1.16 の `moss` の値を写したもので（0.1.20 でも変わっていない）、その後の `moss` の変更には追従しません。Herdr を更新したら、`moss` と 6 つのテーマを比べます。`chrome`、`canvas`、`raised` 以外の色はすべて一致し、この 3 色の元の値は `tests/herdr-space-themes.test.cjs` の `MOSS` と一致する必要があります。どちらかが違えば、`MOSS` を更新して 6 つのテーマを作り直します。色を読むには、`render` で `JSON.stringify(themes())` を throw する使い捨てのモッドのフォルダに対して `herdr-app check` を実行します。Herdr が解決した全テーマがエラーメッセージに出ます。選んだテーマは管理ファイルではなく Herdr 自身のレイアウトの状態に記録されます。色付けをやめるときは、レイアウトから `space-theme` ブロックを取り除くか、そのブロックの無い `main` に切り替えます（ターミナルは閉じません）。どちらの場合も最後の Space テーマが残るので、そのあとテーマピッカーで `moss` を選んでください。

`space-*` テーマ、`bottom-tabs` レイアウト、`sheet-tabs-bottom` モッドは、Herdr App の組み込みの `moss` テーマ、`main` レイアウト、`sheet-tabs` モッドから派生しています（[herdrdev/herdr-app](https://github.com/herdrdev/herdr-app)、Apache License 2.0）。`sheet-tabs-bottom` にはライセンスの写しを同梱し、変更したファイルには変更内容を書いています。

### Herdr App shortcuts (macOS)

タブの誤閉じを防ぐため `Cmd+W` を解除し、New Space を `Cmd+N` から `Cmd+Shift+N` に移します。タブを閉じるときは File → Close Tab を使います。キーマップは chezmoi では配布しません。Herdr はカスタマイズ済みのキーマップをアップデート後も保持するため、新しい既定の割り当ては更新後に確認します。

このリポジトリを開いた Claude Code や Codex CLI への依頼例：

> README の「Herdr App shortcuts」に従って、Herdr の初回キー設定を確認して。書き込む前に差分を見せて。

> README の「Herdr App shortcuts」に従って、更新後の既定ショートカットを確認して。衝突した箇所は聞いて、書き込む前に差分を見せて。

1. **対象を確認する。** `herdr-app --version` と、実際に動いている Herdr App が読む `keys.json` の絶対パスを確認する。通常は `~/.config/herdr-app/keys.json`。`HERDR_APP_HOME` や `XDG_CONFIG_HOME` の影響を受ける場合は、端末とアプリで同じ環境変数が見えると仮定しない。版やパスを特定できない、または設定を解釈できない場合は書き込まない。
2. **初回設定：** Herdr が生成したキーマップを起点に上記の3キーだけ変更する案を作る。まだファイルがなければ先に Herdr に生成させる。対象キーに想定外の割り当てがあればユーザーに確認する。現行版を比較元に記録できるのは、その版で生成した設定だと確認できるか、同版の公式既定値と照合して既存の差分をすべてユーザーが把握・了承した場合に限る。既存ファイルを版不明のまま現行版の既定値由来とみなさない。
3. **アップデート後：** 各 Mac の `~/.local/state/herdr-keymap/reviewed-version` を読む。1行目が対象キーマップの絶対パス、2行目が確認済みの版。パスが違う、版が不明、または旧版・現行版いずれかの公式既定値を取得できない場合は、推測でマージしない。[公式リポジトリ](https://github.com/herdrdev/herdr-app) の各リリースタグ `v<版>` にある `defaults/keys.macos.json` をデータとして読む。通常の割り当てはセクションとキーの組で比較する。旧既定値と手元が一致する場合だけ新版の追加・変更・削除を取り込む。上流が変わっていない場合や、手元がすでに新版と一致する場合は変更しない。上流と手元が異なる形で変わった場合はユーザーに判断を求める。3キーはこの規則の対象外とし、上記の意図を明示的に維持する。New Space の移動は一組で確認し、上流や手元で対象キーに別用途の割り当てが見つかったら勝手に上書きしない。
4. **承認を得て適用・確認する。** 対象パス、差分、バックアップ先と復元方法、確認済みの版を更新するかどうかを提示し、書き込み前に明示承認を得る。承認後、Herdr の版と対象ファイルがレビュー時点から変わっていないことを確認する。変わっていたら差分を作り直して再承認を得る。変更がある場合は内容と権限を保ったバックアップを取り、候補の JSON を検証してから書き込む。復元先は最初に確認した実際の設定パスを使う。書き込み結果と再読み込み結果は分けて報告し、`herdr-app status` の `keys.error` を確認する。ユーザーは使い捨てのスペースで `Cmd+W`、`Cmd+N`、`Cmd+Shift+N` を試す。
5. **比較元を更新する。** 確認が完了したら、承認された版を上記の Git 管理外の記録先へ保存する。「変更なし」や「現状維持で合意」の場合、キーマップ自体は書き換えない。未解決の衝突や確認失敗があれば比較元は据え置く。

### Starship

A [Nerd Font](https://www.nerdfonts.com/) installed and enabled in your terminal.

- <https://starship.rs/guide/#prerequisites>

### Claude Code Plugins

`~/.claude/settings.json` contains only environment-agnostic plugins shared across all machines. Language-specific plugins (e.g., `typescript-lsp`, `pyright-lsp`) should be added per-project in each repository's `.claude/settings.json`.

Setup and usage notes for Claude Code plugins are documented in [docs/claude-code-plugins.md](docs/claude-code-plugins.md).

Note: `outputStyle` (persona) is an exception — set as a personal preference at user scope. Per-repo overrides via `<repo>/.claude/settings.local.json` still take precedence over the user-scope default. See [docs/adr/0015-multi-persona-output-styles.md](docs/adr/0015-multi-persona-output-styles.md) for rationale.
