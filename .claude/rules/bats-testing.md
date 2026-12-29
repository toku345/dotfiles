---
paths:
  - "tests/bats/**"
---

# Bats Testing (tests/bats/)

- **exec wrapper の使い分け**: git 上で mode 0644 の `executable_*` source を PATH 経由で実行するテストでは、`ln -sf` ではなく exec wrapper を使う。被テストtoolがBash 5+を要求する場合はsourceのmodeにかかわらず、fixtureがPATHを狭める前にBash 5の絶対パスを解決・version検査し、wrapperは `exec "$BASH5_BIN" "$SRC" "$@"` とする
- **Source-guard パターン**: `if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi` を末尾に置くと bats で `source` して関数単体テスト可能
- **`run "$BASH5_BIN" -c "source '$SRC'; func args"` 形式**: Bash 5+ toolでは固定したinterpreterを使い、スクリプトの `set -Eeuo pipefail` を bats 本体に漏らさない
- **`run --separate-stderr`**: stderr 単独アサーションに使用。フラグは Bats 1.5+、`bats_require_minimum_version` 関数は 1.7+。フックテストには Git 2.42+ と Bats 1.7+ を使用する
- **async プロセステスト**: 固定 `sleep` より polling ループ (`for ((i=0; i<30; i++)); do cond && break; sleep 0.1; done`) が CI (Ubuntu runner) で flakiness を回避
- **PATH-override スタブ内の `command date` は PATH を再参照**: スタブ自身を再帰呼び出して fork 爆発する。`/bin/date` 等の絶対パスを使う
- **macOS ローカル pass の落とし穴**: `~/.local/bin/*` にある chezmoi apply 済みスクリプトが PATH shadow でテスト stub を隠蔽しバグを温存する。Docker Ubuntu で cross-check する
- **OS-specific path の skip パターン**: `[[ "$(uname)" == "Linux" ]] || skip "<production-code-path reason>"`。reason は production gating を引用する (例: "gated by `case Linux)` in `select_sleep_inhibitor_cmd`")。「環境に X が無いから」ではなく「production もそこを通らないから」と書くことで coverage claim の正直さを保つ
- **BW01 警告 + exit 127** in `run` 出力 = `command not found`。診断: PATH-override stub が subshell に伝わっていない、または被テスト関数が呼ぶ transitive dep (例: `timeout`) が host に不在で stub 対象外
- **silent-pass トラップ**: `[ "$status" -ne 0 ]` は real failure (timeout 124, signal 128+N) と command-not-found (127) を**両方とも満たす**。timeout-bounded / signal-bounded 検証では `-eq 124` 等の具体的 exit code を使う (`-ne 0` ではなく) — host に dep が無い時に偽陽 pass しないようにする
- **fixture content-presence check**: `## Section` heading 存在の grep だけだと、heading はあるが body が空の fixture が silently pass する。section ごとに `awk '$0==sec {f=1; next} f && /^## / {f=0} f {print}' file` で切り出し → `grep -qE '^[[:space:]]*-[[:space:]]+\S'` で少なくとも 1 bullet 存在を別 case で gate する (実例: `tests/bats/test_brainstorming_skill.bats`)

## Docker での Ubuntu CI parity 検証

push 前に CI (ubuntu-latest + Homebrew Bash 5+) と同等環境で実走:

```bash
docker run --rm -v "$(pwd):/work" -w /work ubuntu:24.04 bash -c '
  set -eu
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    bats git procps fish jq shellcheck python3 python3-venv ca-certificates sudo curl file build-essential >/dev/null
  useradd -m -s /bin/bash linuxbrew
  echo "linuxbrew ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/linuxbrew
  curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o /tmp/install-homebrew.sh
  su linuxbrew -c "NONINTERACTIVE=1 /bin/bash /tmp/install-homebrew.sh"
  su linuxbrew -c "/home/linuxbrew/.linuxbrew/bin/brew install bash chezmoi gitleaks"
  export BASH5_BIN=/home/linuxbrew/.linuxbrew/opt/bash/bin/bash
  export PATH="${BASH5_BIN%/*}:/home/linuxbrew/.linuxbrew/bin:$PATH"
  python3 -m venv /tmp/uv-bootstrap
  /tmp/uv-bootstrap/bin/pip install --only-binary=:all: uv
  export PATH="/tmp/uv-bootstrap/bin:$PATH"
  export XDG_DATA_HOME=/tmp/policy-test/data UV_CACHE_DIR=/tmp/policy-test/cache
  sh scripts/codex-config/setup.sh
  export CODEX_CONFIG_TEST_PYTHON="$XDG_DATA_HOME/codex-config-policy/venv/bin/python"
  set -o pipefail
  git --version
  bats --version
  gitleaks version
  "$BASH5_BIN" /usr/bin/bats --formatter tap tests/bats/ | tee /tmp/bats.tap
  grep -Eq "^ok [0-9]+ real gitleaks only rejects staged findings$" /tmp/bats.tap
'
```

Gitleaks は 8.20.0 以上が必要なため Homebrew から導入し、実物による検査が skip されていないことを確認する。

`fish jq shellcheck` は省略不可: GitHub Actions の Bats job も `bats fish jq shellcheck` を明示的に導入する。素の `ubuntu:24.04` コンテナで欠けると hook 系テストが silent skip して parity gap を隠す (2026-06-11 実測)。新しい Bats テストが実行時依存を増やした場合は、この recipe と `private_dot_claude/agents/bats-docker-parity-runner.md` の baseline の両方を更新すること。
