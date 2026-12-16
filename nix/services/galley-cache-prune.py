#!/usr/bin/env python3
"""Delete Galley agent Cargo target dirs that nothing has built into lately.

Each Galley lane builds into ~/.cache/galley-agent-target-g<NNN>, and each one
grows to 20-28 GB. Galley's lane rules tell a lane to `cargo clean` its own on
the way out, but a lane that stops early leaves it behind, and those are what
filled / four times between October and December 2026 -- on 2 Dec all the way,
which took postgresql down with "No space left on device".

So this goes by age, not by whether the lane's worktree still exists: worktrees
outlive their lanes too. A target dir is only a cache; deleting one costs a
rebuild, never work. Still, it never deletes a dir that:

- has anything written in it within --days (cargo touches target/*/ and its
  .fingerprint/ and deps/ subdirs on every build), or
- is named as CARGO_TARGET_DIR by a process running right now.

Only paths matching TARGET_GLOB directly under ~/.cache are considered, and
symlinks are skipped, so a bad argument cannot point this anywhere else.

Prints one line per dir and a summary; prints JSON with --json for the caller.
"""
import argparse, glob, json, os, shutil, sys, time

CACHE = os.path.expanduser("~/.cache")
TARGET_GLOB = "galley-agent-target-g*"
# Deep enough to reach target/debug/{deps,.fingerprint,incremental}, shallow
# enough that the walk over a 28 GB tree stays quick.
SCAN_DEPTH = 3


def newest_mtime(path):
    newest = os.lstat(path).st_mtime
    base = path.rstrip("/").count("/")
    for root, dirs, files in os.walk(path):
        if root.count("/") - base >= SCAN_DEPTH:
            dirs[:] = []
        for name in dirs + files:
            try:
                newest = max(newest, os.lstat(os.path.join(root, name)).st_mtime)
            except OSError:
                pass
    return newest


def targets_in_use():
    """CARGO_TARGET_DIR of every process of ours that is running now."""
    used = set()
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/environ", "rb") as f:
                env = f.read().split(b"\0")
        except OSError:
            continue  # gone, or not ours
        for kv in env:
            if kv.startswith(b"CARGO_TARGET_DIR="):
                val = kv.split(b"=", 1)[1].decode(errors="replace")
                used.add(os.path.realpath(os.path.expanduser(val)))
    return used


def du(path):
    total = 0
    for root, _, files in os.walk(path):
        for name in files:
            try:
                total += os.lstat(os.path.join(root, name)).st_blocks * 512
            except OSError:
                pass
    return total


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=float, required=True,
                    help="delete dirs with nothing written in this many days")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()

    cutoff = time.time() - a.days * 86400
    in_use = targets_in_use()
    removed, kept = [], []
    for path in sorted(glob.glob(os.path.join(CACHE, TARGET_GLOB))):
        name = os.path.basename(path)
        if os.path.islink(path) or not os.path.isdir(path):
            continue
        if os.path.realpath(path) in in_use:
            kept.append((name, "a running process builds into it"))
            continue
        newest = newest_mtime(path)
        age_d = (time.time() - newest) / 86400
        if newest > cutoff:
            kept.append((name, f"written {age_d:.1f}d ago"))
            continue
        size = du(path)
        if not a.dry_run:
            shutil.rmtree(path, ignore_errors=True)
            if os.path.exists(path):
                kept.append((name, "rmtree left it behind"))
                continue
        removed.append((name, size, age_d))

    freed = sum(s for _, s, _ in removed)
    if a.json:
        json.dump({"removed": [{"name": n, "bytes": s, "idle_days": round(d, 1)} for n, s, d in removed],
                   "kept": [{"name": n, "why": w} for n, w in kept],
                   "freed_bytes": freed, "dry_run": a.dry_run}, sys.stdout)
        print()
        return 0
    verb = "would remove" if a.dry_run else "removed"
    for n, s, d in removed:
        print(f"{verb} {n}: {s / 2**30:.1f} GiB, idle {d:.1f}d")
    for n, w in kept:
        print(f"kept {n}: {w}")
    print(f"{verb} {len(removed)} dir(s), {freed / 2**30:.1f} GiB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
