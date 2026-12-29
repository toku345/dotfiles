# Homebrew 更新手順

この手順書は、未確認の更新を普段使いの環境へ偶然取り込まず、通常更新の内容を確認し、選んだパッケージをまとめて更新するためのものです。方針の根拠は [ADR 0026](adr/0026-development-update-policy.md)、開発環境全体のセキュリティ方針は [security.md](security.md) を参照してください。

言語ランタイムと、lock に provenance が記録される CLI は mise で管理します ([mise.md](mise.md)、[ADR 0041](adr/0041-mise-for-cli-and-runtime-management.md))。Homebrew にはライブラリ・基盤・Cask・checksum のみの CLI、言語ツールチェーンのマネージャ (rustup, ghcup, opam, uv) が残ります。仕事でだけ使うツール (terraform、tflint など) はこの repo では配らず、会社プロジェクトの `mise.toml`、または仕事用のマシンで個別に管理します。

## 管理設定

`~/.homebrew/brew.env` は Homebrew 更新ポリシーの正本です。Homebrew 自身がこのファイルを読むため、interactive shell 以外からの実行にも適用されます。

| 設定 | 効果 |
| --- | --- |
| `HOMEBREW_NO_AUTO_UPDATE=1` | `install` 前の暗黙的な `brew update` を止める |
| `HOMEBREW_NO_INSTALL_UPGRADE=1` | `brew install <name>` の再実行による既存packageの更新を止める |
| `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` | 指定外のdependentの自動upgrade/reinstallを止める |
| `HOMEBREW_CASK_OPTS=--require-sha` | checksumのないCaskを拒否する |
| `HOMEBREW_UPDATE_TO_TAG=1` | Homebrew本体を最新`main`ではなく最新stable tagへ更新する |
| `HOMEBREW_VERIFY_ATTESTATIONS=1` | `homebrew/core` Bottleのbuild provenanceを`gh`で検証する |

有効状態は次で確認します。

```sh
brew developer state
brew config
gh auth status
```

`brew developer state` はdisabledか、少なくとも`HOMEBREW_UPDATE_TO_TAG`によりstable tagへ更新すると表示される必要があります。Bottle attestationには有効なGitHub CLI認証が必要です。

### 設定ディレクトリの権限

Homebrew は、信頼情報の保存先にグループや他のユーザーが書き込めると更新を拒否します。Linux と macOS では、端末の umask による再発を防ぐため、chezmoi の `private_` で `~/.homebrew` を `700`、`brew.env` を `600` に保ちます。`trust.json` とロックファイルは Homebrew が管理します。

既存端末で移行するときは、まず設定先を確認します。`XDG_CONFIG_HOME` または `HOMEBREW_XDG_CONFIG_HOME` が指定されている場合は、その配下の `homebrew` が優先されます。設定先が異なる場合や、対象が自分の所有でない場合、シンボリックリンクの場合は、以下の手順を中止してください。

`brew.env` だけを指定すると親の権限が変わらないため、更新済みの管理元からディレクトリを指定します。

```sh
chezmoi diff --exclude=scripts ~/.homebrew
chezmoi apply --dry-run --verbose --exclude=scripts ~/.homebrew
```

権限だけの変更であることを確認し、`chezmoi apply --exclude=scripts ~/.homebrew` を実行します。以前に `chmod` で直した端末では上書き確認が出ることがあります。対象を確認して、その項目だけ `overwrite` を選びます。最後に `ls -ld ~/.homebrew ~/.homebrew/brew.env` で権限を確認し、上の `diff` で差分が残っていないことを確認します。

## 通常更新

### 候補を集めて選ぶ

1. Homebrew 本体の更新や改名されたパッケージの移行が起こりうることを確認し、端末で `brew update` を単独で実行します。失敗した場合は、メタデータの更新を確認できるまで upgrade に進みません。
2. `brew outdated --formula --verbose` と、macOS では `brew outdated --cask --verbose` を確認します。候補は一つの一覧にまとめ、現在版と候補版を見て今回の対象を選びます。通常更新の対象は、公式 `homebrew/core` の Bottle と、信頼している配布元の固定バージョン・SHA-256 付き公式 Cask です。固定の待機時間は設けません。署名付きの来歴情報や checksum の検証は、管理設定に従って Homebrew が行います。検証に使う `gh` 自身は例外です。[高権限 CLI](#高権限cli) の手順で事前に検証します。
3. 一覧には優先度、個別確認の要否、実行者を示します。認証、クラウド、コンテナ、入力監視、エディターなど影響の大きいツールと、影響を判定できない Formula は、理由と上流の重要な変更・出典を添えて個別確認に回します。依存として追加・更新される場合も同じ基準で判定します。公式 Core Bottle の対象は [エージェントに任せる手順](#エージェントに-formula-更新を任せる) も選べます。Codex と Claude Code は、利用者がリリースノートと公開からの経過時間を見て個別に更新します。

ソースビルドやサードパーティ tap は個別に確認します。サードパーティの完全修飾名を指定すると dry-run でも trust が登録される場合があるため、配布元を確認してから個別に扱います。Cask は [Cask の扱いの決め方](#cask-の扱いの決め方) に従って対象を選びます。セキュリティ修正は速やかに適用し、`git`、`curl`、`openssl`、`ca-certificates` などを長期間 pin しません。

### 更新範囲を確認して実行する

パッケージ名を選んだものに置き換え、該当する種別だけ dry-run します。Formula・Cask どちらの dry-run でも、実行前に [実行可能な `gh` と認証の事前確認](#dry-run-前に-gh-を確認する) を行います。更新・追加されるパッケージとバージョンを確認します。

```sh
HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade --dry-run --formula ripgrep jq
HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade --dry-run --cask --no-quit --skip-cask-deps raspberry-pi-imager
```

dry-run に出た通常の依存は同じ確認に含めます。個別確認や端末での操作が必要な依存が入る場合は、その依存を必要とする更新を保留し、依存を先に扱ってから計画を取り直します。ソースビルドが予定に出た Formula は、利用者が個別に確認して端末で扱います。Cask の dry-run だけでは未導入の依存を確認できないため、事前に Cask のメタデータも確認します。`--skip-cask-deps` が省くのは Cask の依存です。Formula の依存は別途確認します。

確認した種別だけ、同じ対象とオプションで `--dry-run` を外して実行します。名前を指定した upgrade では対話確認が省かれることがあります。メタデータを更新し直した場合や、対象・バージョン・依存が変わった場合は、改めて dry-run します。

```sh
HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade --formula ripgrep jq
HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade --cask --no-quit --skip-cask-deps raspberry-pi-imager
```

自動 cleanup はコマンド単位で抑えます。必要なら別途 `brew cleanup --dry-run` で削除範囲を確認します。

更新後は適用されたバージョンを読み返します。Formula を更新した場合は [更新後のリンク検査](#更新後のリンク検査) を行います。途中で失敗した場合は、一部が更新済みの可能性があるため、バージョンと失敗理由を確認してから再実行を判断します。

### dry-run 前に gh を確認する

dry-run の前に、Homebrew が参照する PATH または prefix の `opt/gh/bin` / `bin` に実行可能な `gh` があり、その `gh` で `gh auth status --hostname github.com` が成功することを確認します。Bottle 来歴検証が有効なとき、Homebrew は Cask だけを指定しても `gh` を探し、見つからなければ dry-run 中にも導入する場合があります。実行可能な `gh` と認証を確認できなければ、どちらの dry-run も見合わせます。

sandbox 内で認証情報を読めない、未ログインと表示される、または DNS やソケット接続が拒否される場合は、通常の承認手順で同じ `gh` を sandbox 外から一度だけ確認します。接続拒否とトークン無効が併記されても、失効とは断定しません。認証が成功した環境で Homebrew の管理設定と `gh` の実体を確認し、dry-run と承認済みの更新もそこで行います。許可が得られない場合や認証を確認できない場合は、dry-run を見送って理由を伝えます。

### エージェントに Formula 更新を任せる

このリポジトリのセッションでエージェントに頼む場合は、Claude Code の `/homebrew-update` または Codex の `$homebrew-update` を使います。「選んだ Formula の更新も任せたい」と頼めます。 [スキルの正本](../.agents/skills/homebrew-update/SKILL.md)

Linux ARM64 または Apple Silicon の Homebrew 7.0.20 で単一の Formula を委任するときは、このチェックアウトで次の補助コマンドを使います。利用者が `brew update` を済ませた後、エージェントが計画に含まれる対象・版・依存とリリース情報を確認します。`apply_supported` が `true` なら、利用者の明示承認後に提示した計画ファイルと SHA-256 をそのまま渡します。生成済みファイルは編集せず、計画が変わった場合や旧形式のファイルを使っていた場合は、計画を取り直して承認を得ます。

```sh
python3 -I .agents/skills/homebrew-update/scripts/formula_update.py plan FORMULA
python3 -I .agents/skills/homebrew-update/scripts/formula_update.py apply --plan PLAN_FILE --sha256 SHA256
```

Apple Silicon で実行できるのは、依存の追加・更新がなく、対象が `pkgconf` 以外の計画です。Homebrew が `pkgconf` の再導入を予告した場合や、導入済みの `pkgconf` が別のメジャー版の macOS 向けにビルドされていた場合、導入記録を確認できない場合は実更新を保留します。

補助コマンドは実行直前に新しい計画を承認済みの計画と照合し、実行後に導入状態と対象・全体のリンクを検査します。Apple Silicon では `pkgconf` の同じ版での再導入も、導入記録の変化から計画外として報告します。`apply_supported: false` の場合は `apply_blockers` の理由を伝えます。補助コマンドが停止した場合も、理由を確認して同じ更新を別の実行方法で自動再試行しません。

補助コマンドは計画時と実更新の直前に、`brew config` で `HOMEBREW_NO_INSTALL_CLEANUP: set` を確認します。cleanup 抑止が有効と確認できなければ、その時点で停止します。

更新中断時や、更新処理の終了を確認できない場合は、導入状態と対象・全体のリンク検査を未確認として報告します。Homebrew が別セッションで起動した子孫プロセスは中断後も残る場合があります。利用者の端末で更新処理の停止を確認してから、導入状態とリンクを確認します。

他の対応 macOS・Linux 環境でも、`plan` で Homebrew が選んだ Bottle を公式メタデータと照合し、計画を確認できます。補助コマンドを使わない環境や通常の一括更新には、以下の手順を使います。

委任できるのは、導入済みの Formula を対象マシン向けの公式 `homebrew/core` Bottle で更新する名前指定の upgrade です。追加・更新される依存についても、対象マシン向けの公式 Core Bottle か確認します。通常の Formula は選択分をまとめて承認できます。[影響の大きい Formula](#高権限cli) や影響を判定できない Formula は、まとめて更新を依頼された場合も1件ずつ dry-run、明示承認、更新、検証まで進めます。`gh`、Codex、Claude Code、Cask、サードパーティ tap、ソースビルド、`brew update`、cleanup、trust 登録は利用者が端末で扱います。

1. 利用者が対象マシンで `brew update` を済ませたことを確認します。同じマシンの `brew config` で管理設定が有効なことを確認します。特に `HOMEBREW_NO_AUTO_UPDATE`、`HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`、`HOMEBREW_VERIFY_ATTESTATIONS` が有効で、`HOMEBREW_NO_VERIFY_ATTESTATIONS` が無効であることを確かめます。[`gh` と認証の事前確認](#dry-run-前に-gh-を確認する) も行い、確認できなければ利用者に案内します。
2. 上の Formula の例と同じオプションで、選ばれた名前を指定して dry-run します。終了コード、標準出力・標準エラーを確認します。失敗、`pkgconf` の再インストールなど予定外の変更、影響を判断できない警告があれば止めます。インストール済みの状態を控え、実行するマシンとコマンド、対象の旧版と候補版、追加・更新される依存を示します。個別確認では、導入版から候補版までの重要な変更を上流のリリースノート、変更履歴、タグ間比較などで確認し、出典を添えます。判断に必要な変更を確認できない場合は、未確認の範囲を伝え、委任を見送ります。利用者の明示承認を待ちます。個別の承認はその Formula 1件と、提示した通常の依存に限ります。Homebrew の対話確認やツールの自動承認は、この承認を代替しません。
3. 管理設定と認証の確認、dry-run、実行は同じ実行ユーザー、HOME・XDG 系の設定、PATH、sandbox 環境で行います。権限や実行環境が変わる場合は、その環境で確認からやり直します。更新直前に同じマシン、`brew` の実体、prefix、管理設定、`gh` の事前確認と dry-run をやり直します。版、操作、依存の範囲が変わった場合は新しい予定を示して承認を取り直します。予定が一致したら、同じコマンドから `--dry-run` だけを外して実行します。
4. 更新処理の終了を確認してからインストール状態を読み返し、対象と依存の版を確認します。Formula が1件でも追加・更新された場合は、途中で失敗した場合も [更新後のリンク検査](#更新後のリンク検査) を行います。更新処理の終了を確認できない、導入状態を読み返せない、または検査を完了できない場合は、該当する結果を未確認として報告します。失敗や中断の後は自動で再試行せずに止まります。更新と検証が完了したら、次の個別確認対象の計画を提示します。

dry-run に別の個別確認対象の更新が出たら、その依存を先に名前指定し、別の計画と承認を取ります。たとえば `git` の計画に `krb5` の更新が出たら、`krb5` を更新・検証してから `git` の dry-run を取り直します。依存の更新が失敗・中断した場合や、リンク検査でライブラリの欠落・依存の破損が見つかった場合は、元の更新も保留します。個別確認が必要な依存が未導入なら、利用者が導入するか判断するまで元の更新を保留します。個別に進められない依存や利用者が端末で扱う依存については、理由と端末で確認する手順を案内します。

dry-run と実行の間に別の操作で Homebrew の状態が変わると、予定と実際がずれる可能性があります。試用中は同じ Homebrew に対する並行操作を避けます。

### 更新後のリンク検査

更新・追加した Formula を名前で指定して検査し、その後に全体も検査します。全体の検査では、今回の対象を使う既存の Formula にも問題が出ていないか確認できます。次は `expat` だけを更新した場合の例です。

```sh
HOMEBREW_DEVELOPER=1 brew linkage --test expat
HOMEBREW_DEVELOPER=1 brew linkage --test
```

`brew linkage` は developer command です。`HOMEBREW_DEVELOPER=1` はリンク検査のコマンドだけに付け、Homebrew が developer mode を恒久設定に記録するのを避けます。通常のシェルや更新コマンドには設定しません。

結果は、実際に更新された版、対象のリンク検査、全体のリンク検査を分けて記録します。標準出力と標準エラーを確認し、終了コードと指摘を報告します。Homebrew のバージョンによって検査範囲が異なり得るため、未宣言依存は出力に表示されたものを報告します（Homebrew 7.0.18 では `--test` で表示・判定されます）。

- `Missing libraries` や `Broken dependencies` が出たら、該当する Formula と欠落・破損の内容を示します。
- `Undeclared dependencies with linkage` だけなら、Formula 名と未宣言のリンク先を報告します。定義に記載されていないリンクが検出された状態で、ライブラリの欠落とは区別します。
- コマンド自体の失敗やその他の指摘は、診断内容を示します。出力を確認できなければ検査結果は未確認とします。

更新前の検査結果がなければ、指摘の発生時期は判断できません。

## 追加検査を行う helper

公開時刻や配布物の照合、更新後の動作確認が必要な場合は、既存の `bru` / `brcu` を選べます。この2つの helper では標準48時間の待機を適用します。個別に保存した待機時間があれば優先します。security advisory、active exploit、作業を復旧するbreak/fixはこの待機期間を省略します。

`brew-reviewed-upgrade` と `brew-reviewed-cask-upgrade` は Bash 5+ が必要です。macOS system Bash 3.2 が選ばれる場合は、`brew install bash` を実行し、Homebrewの `bin` directoryが `/bin` より前にPATHへ入っていることを確認してください。helperは古いBashを検出するとHomebrew操作前にexit 2で停止します。

### 確認コマンドと個別設定（両helper共通）

通常は対象名だけを指定します。保存済みの確認コマンドを試し、未保存なら対象の正式名の末尾を使って `<名前> --version`、`<名前> version` の順に試します。Formulaの自動検出は対象のopt配下、Caskはreceiptのbinary artifactに対応するリンクに限定し、実体が対象のインストールに属することを確認します。PATH上のOS版や別インストールの同名コマンドでは代用しません。アプリ配下など対応を確定できない場合は手動入力へ進みます。

入力するのは `rg --version` のような単一コマンドと引数です。単一引用符・二重引用符、空白入り・空の引数、バックスラッシュによる次の文字の引用に対応します。変数・glob・コマンド置換を展開せず、パイプやリダイレクトも実行しません。複雑な確認はスクリプトを指定してください。手動入力したコマンド名は毎回PATHから解決し、絶対パスはそのまま使用します。

確認コマンドの試行は対象の事前検証後、`brew update` 前に行います。終了コード0なら保存するため、待機中、更新見送り、既に最新版の場合も次回の入力は不要です。バージョン文字列の一致や機能全体の正常性までは判定しません。標準入力を閉じて実行し、10秒でTERM、その1秒後も残る同一プロセスグループへKILLを送ります。子孫を残して終了した試行も失敗とし、タイムアウトは次候補または入力へ進みます。INT/TERMは全体を中止します。自ら別セッションへ離脱するdaemonの追跡は対象外です。

保存済み検査の失敗時は別の検査へ自動変更せず、対話で再設定します。非対話環境で入力が必要になった場合とEOFでは停止します。更新後は同じ確認コマンドを実行し、失敗を別の検査で置き換えません。自動検出では更新後のインストールとの対応も再確認します。

従来の `TARGET -- COMMAND [ARG...]` は今回限りの指定です。実行ファイルを事前に解決し、更新後だけ実行して、保存済み設定を上書きしません。現在壊れているツールを更新で直したい場合にも、この書式を使用できます。Formulaの `--no-check` も今回限りです。

```sh
# これらは設定専用。metadataを読みますがupdate/upgradeや確認コマンドは実行しません。
brew-reviewed-cask-upgrade --set-cooldown-hours 24 codex
brew-reviewed-cask-upgrade --set-cooldown-hours 0 codex
brew-reviewed-cask-upgrade --set-cooldown-hours default codex
brew-reviewed-cask-upgrade --forget-check codex
# Formula側も同じオプションを使用できます。
```

時間は0以上の整数です。0は経過時間の待機だけを無効化し、公開情報やchecksumなどの検証は維持します。不明な公開日時などは引き続き理由付き `--cooldown-exception` が必要です。実行中に個別設定を変更した場合は次回から適用されます。毎回最新候補を判定するため、待機期間より短い間隔でリリースされるツールには個別設定を使用してください。過去バージョンの自動選択は行いません。この変更はnpm/bun/uv等の待機設定には適用しません。

保存先は `${XDG_CONFIG_HOME:-$HOME/.config}/brew-reviewed-upgrade/{formula,cask}/<正式名をURI符号化>.json` です。chezmoiには登録せず、端末ごとに保持します。アプリ用ディレクトリは0700、JSONは0600を要求し、所有者・symlink・スキーマを検証します。ロック取得後に最新JSONを読み直し、変更対象のフィールドだけを一時ファイルへ書いてrenameするため、確認コマンドの保存が並行した待機時間変更を巻き戻すことはありません。

破損・権限不整合・保存失敗では停止します。診断に示されたJSONを修復するか削除すると、次回は標準48時間・未保存の確認コマンドに戻ります。`<JSONのパス>.lock` が残った場合は、該当helperが終了済みであることを確認してから、その空ディレクトリだけを `rmdir` で削除してください。生存中の別実行のロックは削除しません。

両実行ファイルと `~/.local/lib/brew-reviewed-upgrade/` は一緒に配置してください。共有コードの互換性マーカーが一致しなければ起動を停止します。

### 承認後の結果表示

更新を承認した実行では、後始末の後に終了サマリーをstderrへ表示します。待機中、更新見送り、最新版、設定専用操作では表示しません。例えば、更新後の脆弱性検査が失敗した場合は次のようになります。

```text
==> Result: fd
Bottle verification: passed
Upgrade command: completed
Vulnerability check: failed (exit 1)
Linkage check: not run
Post-upgrade smoke check: not run
Developer-mode restoration: passed
Temporary-file cleanup: passed
Overall: incomplete (exit 1)
```

`Upgrade command: completed` は更新コマンドの終了コードが0だったことを表し、全検査の完了を保証しません。更新中に失敗・中断した場合は、既に変更された可能性があり、インストール状態は未確認と表示します。自動検査の対象との対応確認が失敗した場合は `not run (target validation failed)`、確認コマンドを実行して失敗した場合は `failed (exit N)` と区別します。事前の確認コマンド試行は、更新後チェックの成功として数えません。

Cask側も更新直前の再検証・更新・更新後の検証・確認コマンド・後始末の結果を表示します。必要な検査と後始末がすべて成功した場合だけ `Overall: completed` になります。Formulaの `--no-check` は `waived (--no-check)` と表示します。処理本体の失敗・中断コードを優先し、本体成功でも後始末またはサマリー出力に失敗すると非ゼロで終了します。

Formulaの確認画面では、Homebrewの更新予定を `Upgrade plan (Homebrew dry-run)`、Bottle検証対象数を `Bottle verification scope` に分けます。後者はビルド・テスト・暗黙の依存関係を含む検証対象数です。更新件数はdry-runを確認してください。依存パッケージも更新予定に含まれる場合があります。

### Quick Start

```sh
brew-reviewed-upgrade ripgrep
# 初回、コマンド名を自動検出できなければ rg --version と入力
```

`brew-reviewed-upgrade`は、インストール済みでpinされていない`homebrew/core` Formulaを1件だけ処理します。Cask、複数Formula、third-party Tap、targetまたは導入済みdependencyのsource buildは通常経路の対象外です。Formula固有の動作確認ができない場合だけ、明示的に次を使用します。

```sh
brew-reviewed-upgrade --no-check ripgrep
```

helperは`--no-check`でない場合に指定した動作確認commandをHomebrew操作前に解決し、管理ポリシー、GitHub CLI認証、Formulaの導入・pin・Bottle状態を確認してから`brew update`を実行します。対象が最新版なら、`brew update`完了後にFormulaを変更せず成功終了します。

更新対象がある場合はpost-updateのstable source URLからGitHub repositoryとtagを特定し、GitHub Releaseの`published_at`を基準に設定したcooldownを判定します。versionからtagを推測したり、homepageからrepositoryを推測したりはしません。release notes URL、公開日時、経過時間、通常更新が可能になる日時を最初に表示します。設定した待機時間未満、prerelease、draft、GitHub Releaseがないtag、非GitHub source、APIまたはmetadataの異常ではdry-runより前に停止するため、通常の`y`ではcooldownを解除できません。先行するHomebrew本体とmetadataの更新は完了済みです。

security advisory、active exploit、作業を復旧するbreak/fixなど、待機しない理由を手動で確認できた場合だけ、理由付きで再実行します。

```sh
brew-reviewed-upgrade \
  --cooldown-exception "CVE fix reviewed" \
  ripgrep -- rg --version
```

GitHub Releaseから公開日時を検証できないFormulaも同じ例外経路を使用します。Formula固有の動作確認も省略する場合は、両方を明示します。

```sh
brew-reviewed-upgrade \
  --cooldown-exception "vendor release notes reviewed" \
  --no-check ca-certificates
```

例外理由は画面へ表示しますがhelperはファイルへ保存しません。shell historyへ残る可能性があるため、token、advisoryの非公開情報などのsecretを含めないでください。例外はcooldown判定だけに適用され、GitHub認証、Bottle、attestation、vulnerability、linkage、動作確認の失敗は解除しません。既に設定した待機時間を経過している場合は例外不要と表示して通常処理を続けます。

cooldownを通過または明示的に例外指定した後、helperは完全なdry-run、attestation対象Formulaの名前、動作確認の有無を表示します。Homebrewの環境変数hintだけはhelper内で抑制しますが、tap trust warning、dry-runの変更内容、エラーは隠しません。最後に表示済みのdry-runと検査を実行するか1回だけ質問します。拒否またはEOFではFormulaを更新しません。

承認後はtargetと再帰dependencyのBottle attestation coverageを検査し、missing Bottle、件数・subject不一致、出力形式の変化をすべてfail-closedで停止します。その後、named upgrade、`brew vulns --deps`、global `brew linkage --test`、指定した動作確認を順番に実行します。dry-runと実upgradeでは`HOMEBREW_NO_INSTALL_CLEANUP=1`をhelper内だけに設定し、対象外Formulaのkegやcacheを暗黙に削除しません。cleanupは別のreviewed operationとして実行します。operation stageが失敗した場合は後続operation stageを実行しません。`brew verify`が有効化するdeveloper modeのcleanupは例外として、成功、失敗、INT、TERMの全経路で復旧を試みます。更新処理とcleanupが両方失敗した場合は両方を報告し、更新処理の終了statusを維持します。

`brew vulns`は更新後の導入済みversionを検査します。脆弱性が残るか検査自体が失敗した場合はhelper全体が失敗します。導入済みの旧versionに脆弱性があっても修正版へのupgradeを妨げないため、検査はupgrade後に実行します。引数なしの`brew upgrade`は使用しません。

`brew vulns` はFormulaから識別したupstream repository URLとsource tag/versionをOSV APIへ`GIT` ecosystemのpackage queryとして送信します。OSVが返した候補は、同じtag/versionに対してHomebrewがローカルでも照合します。Caskは検査しません。外部送信が許可される環境でのみ実行してください。`brew verify` は対象Bottleをdownloadし、GitHubのattestation APIへ照会します。検証対象は`homebrew/core`のBottleであり、Cask、third-party Tap、source buildは対象外です。

現行Homebrewでは`brew verify`はdeveloper commandであり、実行するとdeveloper modeが有効になります。`HOMEBREW_UPDATE_TO_TAG=1`により`brew update`は引き続きstable tagを選びますが、状態を明確に保つため更新セッションの最後に`brew developer off`を実行します。

## 定期inventory

少なくとも高権限CLIとpinしたpackageの四半期レビュー時に全体inventoryを確認します。上の手順に従って先にメタデータを更新します。

```sh
brew outdated --formula --verbose
brew outdated --cask --greedy --verbose  # macOS
```

ここでは自動更新や固定バージョンのない Cask も棚卸しします。更新は [通常更新](#通常更新) の手順に従います。

## dependentの修復

`~/.homebrew/brew.env` は継承したshell環境より後に読み込まれるため、`env -u HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`では設定を解除できません。指定外packageを自動更新する経路へ戻さず、失敗したdependentを個別に確認します。

```sh
HOMEBREW_DEVELOPER=1 brew linkage --test
brew upgrade --dry-run <dependent>
brew upgrade <dependent>

# linkageだけが壊れていてversion更新が不要な場合
brew reinstall <dependent>
```

各dependentについてrelease notesとdry-runを確認し、まとめてではなく名前を指定して修復します。

## 高権限CLI

資格情報、source code、container、input monitoringへ触れるCLIやCaskは、通常packageより慎重に扱います。例: `codex`、`gh`、`op`、cloud CLI、container tooling、`karabiner-elements`、editor。

更新前にrelease notes、publisher、version、変更範囲を確認します。pinする場合は少なくとも四半期ごとにsecurity updateを確認し、長期間放置しません。`git`、`curl`、`openssl`、`ca-certificates`などのsecurity-sensitive libraryは長期pinしません。

Homebrew で `gh` を更新する場合は、事前に `brew verify gh` で候補の Bottle を検証します。Homebrew は通常の Bottle 来歴検証で、検証に使う `gh` 自身を除外します。終了コードが `0` で、使用する候補版と対象プラットフォームの Bottle について `has a valid attestation` と表示されたことを確認します。検証の成否にかかわらず `brew developer off` で developer mode を戻し、検証と復帰がともに成功してから更新します。

## Cask

Caskはvendorがbuildしたartifactをinstallするため、`homebrew/core` Bottleのattestationや`brew vulns`による検査は利用できません。固定checksumはdownload内容をHomebrew metadataへ結び付けますが、publisherやbuild provenanceまでは証明しません。

### Quick Start

追加検査が必要なときの例です。Codex の通常の更新時期は、利用者がリリース情報を見て決めます。

```sh
brew-reviewed-cask-upgrade codex
```

`brew-reviewed-cask-upgrade`は、インストール済みでpinされていない`homebrew/cask` Caskを1件だけ処理します。固定version、64桁SHA-256、`auto_updates`でないことを要求します。installed versionとpin状態はinstalled inventoryから確認し、installed artifactとinstall sourceはCaskroomの`INSTALL_RECEIPT.json`から検査します。更新候補はcurrent definitionから独立して検査します。対象artifactは`app`、`binary`、completion、manpageと付随する`zap` metadataに限定します。`pkg`、installer、service、pre/postflight、uninstall directive、Formula/Cask dependency、conflict、非空の`url_specs` / `container` / `rename`、未知artifactは通常経路の対象外です。`INSTALL_RECEIPT.json`がないlegacyまたは不完全なinstallも手動経路へ残します。

smoke commandは常に必須です。helperはcommandをHomebrew操作前に解決し、管理ポリシー、developer mode、installed/candidate metadataを確認してから`brew update`を実行します。対象が最新版なら、metadata更新完了後にCaskを変更せず成功終了します。

更新対象がある場合はdownload URLの正確なGitHub repository、tag、release assetを照会します。asset名とdownload URLを一意に照合し、GitHubのSHA-256 digestがCask checksumと一致することを要求します。cooldown（標準48時間）の起点はRelease公開、asset作成、asset更新のうち最も新しいtimestampです。tag archiveはasset digestと更新時刻へ結び付けられないため自動cooldownの対象外です。非GitHub URL、tag archive、release asset情報を検証できない場合、security fixやbreak/fixで待機しない場合は、release notes、publisher、対象artifactを手動確認して理由付きで再実行します。

```sh
brew-reviewed-cask-upgrade \
  --cooldown-exception "vendor release reviewed" \
  example-app -- example-app --version
```

例外はcooldown判定だけに適用され、GitHub asset digestとCask checksumの明示的不一致、artifact、dependency、dry-run、post-upgrade metadata、smoke commandの失敗を解除しません。理由は画面とshell historyへ残り得るためsecretを含めません。

helperはchecksum、download URL、homepage、artifactとtarget、release asset review、完全なdry-runを表示して1回だけ確認します。確認後はinstalled state、installed receipt、review済みcandidate safety-field snapshot (`token`、`tap`、`version`、`sha256`、pin/deprecation/disable/auto-update状態、URL、空のURL options、homepage、artifact、dependency、conflict) を実upgrade直前に再検証し、同じsnapshotをupgrade後にも照合します。dry-runと実upgradeには`--require-sha --no-quit --skip-cask-deps`を付け、アプリを自動終了せず、指定外dependencyを導入せず、対象外packageのcleanupも実行しません。実行中アプリなどでHomebrewが失敗した場合は、自動で終了・retryせず停止します。

`generate_completions_from_executable`を持つCaskでは、Homebrewがinstall中に候補binaryをcompletion生成引数で実行します。このartifactは`codex`などのCLI Caskを扱うため許可しますが、必須smoke commandの代替にはしません。upgrade後のmetadataまたはsmoke検査が失敗した時点ではCaskが変更済みの可能性があります。helper独自のrollbackは行わず、Homebrewの出力を確認して手動で復旧します。

### 手動レビュー対象

通常の一括更新に入れる前に、候補のメタデータを確認します。複数の Cask 名を指定するとまとめて取得できます。定義が候補版に対応することを確認し、`depends_on` の Formula・Cask と、それらがさらに必要とする依存までたどります。Formula は導入済みで `brew --prefix` 配下の `opt` から有効な keg にリンクされていること、Cask は導入済みであることを確認します。

配布物の実際の展開方式と、展開に必要なツールやその依存も確認します。`depends_on` が空でも、たとえば `font-sarasa-gothic` の `.7z` を展開するために `p7zip` が必要になる場合があります。Cask の dry-run や `--skip-cask-deps` だけでは Formula の追加を判断できません。候補版の定義、展開方式、依存の充足を確認できないものは個別確認に回します。

サービス操作やアンインストール時の処理は、候補版に加えて、Caskroom に保存された導入版の定義でも確認します。保存先は `<token>/.metadata/<version>/<timestamp>/Casks/<token>.json` または `.rb` です。古い名前で導入されている場合はその名前のディレクトリを確認します。

導入版の定義が JSON の場合は、同じ Cask ディレクトリの `.metadata/INSTALL_RECEIPT.json` も読み、`source.version` が導入版と一致することを確かめます。保存済み JSON の `artifacts` が欠落または `null` の場合、Homebrew はレシートの `uninstall_artifacts` から処理を補います。このとき `uninstall_artifacts` も空または欠落していると、候補版の定義を参照する場合があるため、個別確認に回します。保存済み JSON に明記された `artifacts: []` では、この補完は行われません。

保存済みの `.rb` を Homebrew が読み込めない場合も、レシートや候補版の定義を使って復旧することがあります。保存済み定義を読み込めることや、更新時に実行される処理を確認できない場合は、個別確認に回します。

導入版や保存済み定義を特定できない、必要なレシートがない・読めない、版が一致しない、または旧版で実行される処理を確定できない場合も、個別確認に回します。レシートを確認する場合は `uninstall_flight_blocks` が明示的に `false` であることを確かめ、`true`・欠落・不明の場合は一括更新から外します。

```sh
brew info --cask --json=v2 raspberry-pi-imager |
  jq -e '.casks[] | {token, tap, version, sha256, auto_updates, url, container, artifacts, depends_on}'
```

- `auto_updates: true`: アプリ自身の更新機構がHomebrew外で動く可能性がある
- `version: latest`: Homebrewが固定versionを追跡できない
- `sha256: no_check`: download内容を固定checksumで検証できない

版を管理したいCaskはアプリ側の自動更新も無効にします。`--require-sha`で拒否されたCaskは設定を一時解除してinstallせず、vendor配布物として署名主体、配布URL、release notesを別途レビューします。配布元やインストール方法が変わった場合は、信頼の判断を見直します。

### Cask の扱いの決め方

Cask を棚卸しし、通常更新で扱えるかを判断するための規則です。

- エージェントは、Cask の更新、削除、入れ直し、`brew update` を自分では実行しません。コマンドはユーザーに示して、実行してもらいます。
- `HOMEBREW_NO_AUTO_UPDATE=1` のため、metadata を新しくするには `brew update` が必要です。`brew update` は、改名された Cask を移行するなど、インストール済みの Cask を変えることがあります。ユーザーにそれを伝えてから実行してもらいます。
- macOS の棚卸しは、リポジトリで `python3 .agents/skills/homebrew-update/scripts/classify_casks.py` を実行します。スクリプトは `brew list --cask -1`、`brew info --cask --installed --json=v2`、`brew outdated --cask --json=v2` を照合し、導入版、候補版、扱い、理由を出します。`brew info` と `brew outdated` は、定義を読めない Cask を黙って省くことがあるため、名前の一覧には `brew list --cask -1` を使います。
- 3つの出力で名前や版が食い違う、JSON に出ない、または tap が空の Cask は「要確認」とします。コマンドの失敗、照会の失敗や警告を示す標準エラー、JSON 全体の形式異常では分類せず停止します。
- スクリプトが「手動確認候補」とした Cask も、旧版のアンインストール処理、展開用の依存、配布元は [手動レビュー対象](#手動レビュー対象) に沿って確認してから通常更新に入れます。棚卸し結果だけで一括更新可とは判断しません。

各 Cask に次の規則を上から順に当てはめ、最初に当たった扱いにします。

1. **Caskroom にあるのに JSON に出ない、または tap が空** → 見た出力を添えて「要確認」と報告し、どう扱うかを尋ねます。原因は断定せず、削除や入れ直しを前提にした選択肢は示しません。
2. **`deprecated` または `disabled` が true** → 記録された後継 (`deprecation_replacement_formula` / `deprecation_replacement_cask`、`disable_replacement_formula` / `disable_replacement_cask`) があればそれを示し、後継に移すか削除するかを尋ねます。
3. **Codex または Claude Code** → 利用者が更新時期を決める対象として示します。
4. **`auto_updates: true`** → アプリ自身の更新に任せ、そう扱ったことだけを報告します。
5. **個別確認が必要** → サードパーティ tap、固定バージョンや SHA-256 がない、`pkg`、`installer`、サービスの操作、インストール前後の処理、アンインストール時の script や `launchctl` がある場合、または推移的・展開用の依存に不足や不明点がある場合は、理由を示して一括更新から外します。[手動レビュー対象](#手動レビュー対象)に沿って、候補版と導入版の処理を確認できない場合も同様です。
6. **公式の通常更新候補** → `homebrew/cask` の固定バージョン・SHA-256 付きで、配布元を信頼しており、通常の `brew outdated` に出るもののうち、規則5の確認を終えたものを [通常更新](#通常更新) の一覧に入れます。一覧に出ないものは、観測結果を示します。

`brew info` か `brew outdated` が失敗したときは、分類せずに「確認できなかった」と報告します。ユーザーが `brew update` を実行していない、または失敗したときは、metadata が古いかもしれないことを報告に書きます。

## third-party Tap

Tap全体ではなく必要なFormula、Cask、commandだけをtrustします。

```sh
brew tap
brew trust --json=v1
brew trust --formula vendor/tap/tool
brew install vendor/tap/tool
```

不要になった個別trustは`brew untrust --formula vendor/tap/tool`で削除します。Tap全体のtrustは、そのTapの現在および将来の全定義を信頼する必要がある場合に限ります。

## attestation失敗時

検証失敗をpackageの正常性とみなして続行しません。まず認証と対象を確認します。

```sh
gh auth status
brew verify --deps <formula>
```

`gh`の復旧操作だけは、事前attestationに必要な`gh`自身を利用できないためbootstrap例外として扱います。状態に応じて次のいずれか1つを実行します。

```sh
# 未導入の場合
HOMEBREW_NO_VERIFY_ATTESTATIONS=1 brew install gh

# インストール済みだが古い場合
HOMEBREW_NO_VERIFY_ATTESTATIONS=1 brew upgrade gh

# インストール済みだが実行できないなど、packageが壊れている場合
HOMEBREW_NO_VERIFY_ATTESTATIONS=1 brew reinstall gh
```

復旧後は`gh auth login -h github.com --expiring`を実行して[security.md の GitHub CLI Token](security.md#github-cli-token)の完了条件を確認し、`brew verify gh`で事後検証します。検証後は成功・失敗にかかわらず`brew developer off`でdeveloper modeを戻します。`HOMEBREW_NO_VERIFY_ATTESTATIONS=1`による一時無効化はこの復旧操作や障害切り分けに限定し、他Formulaの通常更新を通す目的では使用しません。

## Homebrew developer modeからの移行

一度だけ次を実行します。

```sh
brew developer off
brew update
brew developer state
brew --version
```

`brew developer state`がdisabled、`brew --version`がcommit数付きの`main`表記ではなくstable versionになっていることを確認します。この操作はinstalled Formula/Caskをupgradeしません。
