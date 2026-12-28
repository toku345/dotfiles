#!/usr/bin/python3 -I
"""Fill the template gap when chezmoi cloned its source before the first apply."""

import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


def warn(reason):
    print(f"dotfiles pre-commit: {reason}; skipping", file=sys.stderr)


def git(repo, *args, optional=False):
    proc = subprocess.run(["git", "-C", repo, *args], stdout=subprocess.PIPE)
    if optional and proc.returncode == 1:
        return None
    proc.check_returncode()
    return os.fsdecode(proc.stdout).removesuffix("\n")


def conflict(repo):
    if git(repo, "config", "--get", "core.hooksPath", optional=True) is not None:
        return "core.hooksPath"
    if git(repo, "config", "--get-regexp", r"^hook\..*\.event$", "^pre-commit$", optional=True):
        return "configured pre-commit"
    if git(repo, "config", "--bool", "--get", "hook.pre-commit.enabled", optional=True) == "false":
        return "disabled pre-commit"
    return None


def git_dir(repo, flag):
    return Path(git(repo, "rev-parse", "--path-format=absolute", flag))


def check_layout(repo, common):
    if git_dir(repo, "--show-toplevel").resolve(strict=True) != repo:
        sys.exit(f"unexpected Git root: {repo}")
    dotgit = repo / ".git"
    if dotgit.is_symlink() or git_dir(repo, "--git-common-dir") != common:
        sys.exit(f"unexpected Git directory: {dotgit}")
    if dotgit != common:
        # A gitfile alone can point at an unrelated repo. Require the backlink too.
        admin = git_dir(repo, "--git-dir")
        if (admin.parent != common / "worktrees" or admin.resolve(strict=True) != admin
                or Path((admin / "gitdir").read_text().rstrip("\n")).resolve(strict=True) != dotgit):
            sys.exit(f"unregistered worktree: {repo}")


def install(source, common):
    template = source / "dot_git-template/hooks/executable_pre-commit"
    if template.resolve(strict=True) != template or not template.is_file():
        sys.exit(f"unsafe hook source: {template}")
    data = template.read_bytes()
    if not data.startswith(b"#!/usr/bin/env bash\n"):
        sys.exit(f"invalid hook source: {template}")
    hooks = common / "hooks"
    if hooks.is_symlink():
        return warn(f"symlink: {hooks}")
    hooks.mkdir(exist_ok=True)
    target = hooks / "pre-commit"
    try:
        mode = target.lstat().st_mode
    except FileNotFoundError:
        pass
    else:
        if not (stat.S_ISREG(mode) and os.access(target, os.X_OK) and target.read_bytes() == data):
            warn(f"existing or non-executable hook: {target}")
        return

    # Publish the complete executable without replacing a concurrently created hook.
    with tempfile.NamedTemporaryFile(dir=hooks) as tmp:
        tmp.write(data)
        tmp.flush()
        os.fchmod(tmp.fileno(), 0o755)
        os.link(tmp.name, target)
    print(f"dotfiles pre-commit: installed {target}", file=sys.stderr)


def main():
    source = Path(os.environ["CHEZMOI_SOURCE_DIR"]).resolve(strict=True)
    dotgit = source / ".git"
    if dotgit.is_symlink() or not dotgit.exists():
        return warn(f"no regular checkout at {source}")
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE",
                 "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX"):
        os.environ.pop(name, None)

    common = git_dir(source, "--git-common-dir")
    if common.name != ".git" or common.resolve(strict=True) != common or not common.is_dir():
        sys.exit(f"unsafe common Git directory: {common}")
    check_layout(source, common)
    # All linked worktrees share the hook, but may have different config.
    listing = git(source, "worktree", "list", "--porcelain", "-z")
    roots = [Path(s[9:]).resolve(strict=True) for s in listing.split("\0") if s.startswith("worktree ")]
    if source not in roots or common.parent not in roots:
        sys.exit("inconsistent Git worktree list")
    for root in roots:
        check_layout(root, common)
        reason = conflict(root)
        if reason:
            return warn(f"{reason} in {root}")
    install(source, common)


if __name__ == "__main__":
    main()
