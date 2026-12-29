#!/bin/sh
# The initial clone can predate Git's template. Only fill that gap in a regular clone.
skip() {
    printf 'dotfiles pre-commit: %s; skipping\n' "$1" >&2
    exit 0
}

src=${CHEZMOI_SOURCE_DIR:?}
cd "$src" || skip "cannot open source"
[ -d .git ] && [ ! -L .git ] || exit 0
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG GIT_INDEX_FILE GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
gitdir=$(git rev-parse --git-dir) || skip "cannot identify repository"
[ "$gitdir" = .git ] || exit 0

hooks=.git/hooks
hook=$hooks/pre-commit
template=dot_git-template/hooks/executable_pre-commit
[ ! -L "$hooks" ] && [ ! -L "$hook" ] || skip "symlink in hook path"
[ ! -L "$template" ] && [ -f "$template" ] || skip "invalid template"
if [ -e "$hook" ]; then
    [ -f "$hook" ] && [ -x "$hook" ] && cmp -s "$template" "$hook" && exit 0
    skip "existing hook"
fi

# A missing setting (1) is normal. On read errors leave the repository alone.
configured() {
    value=$(git config "$@") && return 0
    [ "$?" -eq 1 ] || skip "cannot read Git config"
    return 1
}
configured --get core.hooksPath && skip "core.hooksPath"
configured --get-regexp '^hook\..*\.event$' '^pre-commit$' && skip "configured pre-commit"
if configured --bool --get hook.pre-commit.enabled && [ "$value" = false ]; then
    skip "disabled pre-commit"
fi

# Link the finished file without replacing a concurrently installed hook.
mkdir -p "$hooks" || skip "cannot create hooks directory"
tmp=$(mktemp -d "$hooks/.install.XXXXXXXX") || skip "cannot stage hook"
trap 'rm -f "$tmp/pre-commit"; rmdir "$tmp"' EXIT
cp "$template" "$tmp/pre-commit" || skip "cannot copy template"
chmod 755 "$tmp/pre-commit" || skip "cannot set permissions"
ln "$tmp/pre-commit" "$hooks/" || skip "cannot install $hook"
printf 'dotfiles pre-commit: installed %s/%s\n' "$src" "$hook" >&2
