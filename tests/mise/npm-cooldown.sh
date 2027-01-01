#!/usr/bin/env bash
set -euo pipefail

mise=${1:?Pass an absolute path to the verified mise binary}
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
src="$root/source"
home="$root/home"
mkdir -p "$src" "$home"

# Only deploy the four inputs under test. No machine-specific templates or scripts.
cp --parents private_dot_config/mise/{config.toml,mise.lock} private_dot_npmrc \
  dot_local/bin/executable_check-npm-cooldown "$src/"
expected=$(python3 -c 'import tomllib
with open("private_dot_config/mise/mise.lock", "rb") as f:
    print(tomllib.load(f)["tools"]["node"][0]["version"])')

cd "$home"
isolated=(env -i HOME="$home" PATH=/usr/local/bin:/usr/bin:/bin)
"${isolated[@]}" chezmoi --source "$src" apply
test -x .local/bin/check-npm-cooldown
cmp "$src/private_dot_config/mise/mise.lock" .config/mise/mise.lock

echo "Install locked Node $expected"
"${isolated[@]}" "$mise" install node
node=$("${isolated[@]}" "$mise" which node)
[[ "$node" == "$home/"* && $("$node" --version) == "v$expected" ]]

echo "Reject a disabled cooldown on the installed version"
if "${isolated[@]}" npm_config_min_release_age=0 "$mise" install node >"$root/log" 2>&1; then
  echo "Expected postinstall to reject the override" >&2
  exit 1
fi
cat "$root/log"
grep -Fq 'npm cooldown not effective' "$root/log"
grep -Eq '(^|[[:space:]])min-release-age=0[[:space:]]*$' "$root/log"

echo "Retry with the default seven-day cooldown"
"${isolated[@]}" "$mise" install node
cmp "$src/private_dot_config/mise/mise.lock" .config/mise/mise.lock
