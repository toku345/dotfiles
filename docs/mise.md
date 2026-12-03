# mise 運用手順

言語ランタイムと provenance 付き CLI は mise で管理します。方針の根拠は [ADR 0041](adr/0041-mise-for-cli-and-runtime-management.md)、Homebrew 側は [homebrew-update.md](homebrew-update.md) を参照してください。

## 管理ファイル

| source (chezmoi) | target | 内容 |
| --- | --- | --- |
| `private_dot_config/mise/config.toml` | `~/.config/mise/config.toml` | 安全設定と global tools。CLI は `"latest"`、ランタイムは prefix。exact version は書かない |
| `private_dot_config/mise/mise.lock` | `~/.config/mise/mise.lock` | version・checksum・URL・`provenance` (`macos-arm64`, `linux-x64`, `linux-arm64`) |

前提: `gh auth status` が成功すること (attestation 検証と GitHub API rate limit のため。mise は `gh` の token を使います)。

`bats tests/bats/test_mise_policy.bats` は、必須設定、exact version の不在、全 platform の lock、config と lock の request の一致、ランタイム以外のツールの `provenance`、shell の切り替え条件、`JAVA_HOME` hook、fish での Homebrew の自動 `mise activate` の停止を検査します。

## 更新 (lock の bump)

chezmoi source 側の lock を更新します。`~/.config/mise` を直接編集しないでください。エージェントに頼む場合は、この repo のセッションで `tool-update` skill (`.claude/skills/tool-update/SKILL.md`) を使います。skill はこの節の手順を、収集 → 提案 → 実行の順に、段ごとの承認つきで進めます。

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
MISE_CONFIG_DIR="$SRC" MISE_USE_VERSIONS_HOST=false mise lock --global --bump node aqua:biomejs/biome

git -C "$REPO" diff -- private_dot_config/mise/mise.lock
bats "$REPO/tests/bats/test_mise_policy.bats"
```

dry-run の JSON は、ツールごとに `name`、`lockfile`、`old_versions`、`new_versions` を返します。`lockfile` が `$SRC/mise.lock` を指していることを確認してください。2つの dry-run を「ツールと新しい version の組」で比べると、cooldown を外したときだけ出る組が、待機中の version です。同じツールが両方に出ることがあります。

chezmoi で worktree の内容を確認するときは、`chezmoi --source "$REPO" diff --exclude=scripts ~/.config/mise/mise.lock` のように source を明示します。

Claude Code の sandbox の中では、mise のネットワーク取得が timeout になり、候補を取得できません。sandbox の外で実行します。

差分のレビューでは次を確認します。

- 既存の `aqua:` CLI から `provenance` が消えていないこと (消えたら更新しない)
- prefix 指定のランタイムが EOL になっていないこと
- 新しい version の release notes

cooldown (`minimum_release_age = "48h"`) は bump 時の新規解決にだけ効きます。lock 済みの version の install には効きません。security fix などで待機を省略する場合は、[When to bypass the cooldown](security.md#when-to-bypass-the-cooldown) の条件に該当するときだけ、対象ツールを指定して bump します。通常の dry-run にその version が出ないときだけ `--minimum-release-age 0d` を付けます。

### 設定範囲外の安定版

2つの dry-run が正常に終わったら、設定より新しい系列があるかを補足情報として確認します。候補が空でも確認します。

1. `$SRC/config.toml` の `[tools]` から、数値の系列を指定しているランタイムと `temurin-<数値>` を指定している Java を選びます。`latest` を指定している CLI は対象外です。`$SRC/mise.lock` で同じツール名の項目を探し、`specifiers` に設定値を含む項目が一つだけあることを確かめ、その `version` を使います。
2. ツールごとに次の照会を実行し、stdout の JSON と stderr を分けて取得します。`TOOL` は系列指定を外したツール名です。Java は `java@temurin` を照会します。`0d` はこの照会で公開直後の版も調べるための指定です。bump 時の cooldown には影響しません。照会には mise の通常の取得キャッシュが使われます。

   ```sh
   MISE_CONFIG_DIR="$SRC" MISE_PRERELEASES=false mise ls-remote \
     --json --no-versions-host --strict-metadata --minimum-release-age 0d "$TOOL"
   ```

3. JSON の配列にある `version` から安定版を選びます。数値系列のランタイムは数値3成分だけの版を採用します。Temurin は `temurin-` に続くドット区切りの数値版を採用し、任意の `+` 付きビルド番号（ドット区切りも可）と任意の末尾 `.LTS` を認めます。開発版やプレリリースは、照会結果に含まれていても除きます。数値成分を比較して最新の安定版を選び、Temurin で本体の版番号が同じ場合はビルド番号を数値比較します。設定の系列指定と同じ成分数だけ、最新安定版の先頭から取り出し、設定系列より大きい場合だけ、ツール名・設定系列・lock 版・最新安定版・移行には設定変更が必要な旨を一行で表示します。
4. 対応する lock 版が一意に決まらない、照会の終了コードが 0 でない、stderr に WARN または ERROR の行がある、JSON の形式が不正、または安定版を取得できない場合は、そのツールを「未確認」として理由を添えます。他のツールの補足情報と、確認済みの通常候補は引き続き表示します。

### cooldown の制約

cooldown は mise が持つ公開日で判定されます。この日付は、実際の公開日時と一致しないことがあります (2026-11-12、mise 2026.11.0 で確認)。

- node と zig は、upstream の index が日付だけを持ちます。ruby も一部の version が日付だけです。既定の取得元 (mise-versions) では、日付が 00:00 UTC の時刻として扱われます。
- upstream の日付が、実際の公開より前のことがあります。node 26.13.1 は index の日付が 2026-11-10、GitHub release の公開が 2026-11-11 16:44 UTC で、公開から約 8 時間後に通常の候補に出ました。
- そのため、lock の候補の確認と更新は `MISE_USE_VERSIONS_HOST=false` を付けて upstream から直接取得します。直接取得では、node 26.13.1 は 2026-11-12 09:21 UTC と 23:19 UTC の時点で通常の候補に出ませんでした (既定の取得元では出ていました)。日付だけの値が遅い側に扱われるためと見ていますが、境界の正確な時刻は確認していません。日付そのもののずれは残ります。取得は GitHub と upstream に直接向かうので、`gh` の token が必要です。
- python、bun、deno、java と `aqua:` の CLI は、時刻つきの公開日時で判定されます。

そのため、候補に出た version は、upstream の実際の公開日時 (GitHub release など) を確認し、48 時間たっていなければ、cooldown の省略と同じ条件で判断します。

レビュー後に commit し、PR を merge してから、各マシンで `chezmoi apply` → home で `mise install` を実行し、`mise ls --missing` が終了コード 0 で何も表示しないことを確認します。apply は lock を配置するだけで、ツールは入れ替わりません (`auto_install` は無効)。apply の後は lock の新しい version で解決されるため、`mise install` までの間、更新したツールは未導入になります (`mise ls --missing` に出ます)。apply の後は続けて `mise install` を実行してください。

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
   MISE_IGNORED_CONFIG_PATHS="$HOME/.tool-versions" mise ls --missing   # 何も表示されなければ成功
   ```

   home で実行するのは、プロジェクト内だと mise がそのプロジェクトの設定を読み、global のツールが入らないまま成功しうるためです。asdf が使う `~/.tool-versions` はこの時点では残し、mise にだけ無視させます (読ませると旧 exact version や mise で管理しない tmux / poetry まで導入しようとします)。失敗したら asdf のまま止めます (shell は切り替わっていません)
4. 成功したら `~/.tool-versions` を退避する (例: `mv ~/.tool-versions ~/.tool-versions.asdf-backup`)。以後に開いた shell は mise に切り替わります
5. 普段使うプロジェクトで `mise install` を実行し、要求 version の導入と動作を確認する (mise は asdf の install を再利用しません)
6. 新しい shell で `mise config ls` / `mise ls --current` の解決元が `~/.config/mise/config.toml` (またはプロジェクトの設定) であること、`java -version` と `echo $JAVA_HOME` が一致すること、fish で `functions -q __mise_env_eval` が失敗する (Homebrew の自動 `mise activate` が止まっている) ことを確認する
7. 移行できていないプロジェクトは `asdf exec <tool> ...` で一時的に使う

asdf に戻すには `mv ~/.tool-versions.asdf-backup ~/.tool-versions` を実行し、shell を開き直します。

会社プロジェクトに `mise.lock` がない場合、global の 48h cooldown で同僚と異なる patch が選ばれることがあります。その場合はプロジェクト単位で `mise install --minimum-release-age 0d` を使います。

## Linux の既存 asdf 環境からの移行

以下は mise を参照しない旧 `~/.bashrc` があり、mise の設定・shims と `~/.tool-versions` がないマシン向けです。先に実状態を確認し、条件が異なる場合はこの順序で切替を保留できるかを再確認してください。macOS の手順と異なり、bash 設定を最後に配置します。

1. 現在の `~/.bashrc`、mise 設定、親ディレクトリの権限・symlink・不在状態を source 外へ保存する。source の絶対パス・HEAD とファイルの path/type/mode/hash/symlink を manifest に記録する
2. `gh auth status` と Homebrew の attestation 検証が有効なことを確認し、対象・依存への影響に合意して `brew install mise` を実行する。`mise lock --help` と source の設定を使った `mise settings ls` で必要機能を確認する。検証の無効化や別 installer への迂回はしない
3. 生 diff、対象の template・modifier・hook を確認後、`chezmoi --source <absolute-source> --exclude=scripts` を使って mise の `config.toml` と `mise.lock` だけを diff・dry-run する。親ディレクトリの mode も確認し、manifest の再照合・明示合意後にこの2ファイルだけを apply する。`~/.bashrc` は旧版のまま保持する
4. home で `mise config ls` の解決元を確認して `mise install` を実行する。`mise ls --missing` の正常終了と不足ゼロ、`mise exec -- <command>` による全ツールの実体・version と lock の一致、配置した設定と source の一致を確認する
5. 使用するプロジェクトでは設定・hook・導入予定を確認し、想定外のツールがないことを確かめてから `mise install` する。管理ファイルは変更しない。例: zig-keyboard-lab の Zig 0.15.1、briefer の Bun 1.3.9。exact request は cooldown の対象外なので指定内容もレビューする
6. 全導入・検証の成功後、manifest と適用先を再照合し、`~/.bashrc` だけを diff・dry-run・明示合意後に apply する。新規の対話/login bash と非対話の子 bash で解決元と version を確認する。mise shims が入り asdf shims が外れること、Homebrew Bash の優先と対話プロンプト後の `JAVA_HOME` を確認する

各 apply は対象パスを明示し、読み返しと source との差分で結果を検証します。同じ範囲を承認済みなら再確認は不要ですが、source の manifest が変われば再レビュー・再合意します。merge は検証 apply の前提ではありません。

bash の PATH 方針は維持します。`~/.bun/bin`、`~/.cargo/bin`、`~/.local/bin`、opam 等が mise shims より優先されるため、特定 version が必要な場面では `mise exec -- …` を使います。asdf、Linuxbrew、既存ランタイムは移行確認が済んでも自動削除しません。

失敗が手順6の前なら旧 bash 設定を維持して asdf で継続します。切替後ならバックアップの `~/.bashrc` を権限・symlink を含めて復元し、必要なら mise 設定も配置前状態へ戻します。復元確認は mise の PATH を継承しない新規ログイン環境で行います。導入済み mise ツールと source の変更は自動削除しません。

## 新しいマシン

chezmoi は mise を導入しません。`chezmoi apply` → `gh auth login` → `brew install mise` → `cd ~` → `mise install` の順に実行してください。gh は bootstrap が Homebrew で導入済みです (mise の gh とは別。bootstrap に必要なので Homebrew の gh は残します)。apply で `~/.homebrew/brew.env` が配置されるので、mise は attestation 検証付きで入ります。`~/.tool-versions` のないマシンでは、`mise install` で shims ができた時点で shell が mise に切り替わります。途中で失敗しても切り替わるため、`mise ls --missing` で何も表示されないことを確認してください。

既存 Linux の移行ではこの新規マシン向け順序を使わず、上記の二段階適用を使ってください。
