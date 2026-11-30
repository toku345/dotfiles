# Homebrew 更新手順

この手順書は、未確認の更新を普段使いの環境へ偶然取り込まず、通常更新を確認後に個別適用するためのものです。方針の根拠は [ADR 0026](adr/0026-development-update-policy.md)、開発環境全体のセキュリティ方針は [security.md](security.md) を参照してください。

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

## 通常のFormula更新

この2つのhelperでは通常更新を標準48時間保留します。個別に保存した待機時間があれば優先します。security advisory、active exploit、作業を復旧するbreak/fixはこの待機期間を省略します。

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

個別更新とは分離して、少なくとも高権限CLIとpinしたpackageの四半期レビュー時に全体inventoryを確認します。この手順は一覧を更新・表示するだけで、FormulaやCaskをupgradeしません。

```sh
brew update &&
  brew outdated --formula --verbose &&
  brew outdated --cask --greedy --verbose
```

一覧から更新するFormulaまたは対応Caskを1件選び、release notesとcooldownを確認して各Quick Startを実行します。厳格helperの対象外Caskは後述の手順で個別にレビューします。

## dependentの修復

`~/.homebrew/brew.env` は継承したshell環境より後に読み込まれるため、`env -u HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`では設定を解除できません。指定外packageを自動更新する経路へ戻さず、失敗したdependentを個別に確認します。

```sh
brew linkage --test
brew upgrade --dry-run <dependent>
brew upgrade <dependent>

# linkageだけが壊れていてversion更新が不要な場合
brew reinstall <dependent>
```

各dependentについてrelease notesとdry-runを確認し、まとめてではなく名前を指定して修復します。

## 高権限CLI

資格情報、source code、container、input monitoringへ触れるCLIやCaskは、通常packageより慎重に扱います。例: `codex`、`gh`、`op`、cloud CLI、container tooling、`karabiner-elements`、editor。

更新前にrelease notes、publisher、version、変更範囲を確認します。pinする場合は少なくとも四半期ごとにsecurity updateを確認し、長期間放置しません。`git`、`curl`、`openssl`、`ca-certificates`などのsecurity-sensitive libraryは長期pinしません。

## Cask

Caskはvendorがbuildしたartifactをinstallするため、`homebrew/core` Bottleのattestationや`brew vulns`による検査は利用できません。固定checksumはdownload内容をHomebrew metadataへ結び付けますが、publisherやbuild provenanceまでは証明しません。

### Quick Start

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

### plan と apply

エージェントが候補を集めて提案し、ユーザーが承認した更新だけを実行するための呼び方です。設計は [brew-reviewed-plan-apply.md](design/brew-reviewed-plan-apply.md) にあります。サブコマンドを付けない呼び方は、上の対話の流れのまま使えます。

```sh
brew update   # plan と apply は brew update を実行しない。先に済ませる
plan_file="$(mktemp)"   # mktemp は権限 0600 でファイルを作る
brew-reviewed-cask-upgrade plan codex >"$plan_file"
brew-reviewed-cask-upgrade apply --plan "$plan_file" --plan-sha256 "$approved_sha256"
```

- `brew update` は、plan と apply から独立した操作です。改名された Cask の移行など、インストール済みの Cask を変えることがあるので、ユーザーが承認してから実行します。
- plan は、承認の要らない検査だけを行い、JSON を 1 つ stdout に出します。人向けの表示と診断は stderr に出ます。Cask を変更せず、端末の入力を求めず、smoke command を実行せず、設定ファイルにも書きません。
- plan の `status` は `no_update` (更新がない)、`needs_check` (smoke command が決まらない。理由は `check.problem`)、`needs_exception` (cooldown を通らない。理由は `cooldown.blocked_by`)、`ready` のどれかで、どれも終了コード 0 です。検査の失敗 (digest と checksum の不一致を含む) は、JSON を出さずに 0 以外で止まります。
- apply が受け付けるのは、SHA-256 が `--plan-sha256` と一致する `ready` の plan だけです。plan の検査結果は信用せず、同じ検査をすべてやり直して plan と突き合わせ、突き合わせる項目が 1 つでも違えば更新の前に止まります。cooldown の経過時間など、時間で変わる項目は突き合わせず、apply の時点で判定し直します。
- 作業ディレクトリ、Cask の指定、smoke command のパスと引数、dry-run の出力のどれかに不正な UTF-8 があると、plan も apply も更新の前に止まります。JSON にすると値が変わり、正しく突き合わせられないためです。
- apply は、plan と同じ作業ディレクトリで、制御端末のない環境 (エージェントの Bash など) から実行します。制御端末があれば止まります。端末から自分で更新するときは、サブコマンドを付けない呼び方を使います。apply は stdin を `/dev/null` につなぎ替えるので、入力を求める Cask (管理者のパスワードなど) は失敗します。
- plan で `--cooldown-exception` を使ったときは、apply にも理由を渡します。使っていないときは渡せません。apply で新しく当てはまった阻害理由 (plan の `cooldown.exception_covers` にない種類) は、例外があっても止まります。理由の文面は plan に記録しません。
- smoke command は plan で決めます。保存済みの check と自動検出の check は、apply が更新の前に試します。`-- COMMAND` で渡した check は更新の前には試さず、更新の後に一度だけ実行するので、失敗したときには Cask は更新済みです。自動検出した check は、apply で試して通った直後 (更新の前) に保存します。

plan のファイルは権限 0600 の一時ファイルに保存します。`-- COMMAND` の argv は plan にそのまま記録されるので、secret を含めません。名前が `plan` または `apply` の Cask は、`homebrew/cask/plan` のように tap を付けて指定します。

次の 2 点は、macOS でまだ確かめていません。

- dry-run の出力が毎回同じか。違えば、apply は突き合わせで止まり、更新しません。
- 端末なしで `brew upgrade` が最後まで進むか。途中で失敗した場合は、対話の流れと同じく、Cask が変更済みの可能性があるとして結果に表示します。

### 手動レビュー対象

`latest`、`sha256: no_check`、`auto_updates: true`、third-party Tap、または厳格helperが拒否したartifact/dependencyを持つCaskは、次のmetadataを確認して手動経路へ残します。

```sh
cask_json="$(brew info --cask --json=v2 <cask>)" &&
  printf '%s\n' "$cask_json" |
  jq -e '(.casks[0] // error("cask data is missing"))
    | {token, version, sha256, auto_updates}'
```

- `auto_updates: true`: アプリ自身の更新機構がHomebrew外で動く可能性がある
- `version: latest`: Homebrewが固定versionを追跡できない
- `sha256: no_check`: download内容を固定checksumで検証できない

版を管理したいCaskはアプリ側の自動更新も無効にします。`--require-sha`で拒否されたCaskは設定を一時解除してinstallせず、vendor配布物として署名主体、配布URL、release notesを別途レビューします。helperの通常対象へ入れるためにCask定義やmanaged policyを一時的に緩和しません。

### Cask の扱いの決め方

エージェントが Cask の更新を手伝うときの規則です。helper で更新できるかの最終判断は `brew-reviewed-cask-upgrade` が行います。この文書には、個別の Cask の扱いや、改名と削除の判定は書きません。

- エージェントは、Cask の更新、削除、入れ直し、`brew update` を自分では実行しません。コマンドはユーザーに示して、実行してもらいます。
- `HOMEBREW_NO_AUTO_UPDATE=1` のため、metadata を新しくするには `brew update` が必要です。`brew update` は、改名された Cask を移行するなど、インストール済みの Cask を変えることがあります。ユーザーにそれを伝えてから実行してもらいます。
- Cask の名前は `find "$(brew --prefix)/Caskroom" -mindepth 1 -maxdepth 1 -type d -exec basename {} \;` で取ります。metadata は `brew info --cask --installed --json=v2` で、更新の有無は `brew outdated --cask --json=v2` で取ります。どちらのコマンドも、定義を読めない Cask を黙って省くことがあるため、名前の一覧には使いません。

各 Cask に次の規則を上から順に当てはめ、最初に当たった扱いにします。

1. **Caskroom にあるのに JSON に出ない、または tap が空** → 見た出力を添えて「要確認」と報告し、どう扱うかを尋ねます。原因は断定せず、削除や入れ直しを前提にした選択肢は示しません。
2. **`deprecated` または `disabled` が true** → 記録された後継 (`deprecation_replacement_formula` / `deprecation_replacement_cask`、`disable_replacement_formula` / `disable_replacement_cask`) があればそれを示し、後継に移すか削除するかを尋ねます。
3. **`auto_updates: true`** → アプリ自身の更新に任せ、そう扱ったことだけを報告します。
4. **tap が `homebrew/cask` で、`brew outdated --cask --json=v2` に出る** → release notes と公開日時を添えて、`brew-reviewed-cask-upgrade <名前>` を提案します。helper が止まったら、そのメッセージを添えて報告します。cooldown で止まったときは、[Cask の Quick Start](#quick-start-1) の cooldown の扱いに従います (待つか、理由を付けて例外を指定します)。ユーザーが確認で見送ったときは、そこで終わります。それ以外の理由で拒否されたときは、上の「手動レビュー対象」に従って手動でのレビューに回します。
5. **それ以外** (third-party Tap、`brew outdated` に出ない、など) → 見た出力をそのまま添えて報告します。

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

復旧後は`gh auth login -h github.com`を実行し、`brew verify gh`で事後検証します。検証後は成功・失敗にかかわらず`brew developer off`でdeveloper modeを戻します。`HOMEBREW_NO_VERIFY_ATTESTATIONS=1`による一時無効化はこの復旧操作や障害切り分けに限定し、他Formulaの通常更新を通す目的では使用しません。

## Homebrew developer modeからの移行

一度だけ次を実行します。

```sh
brew developer off
brew update
brew developer state
brew --version
```

`brew developer state`がdisabled、`brew --version`がcommit数付きの`main`表記ではなくstable versionになっていることを確認します。この操作はinstalled Formula/Caskをupgradeしません。
