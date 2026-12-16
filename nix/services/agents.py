#!/usr/bin/env python3
"""agents: which coding agents are running on this box, and what each is doing.

  agents [list] [--json]           every agent, registered or not
  agents run NAME -- CMD [ARG...]  run CMD as a registered agent called NAME
  agents set STATE [DETAIL]        report a state (working, waiting, idle, running)
  agents clear                     remove an agent's entry
  agents claude-hook               Claude Code hook: read the event on stdin
  agents export [--every N]        write the Prometheus textfile once, or every N s

The registry is a directory, /run/user/<uid>/agents, with one JSON file per
running agent. That file is the whole contract: anything that writes one is
tracked, whatever it is written in. Three things write them here:

- Claude Code, through the agent-registry hook (nix/claude-hooks/), named in
  ~/.claude/settings.json.
- Pi, through the agent-registry extension (nix/pi-extensions/).
- `agents run`, for anything else. It runs the command in its own scope under
  agents.slice, so its CPU and memory are accounted and it can be stopped as
  a unit, and exports AGENT_ID and AGENT_PID to it. Inside, `agents set
  working` and the like report finer states. A Claude Code or Pi started under
  `agents run` updates that same entry instead of adding a second.

An entry names its process by pid and the kernel's start time for that pid,
so an entry whose process has gone, or whose pid was reused, is dropped the
next time anything reads the registry. An agent that crashes leaves nothing
behind for longer than that.

A process scan finds agents that never registered (a session started before
the hook was set up, an agent with no adapter) and lists them as
"unregistered". The kinds it recognises are in KINDS.

States:
  working   the agent is doing something
  waiting   the agent is blocked on a person: a permission, a question
  idle      the agent finished and is waiting for the next prompt
  running   alive, state unknown (an `agents run` command that reports nothing)

The hook subcommands always exit 0: a broken registry must never get in a
session's way.
"""

import argparse
import fcntl
import json
import os
import pwd
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path

REGISTRY = Path(f"/run/user/{os.getuid()}/agents")
METRICS = Path(os.environ.get("AGENTS_METRICS_DIR", "/run/agent-metrics"))
STATES = ("working", "waiting", "idle", "running")
CLK_TCK = os.sysconf("SC_CLK_TCK")


# ── Processes ────────────────────────────────────────────────────────────


def stat_fields(pid):
    """/proc/<pid>/stat from field 3 (state) on; None if the process is gone."""
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    except (OSError, IndexError):
        return None


def start_ticks(pid):
    fields = stat_fields(pid)
    return int(fields[19]) if fields else None


def parent(pid):
    fields = stat_fields(pid)
    return int(fields[1]) if fields else 0


def alive(pid, start):
    return start is not None and start_ticks(pid) == start


def argv(pid):
    try:
        raw = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return []
    return [a.decode(errors="replace") for a in raw.split(b"\0") if a]


def exe(pid):
    try:
        return os.readlink(f"/proc/{pid}/exe")
    except OSError:
        return ""


def cwd_of(pid):
    try:
        return os.readlink(f"/proc/{pid}/cwd")
    except OSError:
        return ""


def started_at(ticks):
    """A pid's start time in ticks since boot, as a Unix time."""
    for line in Path("/proc/stat").read_text().splitlines():
        if line.startswith("btime "):
            return int(line.split()[1]) + ticks / CLK_TCK
    return time.time()


def kind_of(pid):
    """Which agent a process is, or None.

    Claude Code's native build runs as ~/.local/share/claude/versions/<n>, so
    the executable path counts as well as argv[0]. Pi runs as node with its
    cli.js. `claude remote-control` is a server that spawns sessions, not a
    session; its sessions are found on their own.
    """
    args = argv(pid)
    if not args:
        return None
    name = os.path.basename(args[0])
    path = exe(pid)
    if name == "claude" or "/claude/versions/" in path or "/claude/versions/" in args[0]:
        return None if "remote-control" in args[1:2] else "claude"
    if name == "pi" or (
        name == "node" and len(args) > 1 and "pi-coding-agent" in args[1] and args[1].endswith("cli.js")
    ):
        return "pi"
    if name in ("opencode", ".opencode-wrapped") or os.path.basename(path).endswith("opencode"):
        return "opencode"
    if name == "codex" or os.path.basename(path) == "codex":
        return "codex"
    return None


KINDS = ("claude", "pi", "opencode", "codex")


def ancestor_of_kind(pid, kind, depth=12):
    """The nearest ancestor of pid (pid itself included) that is a `kind` agent."""
    while pid > 1 and depth:
        if kind_of(pid) == kind:
            return pid
        pid = parent(pid)
        depth -= 1
    return None


def scan():
    """Every agent process: {pid: kind}. A process whose ancestor is an agent
    of the same kind is part of that agent (Claude Code re-executes itself for
    ripgrep, for one), so only the outermost one counts."""
    found = {}
    for entry in os.scandir("/proc"):
        if entry.name.isdigit():
            kind = kind_of(int(entry.name))
            if kind:
                found[int(entry.name)] = kind
    outer = {}
    for pid, kind in found.items():
        up, depth = parent(pid), 12
        while up > 1 and depth and found.get(up) != kind:
            up, depth = parent(up), depth - 1
        if not (up > 1 and depth):
            outer[pid] = kind
    return outer


def owner(pid):
    try:
        return pwd.getpwuid(os.stat(f"/proc/{pid}").st_uid).pw_name
    except (OSError, KeyError):
        return "?"


def project(cwd):
    """The repo a directory belongs to, by name: a worktree reports its main
    checkout, so the sessions in a repo's worktrees group under the repo."""
    if not cwd:
        return ""
    try:
        common = subprocess.run(
            ["git", "-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, timeout=2,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        common = ""
    if common.endswith("/.git"):
        return os.path.basename(common[: -len("/.git")])
    return os.path.basename(cwd.rstrip("/")) or cwd


# ── Registry ─────────────────────────────────────────────────────────────


def locked():
    REGISTRY.mkdir(mode=0o700, parents=True, exist_ok=True)
    handle = open(REGISTRY / ".lock", "w")
    fcntl.flock(handle, fcntl.LOCK_EX)
    return handle


def path_for(agent_id):
    return REGISTRY / f"{agent_id.replace('/', '_')}.json"


def read(agent_id):
    try:
        return json.loads(path_for(agent_id).read_text())
    except (OSError, ValueError):
        return None


def write(entry):
    target = path_for(entry["id"])
    tmp = target.with_suffix(".tmp")
    tmp.write_text(json.dumps(entry))
    os.replace(tmp, target)


def entries():
    """The live entries, dropping any whose process has gone."""
    live = []
    if not REGISTRY.exists():
        return live
    for path in REGISTRY.glob("*.json"):
        try:
            entry = json.loads(path.read_text())
            ok = alive(int(entry["pid"]), entry.get("start"))
        except (OSError, ValueError, KeyError, TypeError):
            ok, entry = False, None
        if ok:
            live.append(entry)
        else:
            path.unlink(missing_ok=True)
    return live


def wrapped(pid):
    """The id `agents run` gave this process, if it is the one it started."""
    agent_id = os.environ.get("AGENT_ID")
    if agent_id and os.environ.get("AGENT_PID") == str(pid):
        return agent_id
    return None


def report(agent_id, pid, state, kind=None, name=None, cwd=None, session=None, detail=None):
    """Create or update one entry. A wrapped process reports to its wrapper's entry."""
    agent_id = wrapped(pid) or agent_id
    with locked():
        entry = read(agent_id)
        start = start_ticks(pid)
        if entry is None or entry.get("pid") != pid or entry.get("start") != start:
            cwd = cwd or cwd_of(pid)
            entry = {
                "id": agent_id,
                "kind": kind or "custom",
                "name": name or project(cwd),
                "pid": pid,
                "start": start,
                "started": started_at(start) if start else time.time(),
                "cwd": cwd,
                "state": None,
                "since": None,
                "detail": "",
            }
        for key, value in (("kind", kind), ("name", name), ("cwd", cwd), ("session", session)):
            if value and entry.get(key) in (None, "", "custom"):
                entry[key] = value
        if session:
            entry["session"] = session
        now = time.time()
        if entry["state"] != state:
            entry["state"], entry["since"] = state, now
        if detail is not None:
            entry["detail"] = detail
        entry["updated"] = now
        write(entry)


def remove(agent_id, pid):
    """Drop an entry; a wrapped process only goes idle, as its wrapper still runs."""
    if wrapped(pid):
        report(agent_id, pid, "idle")
        return
    with locked():
        path_for(agent_id).unlink(missing_ok=True)


# ── Views ────────────────────────────────────────────────────────────────


def everything():
    """Registered entries plus the agent processes no entry accounts for."""
    agents = entries()
    pids = {e["pid"] for e in agents}
    me = pwd.getpwuid(os.getuid()).pw_name
    for e in agents:
        e["registered"] = True
        e["user"] = me
    for pid, kind in scan().items():
        if pid in pids:
            continue
        start = start_ticks(pid)
        cwd = cwd_of(pid)
        agents.append({
            "id": f"{kind}-pid{pid}",
            "kind": kind,
            "name": project(cwd) if cwd else "?",
            "pid": pid,
            "start": start,
            "started": started_at(start) if start else None,
            "cwd": cwd,
            "state": "unregistered",
            "since": started_at(start) if start else None,
            "detail": " ".join(argv(pid))[:120],
            "registered": False,
            "user": owner(pid),
        })
    return sorted(agents, key=lambda e: (e["state"] != "waiting", e["kind"], e["name"]))


def ago(t):
    if not t:
        return "-"
    s = int(time.time() - t)
    for unit, size in (("d", 86400), ("h", 3600), ("m", 60)):
        if s >= size:
            return f"{s // size}{unit}"
    return f"{s}s"


def cmd_list(args):
    agents = everything()
    if args.json:
        print(json.dumps(agents, indent=2))
        return 0
    if not agents:
        print("no agents running")
        return 0
    home = str(Path.home())
    me = pwd.getpwuid(os.getuid()).pw_name
    rows = [("KIND", "NAME", "STATE", "FOR", "PID", "WHERE")]
    for e in agents:
        where = (e.get("cwd") or "").replace(home, "~", 1)
        if e.get("user") not in (me, None):
            where = f"({e['user']}) {where}"
        state = e["state"] or "-"
        if e.get("detail") and e["registered"]:
            where = f"{where}  {e['detail']}"
        rows.append((e["kind"], e["name"], state, ago(e.get("since")), str(e["pid"]), where))
    widths = [max(len(r[i]) for r in rows) for i in range(5)]
    for r in rows:
        print("  ".join(c.ljust(w) for c, w in zip(r, widths)) + "  " + r[5])
    return 0


def label(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def metrics():
    agents = everything()
    lines = [
        "# HELP agent_info One series per running coding agent, labelled with what it is doing.",
        "# TYPE agent_info gauge",
    ]
    counts = {}
    for e in agents:
        labels = ",".join(
            f'{k}="{label(v)}"'
            for k, v in (
                ("id", e["id"]), ("kind", e["kind"]), ("name", e["name"]),
                ("state", e["state"] or "unknown"), ("registered", str(e["registered"]).lower()),
                ("user", e.get("user", "")),
            )
        )
        lines.append(f"agent_info{{{labels}}} 1")
        key = (e["kind"], e["state"] or "unknown")
        counts[key] = counts.get(key, 0) + 1
    lines += [
        "# HELP agent_state_since_timestamp_seconds When each agent entered its current state.",
        "# TYPE agent_state_since_timestamp_seconds gauge",
    ]
    for e in agents:
        if e.get("since"):
            lines.append(f'agent_state_since_timestamp_seconds{{id="{label(e["id"])}"}} {e["since"]:.0f}')
    lines += [
        "# HELP agents_running Running agents by kind and state.",
        "# TYPE agents_running gauge",
    ]
    for (kind, state), n in sorted(counts.items()):
        lines.append(f'agents_running{{kind="{label(kind)}",state="{label(state)}"}} {n}')
    return "\n".join(lines) + "\n"


def cmd_export(args):
    target = METRICS / "agents.prom"
    while True:
        tmp = target.with_suffix(".tmp")
        tmp.write_text(metrics())
        os.replace(tmp, target)
        if not args.every:
            return 0
        time.sleep(args.every)


# ── Adapters ─────────────────────────────────────────────────────────────


def cmd_set(args):
    if args.state not in STATES:
        sys.exit(f"agents: state must be one of {', '.join(STATES)}")
    pid = args.pid or int(os.environ.get("AGENT_PID") or 0) or os.getppid()
    agent_id = args.id or os.environ.get("AGENT_ID")
    if not agent_id:
        sys.exit("agents: no AGENT_ID; run under `agents run`, or pass --id")
    report(agent_id, pid, args.state, kind=args.kind, name=args.name, cwd=args.cwd,
           session=args.session, detail=args.detail)
    return 0


def cmd_clear(args):
    pid = args.pid or int(os.environ.get("AGENT_PID") or 0) or os.getppid()
    agent_id = args.id or os.environ.get("AGENT_ID")
    if agent_id:
        remove(agent_id, pid)
    return 0


def claude_state(payload, current):
    """The state a Claude Code hook event means, "end" for the session ending,
    or None to leave the state as it is."""
    event = payload.get("hook_event_name")
    if event == "SessionEnd":
        return "end"
    if event == "SessionStart":
        return "idle"
    if event == "UserPromptSubmit":
        return "working"
    if event == "Stop":
        return "idle"
    if event == "PermissionRequest":
        return "waiting"
    if event == "PreToolUse":
        return "waiting" if payload.get("tool_name") in ("AskUserQuestion", "ExitPlanMode") else None
    if event == "PostToolUse":
        # Only a change that matters: every tool call runs this.
        return "working" if current in ("waiting", None) else None
    if event == "Notification":
        kind = str(payload.get("notification_type") or "")
        if "permission" in kind or "elicitation" in kind:
            return "waiting"
        if "idle" in kind:
            return "idle"
    return None


def cmd_claude_hook(_args):
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    session = payload.get("session_id")
    pid = ancestor_of_kind(os.getppid(), "claude")
    if not session or not pid:
        return 0
    agent_id = f"claude-{session}"
    current = (read(wrapped(pid) or agent_id) or {}).get("state")
    state = claude_state(payload, current)
    if state == "end":
        remove(agent_id, pid)
    elif state:
        report(agent_id, pid, state, kind="claude", cwd=payload.get("cwd"), session=session)
    return 0


def cmd_run(args):
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        sys.exit("agents: run NAME -- CMD [ARG...]")
    agent_id = f"{args.name}-{uuid.uuid4().hex[:8]}"
    os.environ["AGENT_ID"] = agent_id
    if os.path.exists(f"/run/user/{os.getuid()}/bus"):
        # A scope keeps this process's environment and terminal and execs the
        # command in place, so the pid stays the command's.
        command = ["systemd-run", "--user", "--scope", "--quiet", "--collect",
                   "--slice=agents.slice", f"--unit=agent-{agent_id}", "--", *command]

    def child_setup():
        os.environ["AGENT_PID"] = str(os.getpid())

    try:
        proc = subprocess.Popen(command, preexec_fn=child_setup)
    except OSError as e:
        sys.exit(f"agents: {e}")
    os.environ["AGENT_PID"] = str(proc.pid)
    report(agent_id, proc.pid, "running", kind=args.kind or "custom", name=args.name)
    # The terminal's ^C reaches the command directly; pass on what is sent to us.
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda s, _f: proc.send_signal(s))
    code = proc.wait()
    with locked():
        path_for(agent_id).unlink(missing_ok=True)
    return code if code >= 0 else 128 - code


def main():
    parser = argparse.ArgumentParser(prog="agents", description=(__doc__ or "").split("\n\n")[0])
    sub = parser.add_subparsers(dest="cmd")

    p = sub.add_parser("list", help="list running agents")
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("run", help="run a command as a registered agent")
    p.add_argument("name")
    p.add_argument("--kind", help="what to record as its kind (default: custom)")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(func=cmd_run)

    for name, func in (("set", cmd_set), ("clear", cmd_clear)):
        p = sub.add_parser(name, help="report an agent's state" if name == "set" else "remove an agent's entry")
        if name == "set":
            p.add_argument("state", help=", ".join(STATES))
            p.add_argument("detail", nargs="?", help="a short note on what it is doing")
            p.add_argument("--kind")
            p.add_argument("--name")
            p.add_argument("--cwd")
            p.add_argument("--session")
        p.add_argument("--id", help="default: $AGENT_ID")
        p.add_argument("--pid", type=int, help="default: $AGENT_PID, else the caller")
        p.set_defaults(func=func)

    p = sub.add_parser("claude-hook", help="Claude Code hook (reads the event on stdin)")
    p.set_defaults(func=cmd_claude_hook)

    p = sub.add_parser("export", help="write the Prometheus textfile")
    p.add_argument("--every", type=float, help="keep writing, every N seconds")
    p.set_defaults(func=cmd_export)

    argv_ = sys.argv[1:]
    if not argv_ or (argv_[0].startswith("-") and argv_[0] not in ("-h", "--help")):
        argv_ = ["list", *argv_]
    args = parser.parse_args(argv_)
    if args.cmd == "claude-hook":
        try:
            return args.func(args)
        except Exception:
            return 0
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
