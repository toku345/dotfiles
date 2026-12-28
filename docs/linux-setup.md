# Linux Setup Guide

このリポジトリは Linux ホスト（テスト済み: Ubuntu, DGX OS）での利用をサポートします。主な用途は SSH 接続先の開発サーバーです。

詳細な設計判断は [ADR 0013](adr/0013-linux-support-hybrid-apt-brew.md) を参照してください。

## 前提条件

- ターゲットホストで **sudo** が使える（`sudo apt-get install ...`）
- **インターネット接続**（apt, Homebrew, 各言語マネージャーの installer が必要）
- Linuxbrew が `/home/linuxbrew/.linuxbrew` に配置可能（ユーザー単位の `~/.linuxbrew` 構成は本リポジトリでは非サポート）

## Bootstrap 手順

### Step 1: apt で前提パッケージを導入

```bash
sudo apt-get update
sudo apt-get install -y build-essential curl file git procps python3
```

`build-essential` 以降は Linuxbrew および後続インストールの依存関係です。dotfiles のフック導入には OS の `/usr/bin/python3`（3.9 以上）を使います。既存端末でも通常の apply 前に `/usr/bin/python3 --version` を確認し、未導入なら `sudo apt-get install -y python3` で準備してください。

### Step 2: Linuxbrew をインストール

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
```

### Step 3: Bootstrap ツール (chezmoi, age, Bash, uv) を導入

```bash
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_UPGRADE=1
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
export HOMEBREW_CASK_OPTS=--require-sha
export HOMEBREW_UPDATE_TO_TAG=1
brew install chezmoi age bash uv
```

次の setup が uv で専用 Python と依存を準備します。asdf の Python 設定やビルド依存は不要です。詳細は [Codex 設定の準備手順](codex.md#初回準備依存更新)を参照してください。

### Step 4: source 取得・依存準備・apply

```bash
chezmoi init toku345
cd "$(chezmoi source-path)"
sh scripts/codex-config/setup.sh
DOTFILES_INSTALL_PACKAGES=1 chezmoi apply
```

新規端末の初期導入時だけ `DOTFILES_INSTALL_PACKAGES=1` を付けます。既存端末での通常の apply はパッケージ一括導入を除外します。変数は export しないでください。既存の Bash 設定を更新する前に [direnv からの移行](mise.md#direnv-からの移行) を確認してください。

上の初期導入で実行する処理は以下の通りです。

1. `key.txt.age` を 1Password のパスワードで復号 (`run_once_before_decrypt-private-key.sh`)
2. Homebrew Bash を専用 step で導入し、apt と Linuxbrew で CLI アプリ群をインストール (`run_once_before_install-bash.sh` と `run_once_before_install-minimum-packages.sh`)
3. macOS 専用設定を [`.chezmoiignore`](../.chezmoiignore) の OS 分岐でスキップ（除外対象の正確な一覧は同ファイルを参照）
4. `~/.bashrc`, `~/.bash_profile`, `~/.config/starship.toml` などを配置

適用後は `~/.homebrew/brew.env` によりBottle attestationが有効になります。後続のHomebrew操作前に `gh auth status` を確認し、未認証なら `gh auth login -h github.com --expiring` を実行し、[security.md の GitHub CLI Token](security.md#github-cli-token) の完了条件を確認してください。更新時は [Homebrew 更新手順](homebrew-update.md) に従います。

### Step 5: ログインシェルを bash に切り替え (optional)

Ubuntu などは既定で bash ですが、別のシェルが既定の場合は切り替えます:

```bash
chsh -s /bin/bash
```

SSH 接続時には login shell として `~/.bash_profile` 経由で `~/.bashrc` が source されます。

## Managed Bash runtime

管理対象の Bash script は macOS/Linux とも Homebrew Bash 5+ を使用します。
POSIX sh、Homebrew 導入前の installer、OS のログインシェル変更はこの方針の対象外です。
上の optional なログインシェル設定を変更する必要はありません。

`run_once_` は内容の hash ごとに実行されます。通常の apply ではパッケージ一括導入を除外し、Bash は専用の `run_once_before_install-bash.sh` で導入します。
Linux 用パッケージの変更でも共通スクリプトの hash が変わるため、既存端末で `DOTFILES_INSTALL_PACKAGES=1` を指定すると macOS・Linux とも一括導入が再実行される場合があります。apply 前に準備する場合は
`brew install bash` を明示してください。
通常のレビュー手順で設定を更新した後、Linux は `source ~/.bashrc`、macOS は新しい Fish session を開き、
Claude/Codex も再起動してください。Claude の machine-local hook 配線は
[設定例](claude-code-hooks.md#配線方法)に従って既存の他 hook を保持したまま更新します。
statusline と hook は非対話起動でも Homebrew Bash を選べる PATH を明示しています。

実際に選ばれる executable と version を確認します（Fish では `type -p bash` を使用）:

```sh
command -v bash
bash -c 'printf "executable=%s version=%s\n" "$BASH" "$BASH_VERSION"; test "${BASH_VERSINFO[0]}" -ge 5'
brew --prefix
```

`bash` が `$(brew --prefix)/opt/bash/bin/bash` と同じ実体であることを確認してください。
version が 5 でも Linux の `/bin/bash` はこの実行方針の確認にはなりません。
独自 PATH や machine-local override を使う場合も Bash の優先順位を維持してください。

既存 repository の Git hook は template 更新で上書きされません。
古い hook は内容を確認し、独自処理を保持して手動で移行してください。
OS のログインシェルと Homebrew 導入前の `/bin/bash` installer は変更しません。

## Post-setup (optional)

### 言語マネージャーの導入

言語ランタイムと対象 CLI の mise への移行は [mise 運用手順](mise.md#linux-の既存-asdf-環境からの移行) に従います。共通 lock は Linux x64/ARM64 を対象とします。既存の旧 bash 設定を維持したまま mise 設定だけを配置し、ツール導入・検証の成功後に bash 設定を適用してください。以下は移行前の asdf 運用です。Linuxbrew と native installer の撤去は別途判断します。

**asdf** は Step 4 の apply で導入済みです。プラグインは **explicit Git URL 指定で追加**します (`asdf plugin add <name> <git-url>`)。supply-chain 対策で短縮名リポジトリ (short-name repository) を無効化しているため、`asdf plugin add <name>` 単体 (短縮名) は使えません ([docs/security.md](security.md#homebrew-and-asdf-update-controls) 参照)。追加後は `asdf install` で利用可能 (参照: [ADR 0023](adr/0023-asdf-on-linux-via-linuxbrew.md))。Java は asdf-java の `set-java-home.bash` hook が `dot_bashrc` で source されるため、`JAVA_HOME` が自動設定され Gradle/Maven 等もそのまま動きます。

言語ごとの専用ツール (Python: `uv` の高速インストーラー / JS: `bun` ランタイム / Rust: `rustup` 公式ツールチェイン) も併用可能です。`dot_bashrc` は `~/.cargo/bin`, `~/.bun/bin`, `~/.local/bin` を asdf shim より**後ろ**で PATH に prepend するため、最終 PATH では専用ツールが asdf shim より優先されます。

**PATH 優先順位 (重要)**:

- 重複するツール (rust / python / node) — `rustup` / `uv` / `bun` が default で勝つ。asdf 経由で使うには `asdf exec <tool>` / `asdf shell <tool> <version>` を明示、または当該専用ツールを入れない project に限定。`.tool-versions` での version pin だけでは shim が後置のため効かない点に注意。
- 重複しないツール (Java 等) — asdf shim から透過的に取られる。

- **Rust (rustup)**:
  ```bash
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
  ```

- **JavaScript (bun)**:
  ```bash
  curl -fsSL https://bun.sh/install | bash
  ```

- **Python (uv)**: Step 3 で導入済みの uv を利用する。

導入後は `source ~/.bashrc` でシェルをリロードしてください。

## Verification (PR 前のローカル検証)

Linux に影響する変更を PR 化する前に、Docker で再現テストを実行します:

```bash
docker run --rm -it ubuntu:24.04 bash -c '
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
        sudo curl git file build-essential procps python3 ca-certificates
    # sudo 権限を持つ非 root ユーザーで本番 SSH ホストを模倣
    useradd -m -s /bin/bash dev
    echo "dev ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers
    su - dev -c "
        /bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"
        eval \"\$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)\"
        export HOMEBREW_NO_AUTO_UPDATE=1
        export HOMEBREW_NO_INSTALL_UPGRADE=1
        export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
        export HOMEBREW_CASK_OPTS=--require-sha
        export HOMEBREW_UPDATE_TO_TAG=1
        brew install chezmoi age bash uv
        chezmoi init toku345 --verbose
        cd ~/.local/share/chezmoi
        sh scripts/codex-config/setup.sh
        DOTFILES_INSTALL_PACKAGES=1 chezmoi apply --verbose
    "
'
```

期待される結果:

- install script が Linux 分岐を実行し、apt + Linuxbrew でツール群が揃う
- `~/.bashrc`, `~/.bash_profile`, `~/.config/starship.toml` が生成される
- macOS 専用ファイル群は[`.chezmoiignore`](../.chezmoiignore) の Linux 分岐に列挙されたパスが**生成されない**

### OS 分岐の bats 回帰

`tests/bats/install-minimum-packages.bats` は `.chezmoiscripts/run_once_before_install-minimum-packages.sh` の darwin 分岐、linux 分岐、Linuxbrew が無い場合、空の `CHEZMOI_OS`、未対応の `CHEZMOI_OS` を検証します。`brew` と `sudo` の引数は stub が記録します。Linuxbrew のパスは一時ディレクトリへ差し替わるので、パッケージは導入されません。

macOS または Linux で Bats が利用できる場合、リポジトリルートからインストーラのテストだけを実行できます。

```bash
bats tests/bats/install-minimum-packages.bats
```

このコマンドは対象ファイルだけを実行し、全体スイートの代わりにはなりません。Ubuntu 24.04 の Docker で `tests/bats/` 全体を確認する場合は、[Ubuntu CI 相当の Docker 手順](../.claude/rules/bats-testing.md#docker-での-ubuntu-ci-parity-検証)を使用してください。この手順には CI と同じ Homebrew Bash と Codex ポリシーテスト用 Python の準備が含まれます。

## Troubleshooting

### `Error: Linuxbrew not found at /home/linuxbrew/.linuxbrew`

`chezmoi apply` の install script がこのエラーで停止する場合、Step 2 の Linuxbrew インストールが失敗しているか、非標準のプレフィックスにインストールされています。`/home/linuxbrew/.linuxbrew` 固定が前提です。

### `Error: Refusing to write insecure trust store`

既存端末では [設定ディレクトリの権限](homebrew-update.md#設定ディレクトリの権限) の手順で移行します。

新規端末の Step 4 では、chezmoi が設定を配置する前にインストールスクリプトが Homebrew を実行します。`trust store directory` のエラーで `~/.homebrew` が `group or world writable` と表示された場合に限り、自分が所有する通常のディレクトリであることを確認し、書き込み権限を絞って再試行してください。

```bash
chmod go-w ~/.homebrew
DOTFILES_INSTALL_PACKAGES=1 chezmoi apply -v
```

### `chsh: PAM authentication failed`

DGX OS などの管理下ホストで `chsh` が拒否される場合は、既定シェルの変更を諦め、SSH 接続時に `bash -l` を明示的に起動するか、ssh config の `RemoteCommand` で bash を起動してください。

### Nerd Font グリフが読めない

Linux 側の starship プロンプトは **Bracketed Segments preset** (Unicode 罫線文字使用、Nerd Font グリフ非依存) を使っているため、Nerd Font なしでも正しく描画されます。接続元ターミナル (macOS 側の Ghostty 等) の Nerd Font は Linux 側の表示に影響しません。

## 関連ドキュメント

- [ADR 0013: Linux support via hybrid apt + Linuxbrew with Bash](adr/0013-linux-support-hybrid-apt-brew.md)
- [AGENTS.md - Repository guidance](../AGENTS.md)
- [docs/backup-restore.md - バックアップ・復元戦略](backup-restore.md)
