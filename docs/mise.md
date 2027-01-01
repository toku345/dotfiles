# mise 運用手順

認証と Bottle の来歴検証を支える `gh` は Homebrew で管理し、mise からその認証を利用します。方針の根拠は [ADR 0041](adr/0041-mise-for-cli-and-runtime-management.md)、Homebrew 側は [homebrew-update.md](homebrew-update.md) を参照してください。

## グローバルとプロジェクトの使い分け

日常的に複数のリポジトリで使う Node.js、Python、Bun、jq、actionlint をグローバルで管理します。Ruby、Java、Zig、Deno、pinact、Trivy は必要なプロジェクトの `mise.toml` などで指定し、Biome や Lefthook はプロジェクトの開発依存に含めます。

管理対象を減らすときは `config.toml` と `mise.lock` を一緒に反映し、ホームで `mise ls --current` と `mise ls --missing` を確認します。既存のインストールや shims は残ります。コマンドの有無だけでは使用する版を判断できないので、プロジェクト内で `mise which <ツール名>` も確認してください。

## npm の検証

`chezmoi apply` は Node.js がなくても設定・lock・`~/.npmrc`・`~/.local/bin/check-npm-cooldown` を配置できます。通常の更新では、続いてホームで `mise install` を実行してください。Node の [postinstall](https://mise.jdx.dev/dev-tools/tool-options.html#tool-postinstall-commands) が導入済みでも毎回、対象の Node に同梱された npm の版 (11.10.0 以上) と既定の待機期間 (7 日) を検証します。設定だけを変更した場合も、検証するには同じコマンドを使います。

検証に失敗したら更新は未完了です。原因を直してから、同じディレクトリで元の `mise install` コマンドを再実行してください。ツールの選択に使った引数や mise の設定は、asdf からの移行時に指定する `MISE_IGNORED_CONFIG_PATHS` も含めて維持します。

スクリプトがないと `postinstall` が失敗しますが、古い `config.toml` に `postinstall` がないと、npm を検証せずに `mise install` が成功します。初回移行で設定と lock を一緒に限定適用する場合は、先に `~/.npmrc` と `~/.local/bin/check-npm-cooldown` の配置を確認し、未配置なら個別に [適用](../AGENTS.md#chezmoi-operations) してください。

### mise.lock だけを適用する場合

毎回、次の3ファイルが merge 後の main と一致することを `chezmoi verify` で確認します。

- `~/.config/mise/config.toml` — Node の `postinstall` が `when = "always"` で検証スクリプトを呼び出す
- `~/.npmrc` — `min-release-age=7` を設定する
- `~/.local/bin/check-npm-cooldown` — 検証スクリプトが実行可能な状態で配置されている

[適用手順](../AGENTS.md#chezmoi-operations)に従い、merge を取り込んだ main の checkout の絶対パスを `REPO` に設定し直します。まず下記の `&&` より前の `verify` だけを実行します。成功したら lock だけの diff と dry-run を確認し、適用の承認と manifest の再照合を経て、次のコマンド全体を実行します。

```sh
chezmoi --source "$REPO" verify --exclude=scripts \
  "$HOME/.config/mise/config.toml" \
  "$HOME/.npmrc" \
  "$HOME/.local/bin/check-npm-cooldown" &&
chezmoi --source "$REPO" apply --exclude=scripts "$HOME/.config/mise/mise.lock"
```

`verify` が失敗したら lock の適用を止めます。npm に関係しない差分でも停止するため、原因を確認し、必要な移行は lock 更新と分けて行ってください。適用後は同じ source で lock を読み返し、ホームでの `mise install` で npm の実効値を検証します。

### シェルで使う npm の確認

移行後は新しいシェルを開き、ホームと普段 npm を使う各プロジェクトで次のコマンドを実行します。同じ shim でも、作業ディレクトリによって選ばれる Node.js が変わります。

```sh
type -a node npm
mise which node
mise which npm
```

`type -a` で node と npm の先頭がそれぞれ mise の shim か、`mise which` で両方の実体がホームで検証した Node.js の `bin` にあるかを確認します。

別の npm を使う場合や解決元を確認できない場合は、依存パッケージを導入する前に、実際の作業ディレクトリで次の値を確認します。移行前の asdf を使い続ける場合や、プロジェクトに独自の `.npmrc` がある場合も同様です。

```sh
npm --version
npm config get min-release-age
npm config get before
```

npm は **11.10.0 以上**が必須です。`before` が未設定（`null` など）なら `min-release-age` が `7`、日時が設定されているなら現在の 7 日前（前後 6 時間以内）であることを確認します。コマンドが失敗するか条件を満たさない場合は導入を保留し、Node.js の選択と npm の設定を見直してください。

## gh の確認

macOS ARM64 は `/opt/homebrew/bin/gh`、Ubuntu x64・ARM64 は Linuxbrew 撤去まで `/home/linuxbrew/.linuxbrew/bin/gh` を使います。次は Bash の例です。`brew --prefix` が想定と異なる場合は先に Homebrew の選択を確認してください。

```bash
prefix="$(brew --prefix)"
type -a gh
ls -l "$prefix/bin/gh"
"$prefix/bin/gh" --version
"$prefix/bin/gh" auth status --hostname github.com --active
```

リンク先がその Homebrew の `Cellar/gh` 配下で、意図したアカウントで認証できることを確認します。新規端末で未ログインなら `"$prefix/bin/gh" auth login -h github.com --expiring` を実行し、[トークンと Git 認証の確認](security.md#github-cli-token)を済ませます。既存端末では認証情報を消したり再発行したりせず、通信・権限・選択中のアカウントを確認します。実体や認証を確認できなければ移行や更新は止めます。

## gh の移行

既存端末で mise の設定を反映する前に、まず手順 1〜3 を行います。新規端末は[新しいマシン](#新しいマシン)に進んでください。

1. [gh の確認](#gh-の確認)を行い、現在の `gh --version` と比較します。Homebrew 版が古い場合は必要な機能や修正を確認し、更新の要否を判断します。shim が先に見つかる間は上記の `prefix` を設定した専用の Bash で `export PATH="$prefix/bin:$PATH"` を実行し、`type -a gh` で確認します。mise の `credential_command` も PATH から `gh` を探すためです。必要ならこのシェルで先に[利用者が手動更新](homebrew-update.md#高権限cli)し、認証を再確認します。手順 5 までこのシェルを使います。
2. ホームで `mise ls --installed aqua:cli/cli` を確認します。利用中のプロジェクトの mise 設定や `.tool-versions`、`mise which gh` も調べ、別の用途で mise 版が必要な場合や共有状況が不明な場合は止めます。
3. 他の更新作業を止め、本人だけが読める場所に `~/.config/mise/{config.toml,mise.lock}` と下記の mise データを元の場所に残したままバックアップします。存在しなかったものも記録し、権限とリンクを保ちます。以下は標準のデータディレクトリ `~/.local/share/mise` からの相対パスです。配置が異なる場合は実際のパスを確認します。
   - `installs/aqua-cli-cli` 全体と `shims/gh`。実体や所有元が想定外なら止めます。
   - `installs/.mise-installs.toml` と、比較用に他のインストールのリンク一覧・shim 一覧。
4. [npm の検証](#npm-の検証)に従って `~/.npmrc` と検証スクリプトの配置を先に確認します。[適用手順](../AGENTS.md#chezmoi-operations)に従い、source を明示して設定と lock の2ファイルだけを diff・dry-run し、承認後に `--exclude=scripts` で反映して読み返します。`DOTFILES_INSTALL_PACKAGES` は設定しません。両ファイルが揃う前に失敗した場合も復旧手順に進みます。
5. 手順 2 の各版について `mise uninstall --dry-run aqua:cli/cli@2.108.0`（版は実際の値）で対象を照合します。全版が不要で、`installs/aqua-cli-cli` がその実体と専用の管理情報だけを含む通常のディレクトリなら、同じファイルシステム上で `installs` の外にある本人専用の退避先に、未使用の名前でディレクトリごと移し、`mise reshim` を実行します。既に実体がなければ再生成だけ行います。`shims/gh` が消えたことと、他のツールのリンク・shim が変わっていないことを確認します。差分が想定外なら復旧に進みます。
6. 一時的な PATH を継承しない新しいログインシェルと、普段の更新コマンドを起動する非対話環境の両方で `type -a gh`、`gh --version`、`gh auth status --hostname github.com --active` を実行し、手順 1 の実体・版・アカウントと照合します。ホームで `mise ls --current` と `mise ls --missing` を確認します。[mise の候補確認](#更新-lock-の-bump)で認証連携を、[通常の更新](homebrew-update.md)で公式 Core Bottle の来歴検証が有効で成功したことを確認します。更新の終了コードだけで判断せず、検証の証跡が取れなければ未確認とします。確認が済むまで退避内容を保持します。

**退避する理由**　Ubuntu ARM64 の mise 2026.12.5 では、`mise uninstall aqua:cli/cli@2.103.3` が別ツールの `installs/aqua-suzuki-shunsuke-pinact/global` リンクも削除しました。dry-run にはこの変更が出ません。版指定でも本実行は避け、一括削除や他ツールの整理は行いません。

**途中で失敗した場合**　shim が使えなくても `"$prefix/bin/gh"` で認証を確認できます。設定と lock を退避時の組に戻し、移動したディレクトリを元の位置に戻します。新しいファイルがあれば上書きせず差分を確認します。`installs/.mise-installs.toml` が変わった場合は `[aqua-cli-cli]` 節だけを元に戻します。`mise reshim` 後にリンクと shim を退避時と比較し、再生成できなかったものは退避から復元します。新しいシェルで移行前の実体・版・認証を確認し、原因が解消するまで設定の再適用を保留します。

## 管理ファイル

| source (chezmoi) | target | 内容 |
| --- | --- | --- |
| `private_dot_config/mise/config.toml` | `~/.config/mise/config.toml` | 安全設定と global tools。CLI は `"latest"`、ランタイムは prefix。exact version は書かない |
| `private_dot_config/mise/mise.lock` | `~/.config/mise/mise.lock` | version・checksum・URL・`provenance` (`macos-arm64`, `linux-x64`, `linux-arm64`) |

前提: `gh auth status` が成功すること (attestation 検証と GitHub API rate limit のため。mise は `gh` の token を使います)。

`bats tests/bats/test_mise_policy.bats` は、必須設定、exact version の不在、全 platform の lock、config と lock の request の一致、ランタイム以外のツールの `provenance`、shell の切り替え条件、`JAVA_HOME` hook、fish での Homebrew の自動 `mise activate` の停止を検査します。

## 更新候補の通知

[ADR 0044](adr/0044-mise-update-notifications.md) に基づき、mise の公開日情報から選んだ更新候補を公開 Issue にまとめる。対象は global の全ツール。通知を受けたら dotfiles で Codex の `$tool-update` または Claude Code の `/tool-update` を実行し、最新の候補と実際の公開日時を確認する。更新や見送りの判断を終えたら自分で Issue を閉じる。

1. main 反映後、Actions → Mise update notification → Run workflow で main を選ぶ。まず公開チェックをオフにして Summary で所要時間、全ツールの現在版と選出版、投稿予定を確認する。初回は Ubuntu x64 でグローバル設定の全件の照合が成功するまで公開しない。
2. 公開に合意したらチェックをオンにして Run workflow から main で新しく実行する。毎回収集し直すので候補は変わり得る。候補があるときに Issue、担当者 toku345、通知の受信、同じ候補で新しく実行しても投稿されないことを確認する。
3. 現在は手動起動のみ。通知検証後、別途合意して別 PR で毎週月曜 9:17 JST（UTC の cron は `17 0 * * 1`）を追加する。その際は schedule でも公開ジョブが動くように手動入力の判定を変更し、プレビューを手動起動に限定する。

開いている通知 Issue は、候補の増減や版の変更時だけコメントと本文を更新する。候補がなくなっても自動では閉じない。本文更新に失敗したまま閉じた場合は、本文に未反映の最新の bot 通知コメントを直近の通知として扱う。閉じた後は直近の通知にないツール・旧版・新版の組が現れた場合だけ新規作成する。一部を更新し、残りを見送って閉じた場合は残りだけで再通知しない。本文は自動更新専用。メモは Issue コメントに残し、本文や bot のコメントは編集しない。自動更新欄の外に既存のメモがあれば処理を停止する。メモをコメントに移してから本文の追記を取り除く。本文の最終確認と更新は別々の操作なので、その間に本文に書いた内容は上書きされ得る。

### 通知候補の判定

実行ごとに空のキャッシュを使い、ツールごとに [mise ls-remote](https://mise.jdx.dev/cli/ls-remote.html)（JSON・strict metadata）と [mise latest](https://mise.jdx.dev/cli/latest.html) を順に実行する。両方とも versions host を無効にし、48時間の設定で取得する。要求に合う最高安定版を数値順に選び、latest と一致し、lock より新しい場合だけ日時を確認する。未対応の版形式は一覧から除外し件数を Summary に表示する。同じキャッシュを使うため、両方で同じ版が欠落すると検出できない。

時差付きの日時は UTC に変換する。日付だけなら翌日正午 UTC、時差なしの日時なら UTC と仮定して12時間後を判定に使う。収集開始時点でそこから48時間を超えていない候補が1件でもあれば、その回は失敗として通知全体を保留する。Summary にある再実行の目安（JST・UTC）を過ぎてから Actions の Run workflow で main を選び、新しく実行する。新しい版の追加により目安は変わり得る。この補正でも[実際の公開日時とのずれ](#cooldown-の制約)は残る。

### 通知の停止と復旧

- 停止は Actions でこの workflow の Disable workflow を選ぶ。再開は Enable workflow の後に手動プレビューする。定期化後は [60 日間活動がない公開リポジトリでの自動停止](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)にも注意する。cron の最終変更者が Actions の失敗通知を受け取れることを確認し、通知が途絶えたら実行履歴の最終成功日時を確認する。
- 収集は各コマンド60秒、全体300秒まで。収集結果は同じ実行回で開始から1時間未満のみ有効。[Re-run all jobs でも元の SHA が使われる](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)ため、再試行は Actions の Run workflow から main で新しく実行する。選出版が固定版より古い場合は緊急更新後の待機期間や上流での削除を確認する。
- 認証・取得エラー、警告、候補データの不整合では公開しない。原因を解消して Run workflow から main で新しく実行する。管理対象が複数なら履歴を確認して不要なものを手動で閉じる。比較情報が壊れている場合は編集履歴から復元する。
- コメント投稿後に本文更新が失敗したら、直近の bot コメントを確認し、Run workflow から main で新しくプレビューする。再収集した候補が投稿済みの内容と同じなら公開時に本文だけを更新する。違う場合は、元の候補に戻った場合も含めて訂正コメントを投稿し、本文を更新する。
- 四半期ごと、および lock 形式変更時に [mise の公式リリース](https://github.com/jdx/mise/releases) を確認する。新しい版の `SHASUMS256.txt` と `SHASUMS256.txt.minisig` を入手し、[公式の公開鍵](https://mise.jdx.dev/installing-mise.html)で `minisign -Vm SHASUMS256.txt -p minisign.pub` を実行する。検証成功後、展開不要の `mise-v<版>-linux-x64` の SHA-256 と VERSION を workflow で同時に更新し、手動プレビューで確認する。

## 更新 (lock の bump)

chezmoi source 側の lock を更新します。`~/.config/mise` を直接編集しないでください。このリポジトリのセッションでエージェントに頼む場合は、Claude Code の `/tool-update` または Codex の `$tool-update` を使います。スキルは、候補の収集と提案を行い、選ばれた更新を段ごとの承認つきで進めます。 [スキルの正本](../.agents/skills/tool-update/SKILL.md)

更新する repo (main の checkout または worktree) の絶対パスを1つ決め、lock の生成、git の差分、chezmoi の操作のすべてで同じパスを使います。`chezmoi source-path` は設定済みの source を返すので、worktree で作業するときは使いません。

```sh
REPO="$(git rev-parse --show-toplevel)"   # 更新する checkout の中で実行する
SRC="$REPO/private_dot_config/mise"
# mise の環境変数はコマンドごとに付ける (export しない。同じ shell の mise install に持ち越さないため)
# MISE_USE_VERSIONS_HOST=false: upstream から直接取得する (下の「cooldown の制約」)

# 更新候補の確認 (書き込みなし)
MISE_CONFIG_DIR="$SRC" MISE_USE_VERSIONS_HOST=false mise lock --global --bump --dry-run --json
# cooldown で待機中の version も含めた候補 (書き込みなし)
MISE_CONFIG_DIR="$SRC" MISE_USE_VERSIONS_HOST=false mise lock --global --bump --dry-run --json --minimum-release-age 0d

# lock の更新 (全ツール)
MISE_CONFIG_DIR="$SRC" MISE_USE_VERSIONS_HOST=false mise lock --global --bump
# lock の更新 (ツールを指定。名前は dry-run の name)
MISE_CONFIG_DIR="$SRC" MISE_USE_VERSIONS_HOST=false mise lock --global --bump node aqua:rhysd/actionlint

git -C "$REPO" diff -- private_dot_config/mise/mise.lock
bats "$REPO/tests/bats/test_mise_policy.bats"
```

候補収集に使う環境で `gh auth status` が成功することを確かめ、2つの dry-run を同じ環境で実行します。sandbox の制限で認証を確認できない場合は、各 CLI の通常の承認手順で再確認し、認証を確認できた環境で収集します。

sandbox 内で upstream への接続がタイムアウトした場合や、sandbox の制限で取得できなかった場合は、通常の承認手順で sandbox 外から候補を取り直します。終了コードが 0 で stderr の警告にだけタイムアウト（`request timed out` など）が出た場合も対象です。切り替え先で `gh auth status` を確認し、同じチェックアウト、mise の実体、引数、環境変数で2つの dry-run を各1回実行します。承認を得られない場合や認証を確認できない場合は、候補を未確認として扱います。

dry-run の JSON は、ツールごとに `name`、`lockfile`、`old_versions`、`new_versions` を返します。各 dry-run の終了コード、JSON、stderr を確認します。終了コードが 0 で JSON を読めて、stderr に WARN や ERROR がない場合に、各要素の `lockfile` が `$SRC/mise.lock` を指し、lock の SHA-256 が収集前と同じことを確認します。いずれかの確認に失敗した場合は、候補を未確認として扱います。2つの結果を「ツールと新しい version の組」で比べると、cooldown を外したときだけ出る組が、待機中の version です。同じツールが両方に出ることがあります。

chezmoi で worktree の内容を確認するときは、`chezmoi --source "$REPO" diff --exclude=scripts ~/.config/mise/mise.lock` のように source を明示します。

差分のレビューでは次を確認します。

- 既存の `aqua:` CLI から `provenance` が消えていないこと (消えたら更新しない)
- prefix 指定のランタイムが EOL になっていないこと
- 新しい version の release notes

cooldown (`minimum_release_age = "48h"`) は bump 時の新規解決にだけ効きます。lock 済みの version の install には効きません。security fix などで待機を省略する場合は、[When to bypass the cooldown](security.md#when-to-bypass-the-cooldown) の条件に該当するときだけ、対象ツールを指定して bump します。通常の dry-run にその version が出ないときだけ `--minimum-release-age 0d` を付けます。

### cooldown の制約

cooldown は mise が持つ公開日で判定されます。この日付は、実際の公開日時と一致しないことがあります (2026-11-12、mise 2026.11.0 で確認)。

- node と zig は、upstream の index が日付だけを持ちます。ruby も一部の version が日付だけです。既定の取得元 (mise-versions) では、日付が 00:00 UTC の時刻として扱われます。
- upstream の日付が、実際の公開より前のことがあります。node 26.13.1 は index の日付が 2026-11-10、GitHub release の公開が 2026-11-11 16:44 UTC で、公開から約 8 時間後に通常の候補に出ました。
- そのため、lock の候補の確認と更新は `MISE_USE_VERSIONS_HOST=false` を付けて upstream から直接取得します。直接取得では、node 26.13.1 は 2026-11-12 09:21 UTC と 23:19 UTC の時点で通常の候補に出ませんでした (既定の取得元では出ていました)。日付だけの値が遅い側に扱われるためと見ていますが、境界の正確な時刻は確認していません。日付そのもののずれは残ります。取得は GitHub と upstream に直接向かうので、`gh` の token が必要です。
- python、bun、deno、java と `aqua:` の CLI は、時刻つきの公開日時で判定されます。

そのため、候補に出た version は、upstream の実際の公開日時 (GitHub release など) を確認し、48 時間たっていなければ、cooldown の省略と同じ条件で判断します。

レビュー後に commit し、PR を merge してから、各マシンで `chezmoi apply` → home で `mise install` を実行し、`mise ls --missing` が終了コード 0 で何も表示しないことを確認します。[mise.lock だけを適用する場合](#miselock-だけを適用する場合)は上記の `verify` 付きのコマンドを使います。apply は lock を配置するだけで、ツールは入れ替わりません (`auto_install` は無効)。apply の後は lock の新しい version で解決されるため、`mise install` までの間、更新したツールは未導入になります (`mise ls --missing` に出ます)。apply の後は続けて `mise install` を実行してください。

## CLI の追加

1. `config.toml` に `"aqua:owner/repo" = "latest"` を追加する
2. 上記の手順で lock を生成し、`macos-arm64`、`linux-x64`、`linux-arm64` のすべてに `provenance` があることを確認する
3. `provenance` がなければ追加せず Homebrew で管理する

## 初回移行 (asdf からの切り替え)

macOS で一度だけ行います。shell は「mise が PATH にある」「mise の shims ディレクトリ (`~/.local/share/mise/shims`) がある」「`~/.tool-versions` がない」の 3 つがそろうまで asdf を使い続けます。そのため `chezmoi apply` や `mise install` をどの時点で実行しても runtime は消えず、手順 4 の退避が切り替えになります。既存ファイルの退避と apply は live 操作なので、実施前に対象と復元方法を確認してください。

1. `gh auth status` が成功する状態で `brew install mise` を実行する (Homebrew の attestation 検証が有効なまま入ります)
2. `chezmoi apply` で `~/.config/mise/` と shell 設定を配置する (`~/.tool-versions` が残っているので shell は asdf のまま)
3. home で global のツールを導入し、不足がないことを確認する (fish / bash 共通の書き方です)。

   ```sh
   cd ~
   MISE_IGNORED_CONFIG_PATHS="$HOME/.tool-versions" mise install
   MISE_IGNORED_CONFIG_PATHS="$HOME/.tool-versions" mise ls --missing   # mise install が成功した後に実行
   ```

   home で実行するのは、プロジェクト内だと mise がそのプロジェクトの設定を読み、global のツールが入らないまま成功しうるためです。asdf が使う `~/.tool-versions` はこの時点では残し、mise にだけ無視させます (読ませると旧 exact version や mise で管理しない tmux / poetry まで導入しようとします)。

   npm の検証などで失敗したら、`~/.tool-versions` を残して asdf のまま止めます。原因を直したら、ホームで上記の `MISE_IGNORED_CONFIG_PATHS="$HOME/.tool-versions" mise install` を再実行します。導入に成功し、同じ設定で `mise ls --missing` が何も表示せず正常終了した場合だけ、手順 4 に進みます。
4. 成功したら `~/.tool-versions` を退避する (例: `mv ~/.tool-versions ~/.tool-versions.asdf-backup`)。以後に開いた shell は mise に切り替わります
5. 普段使うプロジェクトで `mise install` を実行し、要求 version の導入と動作を確認する (mise は asdf の install を再利用しません)
6. 新しい shell で `mise config ls` / `mise ls --current` の解決元が `~/.config/mise/config.toml` (またはプロジェクトの設定) であること、Java を指定したプロジェクトで `mise which java` と `JAVA_HOME` が同じ JDK を指すこと、fish で `functions -q __mise_env_eval` が失敗する (Homebrew の自動 `mise activate` が止まっている) ことを確認する
7. 移行できていないプロジェクトは `asdf exec <tool> ...` で一時的に使う

asdf に戻すには `mv ~/.tool-versions.asdf-backup ~/.tool-versions` を実行し、shell を開き直します。

会社プロジェクトに `mise.lock` がない場合、global の 48h cooldown で同僚と異なる patch が選ばれることがあります。その場合はプロジェクト単位で `mise install --minimum-release-age 0d` を使います。

## Linux の既存 asdf 環境からの移行

以下は mise を参照しない旧 `~/.bashrc` があり、mise の設定・shims と `~/.tool-versions` がないマシン向けです。先に実状態を確認し、条件が異なる場合はこの順序で切替を保留できるかを再確認してください。macOS の手順と異なり、bash 設定を最後に配置します。

1. 現在の `~/.bashrc`、mise 設定、親ディレクトリの権限・symlink・不在状態を source 外へ保存する。source の絶対パス・HEAD とファイルの path/type/mode/hash/symlink を manifest に記録する
2. `gh auth status` と Homebrew の attestation 検証が有効なことを確認し、対象・依存への影響に合意して `brew install mise` を実行する。`mise lock --help` と source の設定を使った `mise settings ls` で必要機能を確認する。検証の無効化や別 installer への迂回はしない
3. [npm の検証](#npm-の検証)に従って `~/.npmrc` と検証スクリプトの配置を先に確認する。生 diff、対象の template・modifier・hook を確認後、`chezmoi --source <absolute-source> --exclude=scripts` を使って mise の `config.toml` と `mise.lock` だけを diff・dry-run する。親ディレクトリの mode も確認し、manifest の再照合・明示合意後にこの2ファイルだけを apply する。`~/.bashrc` は旧版のまま保持する
4. home で `mise config ls` の解決元を確認して `mise install` を実行する。`mise ls --missing` の正常終了と不足ゼロ、`mise exec -- <command>` による全ツールの実体・version と lock の一致、配置した設定と source の一致を確認する
5. 使用するプロジェクトでは設定・hook・導入予定を確認し、想定外のツールがないことを確かめてから `mise install` する。管理ファイルは変更しない。例: zig-keyboard-lab の Zig 0.15.1、briefer の Bun 1.3.9。exact request は cooldown の対象外なので指定内容もレビューする
6. 全導入・検証の成功後、manifest と適用先を再照合し、`~/.bashrc` だけを diff・dry-run・明示合意後に apply する。新規の対話/login bash と非対話の子 bash で解決元と version を確認する。mise shims が入り asdf shims が外れること、Homebrew Bash の優先と Java を指定したプロジェクトでの対話プロンプト後の `JAVA_HOME` を確認する

各 apply は対象パスを明示し、読み返しと source との差分で結果を検証します。同じ範囲を承認済みなら再確認は不要ですが、source の manifest が変われば再レビュー・再合意します。merge は検証 apply の前提ではありません。

bash の PATH 方針は維持します。`~/.bun/bin`、`~/.cargo/bin`、`~/.local/bin`、opam 等が mise shims より優先されるため、特定 version が必要な場面では `mise exec -- …` を使います。asdf、Linuxbrew、既存ランタイムは移行確認が済んでも自動削除しません。

失敗が手順6の前なら旧 bash 設定を維持して asdf で継続します。切替後ならバックアップの `~/.bashrc` を権限・symlink を含めて復元し、必要なら mise 設定も配置前状態へ戻します。復元確認は mise の PATH を継承しない新規ログイン環境で行います。導入済み mise ツールと source の変更は自動削除しません。

## direnv からの移行

ディレクトリ移動で読み込んだ秘密情報が AI や子プロセスに渡るのを防ぐため、Linux の Bash と macOS の Fish では direnv の自動読み込みをやめます。mise は [ADR 0041](adr/0041-mise-for-cli-and-runtime-management.md) の shims を継続します。

Mac では Homebrew の `vendor_conf.d/direnv.fish` が `config.fish` より先に実行されます（[#455](https://github.com/toku345/dotfiles/issues/455)）。direnv が残っている端末でも起動しないように、ユーザーの `conf.d` に同名のファイルを置きます。Linux の Fish は管理対象外のため、使っている場合は自動読み込みが残っていないか個別に確認してください。

### 反映前の確認

1. Linux、個人 Mac、会社 Mac でそれぞれ、作業先と親ディレクトリの `.envrc`、ローカルのシェル設定、Git hook、IDE の direnv 連携を調べます。Mac では引き続き有効な Shadowenv の `.shadowenv.d` も確認します。例として `find ~/works -name .envrc -print` で場所だけを列挙できます。
2. 空ファイルは移行不要です。それ以外は本人が信頼できるターミナルで用途と権限を確認します。調査のための `source`、`direnv allow`、変数一覧の出力は避けます。用途が不明なものや他ユーザーから読み書きできるものは、確認が済むまでその端末への反映を保留します。
3. 以下の単位で移行し、クリーンなシェルから通常のビルド・テストが動くことを確かめます。現在の通常モードでは `mise exec` や `mise run` が設定を暗黙に信頼する場合があります。実行前に設定と参照先の内容を確認してください。プロジェクトの変更、実ファイルや信頼記録の削除、アンインストールはそれぞれ別に判断します。

| 用途 | 移行先と確認方法 |
| --- | --- |
| ランタイム | 既存のバージョン指定を尊重し、shims の解決先とバージョンを確認 |
| 秘密を含まない変数 | 共通なら mise の `[env]`、用途が限られるならタスク内に設定。`mise exec -- <command>` など実際の利用経路で確認 |
| 起動処理 | 内容を確認した明示実行の `mise run <task>` に分離 |
| 認証情報 | 本人が 1Password に移し、専用ターミナルで信頼できるコマンドにだけ [`op run`](https://developer.1password.com/docs/cli/reference/commands/run/) で渡す。子プロセスにも渡るため、AI CLI や汎用シェルはその配下で起動しない |

### 既存端末への反映と復元

[反映手順](../AGENTS.md#chezmoi-operations) に従い、Linux は `~/.bashrc`、Mac は `~/.config/fish/config.fish` と `~/.config/fish/conf.d/direnv.fish` を対象にします。既存ファイルは権限と symlink を含めて退避し、元々なかったファイルも記録します。`--exclude=scripts` 付きで diff・dry-run を確認し、明示合意後に適用して読み返します。

パッケージの一括導入は [`run_once_` が内容の変更で再実行される](https://www.chezmoi.io/user-guide/use-scripts-to-perform-actions/) ため、通常の apply から除外しています。既存端末では `DOTFILES_INSTALL_PACKAGES` を設定しません。

起動済みのシェルや tmux サーバーには以前の hook や環境変数が残り得ます。旧環境を継承しない新規ログインで、direnv hook がなく、Starship、shims、`JAVA_HOME` と普段の Git hook が動くことを確認します。Mac では Shadowenv の動作も確認します。問題があれば、新規作成したファイルを取り除き、退避した設定を復元します。信頼済みの作業先を確認してから新規ログインで再検証します。

`.envrc` は引き続き Git の除外対象です。hook の廃止だけでは、ファイルの読み書きや新規作成、別のツールによる読み込みは防げません。

### mise の信頼管理を有効にする前に

Linux arm64 の mise 2026.12.5 で、一時 HOME とダミーのツールを使い、`[settings]` の `paranoid = ["config", "env_files"]` を検証しました。管理設定への導入は保留しています。

- 未承認の `mise.toml` では `mise exec` と `mise run` が停止し、設定、`env._.file`、`env._.source` の変更後には再承認が必要でした。別の clone と worktree でも個別の承認が必要です。`mise run` の承認済みタスクは Codex の sandbox 内では出力後にタイムアウトし、同じ内容を sandbox 外の一時 HOME で実行すると正常終了しました。
- `.python-version`、`.node-version`、`.nvmrc`、`.tool-versions` も対象です。未承認の `.python-version` だけでも `mise which java` が失敗します。Bash・Fish のプロンプトでは解決失敗が表示されず、hook が設定する `JAVA_HOME` は空になり得ます。shims を使う非対話シェルや Git hook の失敗も確認してください。
- 引数なしの `mise trust` では参照先のスクリプトが承認時にも実行されました。この設定を使う場合は、本人が参照先まで確認し、必要なファイルを `mise trust <path>` で一つずつ指定してください。通常モードではパスを指定してもディレクトリ単位で信頼されました。
- 同じ権限のプロセスから非対話で承認できるため、[Paranoid Mode](https://mise.jdx.dev/paranoid.html) 単独では本人だけに承認を限定できません。AI からの信頼操作と設定・信頼記録への書き込みの制限は別途必要です。

## 新しいマシン

[初期導入](../README.md#2-bootstrap-the-dotfiles)で Homebrew 版 `gh` が入ります。[実体と認証](#gh-の確認)を確認したら、`brew install mise` → `cd ~` → `mise install` の順に実行し、再度 `type -a gh` で Homebrew 版が選ばれることを確かめます。apply で `~/.homebrew/brew.env` が配置されるので、mise は attestation 検証付きで入ります。`~/.tool-versions` のないマシンでは、`mise install` で shims ができた時点で shell が mise に切り替わります。途中で失敗しても切り替わるため、`mise ls --missing` で何も表示されないことを確認してください。

既存 Linux の移行ではこの新規マシン向け順序を使わず、上記の二段階適用を使ってください。
