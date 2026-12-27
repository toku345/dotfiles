# ADR 0044: mise の更新候補を GitHub Issue で通知する

## Status

Proposed (2026-12-21). [ADR 0041](0041-mise-for-cli-and-runtime-management.md) の更新手順を補う。[Issue #464](https://github.com/toku345/dotfiles/issues/464) の検討結果。

## Context

`tool-update` は呼び出すまで新しい版に気付けない。通常の更新を忘れずに済むようにしたい。配布物の実際の公開日時、リリースノート、EOL、provenance を確認し、更新対象を本人が選ぶ手順は維持する。

## Decision

GitHub Actions は global 設定の各ツールについて、48時間の制限付きで `mise ls-remote` の一覧から選んだ最高安定版と `mise latest` を照合し、候補を公開 Issue にまとめて本人に割り当てる。手動でプレビューと通知を検証してから、別の PR で毎週月曜の朝に有効化する。実行方法と再通知の条件は [mise 運用手順](../mise.md#更新候補の通知) に記す。更新の際は `tool-update` で取り直した候補を使う。緊急時の cooldown 省略は従来どおり個別判断とし、通常更新と PR を分ける。

2026-12-26 の Linux ARM64 での比較では、mise 2026.12.5 で14件を約23秒・約16 MiBで収集し、8件の更新を検出した。通常の lock dry-run は変更がない場合も各環境向けの配布物を取得することがある。ツール別の比較を完了した12件は一致したが、Ruby と Biome は通信量の上限を守るため中断した。latest 単独では公開日の精度が分からず、一覧単独では選出の誤りを照合できない。

## Alternatives

- [Dependabot の対応一覧](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories)に mise は含まれていない。GitHub Actions と uv の更新は引き続き Dependabot が担当する。
- [Renovate](https://docs.renovatebot.com/modules/manager/mise/) は prefix や latest の lock 更新に対応した。ローカルで Renovate 45.32.2 の版書き換えと mise 2026.12.5 の safe mode を組み合わせて gh 2.105.0 → 2.106.0 を再現すると、対象が 3 から 7 platform に増えた。`MISE_LOCKFILE_PLATFORMS` の明示で既存の結果と一致したが、標準の allowedEnv が指定を拒否した。ホスト版での再現は未確認。[App の書き込み権限](https://docs.renovatebot.com/security-and-permissions/)も考慮して採用を見送った。
- 自前の自動 PR は、現行のリポジトリで禁止している Actions による PR 作成・承認の許可、または別の認証情報が必要になる。[標準トークンで作成した PR の CI は承認待ちになる](https://docs.github.com/en/actions/concepts/security/github_token)。通知だけならコードへの書き込み権限も不要になる。

## Consequences

担当者が確認するまで更新は進まない。両コマンドはキャッシュを共有し、上流情報の完全性や配布物の入手可否までは保証しない。1件でも判定不能または日時の確認待ちなら通知全体を保留する。待機中の緊急更新や同一版の再ビルドは検知できない。セキュリティ情報は別途確認する。通知履歴を比較に使うため、管理用のコメントや Issue を削除すると比較できなくなる。
