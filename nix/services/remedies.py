#!/usr/bin/env python3
"""Fixed remedies for known failures, run as root on a timer.

alert-triage (nix/alert-triage.nix) diagnoses alerts with a model, but it has
no root and cannot merge, by design. Between October and December 2026 that
left two recurring problems with nothing that could act on them:

- A failed user@<uid>.service whose user no longer exists. After the global
  OOM on 2026-12-11 one of these, from the removed implementer user, kept the
  "systemd unit failed" alert firing for four days and was triaged four times.
  There is no user left to restart it for; `reset-failed` is all that is left.
- The root filesystem filling with Galley's Cargo target dirs, all the way on
  2026-12-02, which took postgresql down.

Each remedy here is plain code with a narrow trigger, not a model's decision,
so what runs as root is exactly what this file says. A remedy acts only when
its condition holds, does one idempotent thing, and says so on the fixes ntfy
topic. Anything it cannot fix is left to the alert. Pause with
`touch /var/lib/remedies/PAUSED`.
"""
import json, os, pwd, shutil, subprocess, sys

NTFY = os.environ.get("REMEDIES_NTFY", "http://127.0.0.1:8090/ardent-forge-fixes")
STATE_DIR = os.environ.get("STATE_DIRECTORY", "/var/lib/remedies")
USER = os.environ["REMEDIES_USER"]
PRUNE = os.environ["REMEDIES_PRUNE"]          # galley-cache-prune.py
PYTHON = os.environ.get("REMEDIES_PYTHON", sys.executable)
# Root filesystem use, as a fraction, at which Galley target dirs idle for
# PRUNE_DAYS are removed. The Grafana alert fires at 80%; this is the line
# past which waiting for a person has already cost an outage once.
DISK_HIGH = float(os.environ.get("REMEDIES_DISK_HIGH", "0.90"))
PRUNE_DAYS = os.environ.get("REMEDIES_PRUNE_DAYS", "1")


def notify(title, body, tags):
    subprocess.run(["curl", "-s", "--max-time", "10", "-H", f"Title: {title}",
                    "-H", f"Tags: {tags}", "-d", body[:1500], NTFY],
                   capture_output=True, timeout=30)


def failed_units():
    out = subprocess.run(["systemctl", "list-units", "--failed", "--plain",
                          "--no-legend", "--no-pager"],
                         capture_output=True, text=True).stdout
    return [line.split()[0] for line in out.splitlines() if line.strip()]


def orphaned_user_managers():
    """reset-failed user@<uid>.service when <uid> has no passwd entry."""
    done = []
    for unit in failed_units():
        if not (unit.startswith("user@") and unit.endswith(".service")):
            continue
        uid = unit[len("user@"):-len(".service")]
        if not uid.isdigit():
            continue
        try:
            pwd.getpwuid(int(uid))
            continue  # a real user: its failure is worth a person's look
        except KeyError:
            pass
        r = subprocess.run(["systemctl", "reset-failed", unit], capture_output=True, text=True)
        if r.returncode == 0:
            done.append(unit)
    if done:
        notify("Cleared failed units of removed users",
               f"reset-failed {', '.join(done)}: their uids have no passwd entry, "
               "so there is no user to restart them for. Their journals still "
               "hold why they failed.", "broom")
    return done


def disk_pressure():
    """Prune idle Galley target dirs when / is past DISK_HIGH."""
    u = shutil.disk_usage("/")
    used = u.used / u.total
    if used < DISK_HIGH:
        return None
    r = subprocess.run(["runuser", "-u", USER, "--", PYTHON, "-I", PRUNE,
                        "--days", PRUNE_DAYS, "--json"],
                       capture_output=True, text=True, timeout=1800)
    try:
        res = json.loads(r.stdout)
    except Exception:
        notify("Disk full and the prune failed",
               f"/ is at {used:.0%}. galley-cache-prune exited {r.returncode}: "
               f"{(r.stderr or r.stdout).strip()[-600:]}", "warning")
        return None
    if not res["removed"]:
        # Nothing of ours to take. The Grafana alert already says the disk is
        # full; repeating it every five minutes would add nothing.
        return res
    after = shutil.disk_usage("/")
    names = ", ".join(f"{x['name']} ({x['bytes'] / 2**30:.0f}G, idle {x['idle_days']}d)"
                      for x in res["removed"])
    notify(f"Freed {res['freed_bytes'] / 2**30:.0f} GiB on /",
           f"/ was at {used:.0%}, now {after.used / after.total:.0%}. Removed Galley "
           f"Cargo target dirs idle over {PRUNE_DAYS}d: {names}. Each is a cache; "
           "the lane that used it rebuilds.", "broom")
    return res


def main():
    if os.path.exists(os.path.join(STATE_DIR, "PAUSED")):
        print("paused")
        return 0
    print("orphaned user managers:", orphaned_user_managers() or "none")
    res = disk_pressure()
    print("disk pressure:", "below threshold" if res is None else
          f"freed {res['freed_bytes'] / 2**30:.1f} GiB from {len(res['removed'])} dir(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
