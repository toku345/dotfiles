"""Run one reviewed Homebrew Formula upgrade from this checkout."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time


APPLY_VERSION = "Homebrew 7.0.20"
APPLY_SYSTEMS = {"Linux aarch64", "Darwin arm64"}
APPLY_PLATFORM_BLOCKER = (
    f"Only plan is supported here; apply requires Linux ARM64 or Apple Silicon with {APPLY_VERSION}"
)
PLAN_SCHEMA = 2
PLAN_SYSTEMS = {"Darwin arm64", "Darwin x86_64", "Linux aarch64", "Linux x86_64"}
NAME = r"[a-z0-9][a-z0-9+_.@-]*"
VERSION = r"[A-Za-z0-9][A-Za-z0-9+_.@-]*"
RESERVED = {"gh", "codex", "claude", "claude-code"}
POLICY = (
    "NO_AUTO_UPDATE",
    "NO_INSTALLED_DEPENDENTS_CHECK",
    "VERIFY_ATTESTATIONS",
    "NO_INSTALL_CLEANUP",
)
UPGRADE_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
UPGRADE_POLL_SECONDS = 0.25
UPGRADE_DRAIN_SECONDS = 5
DEPENDENT_WARNING = (
    'Warning: `$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` is set: not checking for outdated',
    "dependents or dependents with broken linkage!",
)
PKGCONF_WARNING = "Warning: pkgconf would be reinstalled due to macOS version mismatch"
MANIFEST_HEADER = "==> Downloading bottle manifests"
INSTALL = "install dependency"
UPGRADE = "upgrade dependency"
REQUESTED = "upgrade requested"
HEADINGS = {
    r"==> Would install ([1-9][0-9]*) dependenc(?:y|ies):": INSTALL,
    r"==> Would upgrade ([1-9][0-9]*) dependenc(?:y|ies):": UPGRADE,
    r"==> Would upgrade ([1-9][0-9]*) requested outdated packages?": REQUESTED,
}


class Blocked(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Blocked(reason)


def canonical_name(name):
    require(re.fullmatch(NAME, name) and name not in RESERVED,
            f"Formula is outside the delegated scope: {name!r}")
    return name


def invoke(argv, env):
    return subprocess.run(argv, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, errors="replace", check=False)


def run_upgrade(argv, env):
    received = None
    process = None

    def record_signal(signum, frame):
        nonlocal received
        if received is None:
            received = signal.Signals(signum)

    previous = {signum: signal.signal(signum, record_signal) for signum in UPGRADE_SIGNALS}
    try:
        if received is not None:
            return None, f"Upgrade cancelled before startup ({received.name})"
        process = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, errors="replace", start_new_session=True)
        deadline = None
        interruption = None
        while True:
            status = process.poll()
            now = time.monotonic()
            if received is not None and interruption is None:
                interruption = f"Upgrade interrupted ({received.name})"
                limit = now + UPGRADE_DRAIN_SECONDS
                deadline = min(deadline, limit) if deadline is not None else limit
                if status is None:
                    try:
                        os.killpg(process.pid, received)
                    except ProcessLookupError:
                        pass
                    except OSError as error:
                        interruption += f"; signal forwarding failed: {error}"
            if status is not None and deadline is None:
                deadline = now + UPGRADE_DRAIN_SECONDS
            timeout = UPGRADE_POLL_SECONDS
            if deadline is not None:
                if now >= deadline:
                    reason = interruption or "Upgrade output remained open after brew exited"
                    if status is None:
                        reason += "; brew exit unconfirmed after waiting"
                    return status, reason
                timeout = min(timeout, deadline - now)
            try:
                stdout, stderr = process.communicate(timeout=timeout)
            except subprocess.TimeoutExpired:
                continue
            print(display(stdout + stderr), end="", file=sys.stderr)
            break
        status = process.returncode
        if received is not None:
            return status, interruption or f"Upgrade interrupted ({received.name})"
        if status < 0 or status in {128 + signum for signum in UPGRADE_SIGNALS}:
            return status, f"brew exited due to a signal (status {status})"
        try:
            os.killpg(process.pid, 0)
        except ProcessLookupError:
            if received is None:
                return status, None
            return status, f"Upgrade interrupted ({received.name})"
        except OSError as error:
            return status, f"Could not confirm upgrade process group exit: {error}"
        return status, "Upgrade process group still contains processes"
    finally:
        if process is not None:
            # Avoid Popen's context manager, which would wait without a deadline.
            process.stdout.close()
            process.stderr.close()
        for signum, handler in previous.items():
            signal.signal(signum, handler)


def display(text):
    # Never relay terminal escapes supplied by a tool.
    return "".join(c if c.isprintable() or c in "\n\t" else "?" for c in text)


def encoded(value):
    return (json.dumps(value, sort_keys=True, ensure_ascii=True) + "\n").encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def parse_plan(stdout, stderr, target, *, macos):
    changes, manifests, notices = {}, [], []
    section, remaining = None, 0
    seen_sections = set()
    reading_manifest = False
    for stream in (stdout, stderr):
        lines = iter(stream.splitlines())
        for line in lines:
            if not line.strip():
                continue
            if line == DEPENDENT_WARNING[0]:
                require(next(lines, None) == DEPENDENT_WARNING[1],
                        "Incomplete dependents diagnostic")
                notices.append("\n".join(DEPENDENT_WARNING))
                continue
            if macos and line == PKGCONF_WARNING:
                notices.append(line)
                continue
            if line == MANIFEST_HEADER:
                reading_manifest = True
                continue
            manifest = re.fullmatch(rf"✔︎ Bottle Manifest ({NAME}) \(({VERSION})\)", line)
            if reading_manifest and manifest:
                manifests.append(manifest.groups())
                continue
            reading_manifest = False
            heading = next(((m, action) for pattern, action in HEADINGS.items()
                            if (m := re.fullmatch(pattern, line))), None)
            if heading:
                match, action = heading
                require(remaining == 0 and action not in seen_sections,
                        "Repeated or incomplete dry-run section")
                section, remaining = action, int(match[1])
                seen_sections.add(action)
                continue
            versions = (rf"({NAME})\s+({VERSION})" if section == INSTALL else
                        rf"({NAME})\s+({VERSION})\s+->\s+({VERSION})(?:\s+\([0-9.]+[KMGTP]?B\))?")
            entry = re.fullmatch(versions, line.strip())
            require(remaining and entry, f"Unsupported dry-run output: {display(line)}")
            name, *values = entry.groups()
            canonical_name(name)
            require(name not in changes, f"Repeated Formula in dry-run: {name}")
            old, new = (None, values[0]) if section == INSTALL else values
            require(old != new, f"Same-version operation in dry-run: {name}")
            changes[name] = {"operation": section, "old": old, "new": new}
            remaining -= 1
        require(remaining == 0, "Incomplete dry-run section")
        reading_manifest = False
    requested = [name for name, change in changes.items()
                 if change["operation"] == REQUESTED]
    require(requested == [target], "The dry-run does not name exactly the requested Formula")
    require(all(name in changes and changes[name]["new"] == version
                for name, version in manifests), "Unexpected Bottle manifest")
    return changes, notices


class Homebrew:
    def __init__(self):
        self.env = dict(os.environ, HOMEBREW_NO_INSTALL_CLEANUP="1", NO_COLOR="1")
        self.brew = shutil.which("brew")
        require(self.brew, "Homebrew executable is missing")
        self.brew = str(Path(self.brew).resolve(strict=True))
        self.version = self.read("--version").strip()
        self.system = self.read_system()
        require(self.system in PLAN_SYSTEMS
                and re.fullmatch(r"Homebrew [0-9]+\.[0-9]+\.[0-9]+", self.version),
                "Plan requires macOS or Linux and a stable Homebrew version")
        self.prefix = Path(self.read("--prefix").strip())
        self.cellar = Path(self.read("--cellar").strip())
        require(self.prefix.is_absolute() and self.cellar.is_absolute(),
                "Homebrew prefix or Cellar is invalid")
        self.env["PATH"] = str(self.prefix / "bin") + os.pathsep + self.env["PATH"]
        self.env["HOMEBREW_PATH"] = self.env["PATH"]
        gh = self.prefix / "bin" / "gh"
        require(gh.is_file() and os.access(gh, os.X_OK),
                "Homebrew prefix/bin/gh is missing or not executable")
        self.gh = str(gh.resolve(strict=True))
        self.config = self.read("config").splitlines()
        missing = [f"HOMEBREW_{key}" for key in POLICY if f"HOMEBREW_{key}: set" not in self.config]
        require(not missing, f"Required Homebrew settings are not effective: {', '.join(missing)}")
        macos_lines = [line for line in self.config if line.startswith("macOS: ")]
        self.macos = macos_lines[0].removeprefix("macOS: ") if len(macos_lines) == 1 else None
        self.config = sorted(line for line in self.config if line.startswith("HOMEBREW_"))
        forbidden = ("NO_VERIFY_ATTESTATIONS", "BUILD_FROM_SOURCE", "BUILD_BOTTLE",
                     "FORCE_BOTTLE", "NO_INSTALL_FROM_API", "NO_ASK")
        require(not any(self.env.get("HOMEBREW_" + key)
                        or any(line.startswith(f"HOMEBREW_{key}:") for line in self.config)
                        for key in forbidden), "An incompatible Homebrew setting is active")
        auth = invoke([str(gh), "auth", "status", "--hostname", "github.com"], self.env)
        if auth.returncode:
            diagnostic = auth.stderr + auth.stdout
            network = ("could not resolve", "lookup ", "socket:", "operation not permitted",
                       "temporary failure in name resolution", "permission denied")
            if any(marker in diagnostic.lower() for marker in network):
                raise Blocked("GitHub authentication unverified: network or access denied")
            raise Blocked("GitHub authentication unverified; check the same Homebrew gh")

    def read_system(self):
        result = invoke(["uname", "-sm"], self.env)
        require(result.returncode == 0, "Could not determine the target platform")
        return result.stdout.strip()

    def command(self, *args):
        return invoke([self.brew, *args], self.env)

    def supports_apply_platform(self):
        return self.system in APPLY_SYSTEMS and self.version == APPLY_VERSION

    def read(self, *args):
        result = self.command(*args)
        require(result.returncode == 0 and not result.stderr.strip(),
                f"Homebrew {' '.join(args)} failed or emitted a diagnostic: "
                f"{display(result.stderr.strip())}")
        return result.stdout

    def environment(self):
        # Compare configuration and search paths without persisting their contents.
        context = [os.getcwd(), str(Path(sys.executable).resolve()), *(self.env.get(k) for k in
                   ("HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
                    "XDG_STATE_HOME", "PATH")), self.config]
        return {"hostname": socket.gethostname(), "uid": os.geteuid(),
                "brew": self.brew, "gh": self.gh, "prefix": str(self.prefix),
                "cellar": str(self.cellar), "brew_version": self.version, "system": self.system,
                "context_sha256": digest(encoded(context))}

    def inventory(self):
        entries = {}
        inventory = json.loads(self.read("list", "--versions", "--json", "--formula"))
        for entry in inventory["formulae"]:
            name = entry["name"]
            versions = entry["versions"]
            require(isinstance(versions, list) and versions and name not in entries,
                    "Invalid installed Formula inventory")
            entries[name] = {**entry, "versions": sorted(versions)}
        return entries

    def metadata(self, name):
        canonical_name(name)
        entries = json.loads(self.read("info", "--json=v2", "--formula", name))["formulae"]
        require(len(entries) == 1, f"Cannot identify Formula: {name}")
        entry = entries[0]
        require(entry["name"] == name and entry["full_name"] in (name, f"homebrew/core/{name}")
                and entry["tap"] == "homebrew/core" and not entry["pinned"]
                and not entry.get("disabled") and not entry.get("deprecated"),
                f"Formula is not an eligible, canonical Core Formula: {name}")
        return entry

    def bottle(self, name, version, entry):
        candidate = entry["versions"]["stable"]
        if entry["revision"]:
            candidate += f"_{entry['revision']}"
        require(candidate == version, f"Bottle version differs from dry-run: {name}")
        cache = Path(self.read("--cache", "--formula", name).strip())
        pattern = (rf"(?:[0-9a-f]{{64}}--)?{re.escape(name)}--{re.escape(version)}"
                   r"\.([a-z0-9_]+)\.bottle(?:\.[0-9]+)?\.tar\.gz")
        match = re.fullmatch(pattern, cache.name)
        require(cache.is_absolute() and match, f"No selected Bottle: {name}")
        tag = match[1]
        bottle = entry["bottle"]["stable"]["files"].get(tag)
        require(isinstance(bottle, dict), f"Selected Bottle tag is absent from Core metadata: {tag}")
        checksum = bottle["sha256"]
        require(isinstance(checksum, str) and re.fullmatch(r"[0-9a-f]{64}", checksum)
                and bottle["url"].startswith("https://ghcr.io/v2/homebrew/core/")
                and bottle["url"].endswith(f"/blobs/sha256:{checksum}")
                and bottle["cellar"] in (":any", ":any_skip_relocation", str(self.cellar)),
                f"Bottle provenance metadata or Cellar is incompatible: {name}")
        return {"tag": tag, "sha256": checksum, "url": bottle["url"]}

    def plan(self, name):
        canonical_name(name)
        before = self.inventory()
        require(name in before, f"Formula is not installed under its canonical name: {name}")
        blockers = []
        supported_platform = self.supports_apply_platform()
        mac_apply = supported_platform and self.system == "Darwin arm64"
        if not supported_platform:
            blockers.append(APPLY_PLATFORM_BLOCKER)
        pkgconf = None
        if mac_apply:
            try:
                current_os = re.fullmatch(r"([0-9]+)(?:\.[0-9]+)+-\S+", self.macos or "")
                require(current_os, "macOS version unverified")
                pkgconf = self.pkgconf_receipt(before)
                if pkgconf and pkgconf["os_major"] != current_os[1]:
                    blockers.append("pkgconf was built on a different macOS major version")
            except (Blocked, OSError, ValueError, TypeError) as error:
                blockers.append(f"macOS or pkgconf state unverified: {error}")
        root = self.metadata(name)
        # Check the requested Bottle before Homebrew can evaluate the upgrade.
        revision = f"_{root['revision']}" if root["revision"] else ""
        self.bottle(name, root["versions"]["stable"] + revision, root)
        result = self.command("upgrade", "--dry-run", "--formula", name)
        require(result.returncode == 0, f"Dry-run failed: {display(result.stderr + result.stdout)}")
        try:
            changes, notices = parse_plan(result.stdout, result.stderr, name,
                                          macos=self.system.startswith("Darwin "))
        except Blocked:
            print(display(result.stdout + result.stderr), end="", file=sys.stderr)
            raise
        for formula, change in changes.items():
            installed = before.get(formula, {})
            require((change["old"] == installed.get("optlinked_version")
                     and change["new"] not in installed["versions"])
                    if change["old"] else not installed,
                    f"Dry-run does not match installed state: {formula}")
            entry = root if formula == name else self.metadata(formula)
            change["bottle"] = self.bottle(formula, change["new"], entry)
        require(self.inventory() == before, "Installed Formulae changed during planning")
        if PKGCONF_WARNING in notices:
            blockers.append(PKGCONF_WARNING)
        if mac_apply:
            if changes.keys() != {name}:
                blockers.append("macOS apply requires a single Formula with no dependency changes")
            if name == "pkgconf":
                blockers.append("macOS apply does not delegate pkgconf updates")
            if not blockers:
                require(self.pkgconf_receipt(before) == pkgconf,
                        "pkgconf receipt changed during planning")
        return {"schema": PLAN_SCHEMA, "target": name, "environment": self.environment(),
                "inventory": before, "changes": changes, "notices": notices,
                "apply_blockers": blockers, "macos": self.macos, "pkgconf": pkgconf}

    def linkage(self, *names):
        env = dict(self.env, HOMEBREW_DEVELOPER="1")
        result = invoke([self.brew, "linkage", "--test", *names], env)
        output = result.stdout + result.stderr
        print(display(output), end="", file=sys.stderr)
        broken = re.search(r"(?m)^\s*(?:Missing libraries|Broken dependencies):", output)
        advisory = undeclared_only(output) if not broken else False
        return {"exit_code": result.returncode,
                "acceptable": not broken and (result.returncode == 0 or
                                              (result.returncode == 1 and advisory)),
                "undeclared_only": advisory}

    def active_keg(self, name, version):
        keg = (self.prefix / "opt" / name).resolve(strict=True)
        require(keg == self.cellar.resolve() / name / version, f"Active keg differs: {name}")
        return keg

    def pkgconf_receipt(self, inventory):
        if "pkgconf" not in inventory:
            return None
        entry = inventory["pkgconf"]
        version = entry.get("optlinked_version")
        require(isinstance(version, str) and re.fullmatch(VERSION, version)
                and version in entry["versions"],
                "Active pkgconf version unverified")
        # Homebrew reads the opt-linked receipt first and falls back to other kegs.
        # Delegate only when the first choice is verifiable.
        require((self.prefix / "opt" / "pkgconf").is_symlink(), "Active pkgconf link unverified")
        path = self.active_keg("pkgconf", version) / "INSTALL_RECEIPT.json"
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as receipt:
            info = os.fstat(receipt.fileno())
            require(stat.S_ISREG(info.st_mode), "pkgconf receipt is not a regular file")
            data = receipt.read()
        tab = json.loads(data)
        built_on = tab.get("built_on") if isinstance(tab, dict) else None
        os_version = built_on.get("os_version") if isinstance(built_on, dict) else None
        match = re.fullmatch(r"(?:macOS )?([0-9]+)(?:\.[0-9]+)*", os_version or "")
        require(match, "pkgconf receipt does not identify its macOS major version")
        return {"os_major": match[1], "sha256": digest(data), "device": info.st_dev,
                "inode": info.st_ino, "mtime_ns": info.st_mtime_ns, "ctime_ns": info.st_ctime_ns}

    def verify_keg(self, name, version):
        keg = self.active_keg(name, version)
        receipt = json.loads((keg / "INSTALL_RECEIPT.json").read_text())
        require(receipt.get("poured_from_bottle") is True
                and receipt["source"]["tap"] == "homebrew/core",
                f"Expected an installed Core Bottle: {name}")

    def apply(self, approved):
        require(self.supports_apply_platform(), APPLY_PLATFORM_BLOCKER)
        target = approved["target"]
        current = self.plan(target)
        require(not current["apply_blockers"], "; ".join(current["apply_blockers"]))
        require(current == approved, "Plan changed; obtain a new approval")
        require("HOMEBREW_NO_INSTALL_CLEANUP: set" in self.read("config").splitlines(),
                "HOMEBREW_NO_INSTALL_CLEANUP is not effective; upgrade cancelled")
        status, unverified = run_upgrade([self.brew, "upgrade", "--formula", target], self.env)
        if unverified:
            print(json.dumps({"upgrade_exit": status, "changed": None, "linkage": {},
                              "errors": [f"{unverified}. Installed state and linkage unverified"]},
                             ensure_ascii=False))
            return 1
        return self.verify_after(current, status)

    def verify_after(self, plan, status):
        expected = plan["changes"]
        before = plan["inventory"]
        mac_apply = self.system == "Darwin arm64"
        errors = []
        try:
            after = self.inventory()
            changed = {name for name in before.keys() | after.keys()
                       if before.get(name) != after.get(name)}
        except (OSError, Blocked, ValueError) as error:
            after, changed = None, set()
            errors.append(f"Installed state unverified: {error}")
        if after is not None:
            if mac_apply:
                try:
                    if self.pkgconf_receipt(after) != plan["pkgconf"]:
                        changed.add("pkgconf")
                except (OSError, Blocked, ValueError, TypeError) as error:
                    errors.append(f"pkgconf receipt unverified: {error}")
            if changed != expected.keys():
                errors.append("Changed Formulae differ from the approved plan")
            for name in sorted(changed & expected.keys()):
                version = expected[name]["new"]
                try:
                    installed = after.get(name, {})
                    old_versions = before.get(name, {}).get("versions", ())
                    require(installed.get("optlinked_version") == version
                            and set(installed.get("versions", ())) == set(old_versions) | {version},
                            f"Installed versions differ for {name}")
                    self.verify_keg(name, version)
                except (OSError, Blocked, ValueError, KeyError, TypeError) as error:
                    errors.append(str(error))
        links = {}
        if changed or after is None or mac_apply:
            # On macOS, inspect the planned target even if only pkgconf changed.
            targets = changed | expected.keys() if mac_apply else changed or expected
            candidates = sorted(name for name in targets
                                if re.fullmatch(NAME, name) and name not in RESERVED)
            for label, names in (("targets", candidates), ("all", [])):
                if label == "targets" and not names:
                    errors.append("Target linkage unverified")
                    continue
                try:
                    links[label] = self.linkage(*names)
                    if not links[label]["acceptable"]:
                        errors.append(f"Linkage failed: {label}")
                except OSError as error:
                    errors.append(f"Linkage unverified ({label}): {error}")
        print(json.dumps({"upgrade_exit": status, "changed": sorted(changed),
                          "linkage": links, "errors": errors}, ensure_ascii=False))
        return 1 if status or errors else 0


def undeclared_only(output):
    found = False
    section = False
    for line in output.splitlines():
        if not line.strip() or line.startswith("==> Checking "):
            section = False
        elif line == "Undeclared dependencies with linkage:":
            section = True
        elif section and line.startswith("  ") and line.strip():
            found = True
        else:
            return False
    return found


def load_approved(path, sha256):
    require(re.fullmatch(r"[0-9a-f]{64}", sha256), "Invalid approved SHA-256")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as plan:
        mode = os.fstat(plan.fileno())
        require(stat.S_ISREG(mode.st_mode) and stat.S_IMODE(mode.st_mode) == 0o600
                and mode.st_uid == os.geteuid(), "Plan is not a private regular file")
        raw = plan.read()
    require(digest(raw) == sha256, "Approved SHA-256 does not match the plan")
    approved = json.loads(raw)
    require(isinstance(approved, dict) and approved.get("schema") == PLAN_SCHEMA
            and isinstance(approved.get("target"), str), "Unsupported plan format")
    canonical_name(approved["target"])
    return approved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    plan = sub.add_parser("plan")
    plan.add_argument("formula")
    apply = sub.add_parser("apply")
    apply.add_argument("--plan", required=True, type=Path)
    apply.add_argument("--sha256", required=True)
    args = parser.parse_args()
    try:
        if args.command == "apply":
            approved = load_approved(args.plan, args.sha256)
            return Homebrew().apply(approved)
        name = canonical_name(args.formula)
        brew = Homebrew()
        result = brew.plan(name)
        data = encoded(result)
        with tempfile.NamedTemporaryFile(prefix="homebrew-formula-", suffix=".json",
                                         delete=False) as output:
            output.write(data)
        print(json.dumps({"plan": output.name, "sha256": digest(data),
                          "target": name, "system": brew.system, "brew_version": brew.version,
                          "apply_supported": not result["apply_blockers"],
                          "apply_blockers": result["apply_blockers"], "changes": result["changes"],
                          "notices": result["notices"]}, ensure_ascii=False))
        return 0
    except (Blocked, OSError, ValueError, KeyError, TypeError) as error:
        print(display(str(error)), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
