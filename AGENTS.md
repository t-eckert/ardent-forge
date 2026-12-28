# AGENTS.md

Guidance for coding agents working in this repository. `CLAUDE.md` imports this file, so there is one copy to maintain.

## Project

Ardent Forge is the NixOS configuration for a single Bee Link box, reached over Tailscale. It exists to be a good place to do development work: a full toolchain preinstalled, long-running Claude Code sessions over SSH/mosh, dev servers shared to the tailnet, and monitoring so it's clear what the box is doing.

It is mostly a config repo: the only thing that "runs" it is `nixos-rebuild`, and there is no CI. The one application is `notebook-door/`, the Notebook's MCP door, with its own tests (`cd notebook-door && npm test`).

The repo used to also host an agentic task-management platform (a Python backend and a SvelteKit UI), removed on 2026-08-03, and then `implementer/`, a general coding agent meant to replace its coding half, removed on 2026-12-20. Agents work better built for one project, inside that project's repo and permissions, than as one agent for the whole box. If you find a reference to `forge/`, `ui/`, `implementer/`, `uv run forge`, port 7030, or a `FORGE_*` env var, it's residue — delete it.

## Working on this repo

**A push to `main` deploys the box.** `af-rebuild.service` (`nix/services/deploy.nix`) checks `origin/main` every two minutes and deploys that exact commit as root from its own clone; nothing builds from a working tree. Develop in `~/Repos/github.com/t-eckert/ardent-forge`. Ask before pushing to `main`. Claude Code sessions are made to ask by `.claude/settings.json`; other agents have to do it themselves.

After a switch it checks tailscaled, sshd, Tailscale being online and GitHub being reachable. Each is a way back into the box, so if any fails for a minute it switches back to the previous system. Units that newly fail are reported and kept. A failed commit is skipped until `main` moves. Results go to the `ardent-forge-deploys` ntfy topic. The design and its reasons are in `nix/services/deploy/af-deploy.py`.

The pre-push hook (`.githooks/pre-push`) builds the exact commit being pushed to `main`, so a broken config never reaches it and the deploy finds the build already done. Enable it in a new clone with `git config core.hooksPath .githooks`; `git push --no-verify` skips it.

```bash
af build                 # build the checkout's system; says if it matches what's running
af update [input...]     # update flake inputs and build; review, commit, push
af pins [--update]       # pins kept outside flake.lock (caddy plugins, image digests)

af status                # running commit, origin/main, last result, reboot pending
af deploy [--retry]      # deploy origin/main now instead of waiting for the timer
af log [N]               # deploy journal
af config show|edit      # /etc/ardent-forge/locals.json; edit deploys after
af repos list|sync       # repos workspace-init clones into ~/Repos/github.com
af repos add|remove o/r  # edit that list (a 1Password note) and sync
af agents [--json]       # coding agents running now and what each is doing
```

Updating an input is a change like any other: `af update dotfiles` after pushing to t-eckert/dotfiles, then commit the lock and push. Nothing updates inputs on its own.

`--impure` is mandatory: `nix/flake.nix` reads `/etc/ardent-forge/locals.json` by absolute path.

Host values are not in the repo. `/etc/ardent-forge/locals.json` (root-owned) holds the username, tailnet domain and SSH keys, and optionally `hostName`, read by the build as plain JSON; `nix/locals.example.json` is its committed template, so keep the two in sync when adding a field. The workspace repo list is not on the box or in the repo at all: it is the `workspace-repos` Secure Note in the `Ardent Forge` 1Password vault (one `owner/repo` per line), because this repo is public and private repo names should not land here by accident. workspace-init reads it at runtime and the build never sees it. Never commit repo names to stand in for it.

Anything that names the machine (`networking.hostName`, the Loki `host` label, ntfy titles, the Samba server string) uses `locals.hostName`, never a literal. It defaults to the first label of `tailnetDomain`. The flake output, `nixosConfigurations.ardent-forge`, names the configuration rather than the machine, so it stays the same on every box. The same goes for the `/etc/ardent-forge` and `/data/ardent-forge` paths and the `ardent-forge*` ntfy topics: they name the project.

Formatting is nixfmt-rfc-style, but only some files have been through it. Match the file you're editing rather than reformatting it wholesale in an unrelated change.

## Layout

- `nix/flake.nix` — inputs (nixpkgs unstable, home-manager, the `t-eckert/dotfiles` flake) and the `ardent-forge` host
- `nix/configuration.nix` — system module: boot, networking, firewall, Tailscale, users, SSH, mosh, podman, nix-ld, system packages, `/data` tmpfiles
- `nix/hardware.nix` — Bee Link specifics. Mounts are by **label**, not UUID; don't paste in a raw `nixos-generate-config` dump
- `nix/home.nix` — home-manager: the dotfiles home env plus the toolchains this box needs (uv, pyright, rust-analyzer, playwright, cargo-watch) and the OpenSSL/Prisma/Playwright env they depend on
- `nix/claude-code.nix` — installs each directory under `nix/claude-skills/` into `~/.claude/skills` and each script under `nix/claude-hooks/` into `~/.claude/hooks`. These are the skills and hooks that only make sense on this box; edit them here, not in place. Hook scripts are registered by hand in `~/.claude/settings.json`
- `nix/claude-code-managed.nix` — box-wide Claude Code policy in `/etc/claude-code/managed-settings.json`, read by every `claude` process however it was started. Holds the SessionStart hook that logs each session to the journal for the Claude Code dashboard
- `nix/services/*.nix` — one module per service
- `grafana/dashboards/` — dashboard JSON, read live off this checkout by Grafana's file provider
- `nix/services/agents.py` — the `agents` command and the agent registry's rules (see "Agents" below). `nix/services/agents.nix` is its system half, `nix/agents.nix` its user half, `nix/pi-extensions/` the Pi adapter
- `notebook-door/` — the Notebook's MCP door, plain TypeScript on Node 24 with no runtime dependencies (`cd notebook-door && npm test`)

## Services

| Unit | What |
|---|---|
| `caddy` | Tailnet front door. Serves a generated landing page at the bare domain, `/svc/{grafana,prometheus,ntfy}`, and one tsnet node per entry in `csApps` plus the `drop` WebDAV share |
| `postgresql` | Postgres 17 at `/data/postgresql`; `grafana` DB + exporter on :9187 |
| `prometheus` / `grafana` / `loki` / `alloy` | Metrics, dashboards, logs (`nix/services/monitoring.nix`) |
| `ntfy` | Push notifications, podman container on :8090 |
| `the-weather` | `ghcr.io/t-eckert/the-weather` container on :8091 |
| `marimo` | Headless marimo on :2718 against `~/Repos/lab`, exposed as `lab.<tailnet>` |
| `thomaseckert-dev` | Astro dev server on :10000, exposed as `te.<tailnet>` |
| `samba-smbd` | The home directory (dotfiles hidden) and the drop folder as SMB shares, `smb://ardent-forge.<tailnet>/home` and `/drop`. One user, password set by hand with `smbpasswd`; tailnet addresses only |
| `ardent-forge-notebook-sync` | Clones `t-eckert/Notebook` to `/data/ardent-forge/notebook` and runs syncshot every 30s, from the `syncshot` flake input, the same source the Mac runs. On a conflict it stops syncing until resolved by hand; `notebook-sync-check` sends an ntfy alert once a conflict or a stopped loop has lasted five minutes |
| `notebook-door` | The Notebook's MCP door at `nb.<tailnet>/mcp`, on :8095: per-caller tokens and grants, a deny list, and writes committed by syncshot as their caller. Code in `notebook-door/`; its grants are `/etc/ardent-forge/notebook-door.json`, placed by hand. Starts only once that file exists |
| `pocket-wiki` | The Notebook's Wiki folder, read-only, for the e-reader app, on :8737. The one app open to the LAN (`enp1s0`), because the reader cannot join the tailnet; every request needs a token. Code is the `pocket-wiki` flake input |
| `workspace-init` | Clones the repos in the `workspace-repos` 1Password note into `~/Repos/github.com/owner/repo` at boot, keeping a copy of the list in `/var/lib/workspace-init/repos`. Re-run with `af repos sync` |
| `ardent-forge-lab-sync` | syncshot for `~/Repos/lab`, the marimo notebooks, every 60s |
| `opencode` | OpenCode's server and web UI on :4096, exposed as `code.<tailnet>`. Interactive, paired by hand with `opencode pair` |
| `crucible-*` | Slices with default-deny egress plus a per-profile allowlist proxy, for workloads that should not reach the open network (`nix/services/crucible.nix`) |
| `smartd` | NVMe health; posts straight to ntfy, so the warning does not depend on Prometheus |
| `af-rebuild` | The deploy timer (see "Working on this repo") |
| `remedies` | Known fixes for known failures, every 5 minutes as root. See "Alerts and self-healing" |

`nix/services/memory-limits.nix` adds no unit: it sets zram, a `MemoryHigh` on the user slice and systemd-oomd as a pressure-based backstop. `nix/services/galley.nix` is deliberately empty; Galley's dev stack runs from its own repo.

Adding a tailnet host is a single entry in `csApps` in `nix/services/caddy.nix` — that drives the tsnet node, the vhost, and the landing-page listing together. Don't use `tailscale serve`; it conflicts with Caddy's management of the host domain.

User units (home-manager, run under the user's lingering manager; inspect with `systemctl --user`):

| Unit | What |
|---|---|
| `alert-triage` | Every 10 minutes, hands new Grafana alerts to `claude -p` to diagnose, and opens a PR when it finds a fix. See "Alerts and self-healing" |
| `galley-cache-prune` | Daily: removes Galley's per-lane Cargo target dirs idle for 3 days |
| `add-weather` | Daily at 05:00: `claude -p /add-weather` in the Notebook |
| `galley-drift-audit` | Saturday at 04:40: `claude -p` runs Galley's drift-auditor and files its findings as one Linear ticket |
| `galley-grind` | Nightly at 01:00: opens a Zellij tab in the `galley` session running an interactive Claude Code session that works Galley's tickets labelled `Grind` to pull requests |
| `galley-snapshots` | Weekly screenshots of every Galley page, served at `galley-snapshots.<tailnet>` |
| `claude-rc@<repo>` | `claude remote-control` servers, one per repo, enabled by hand (`nix/remote-control.nix`); `claude-rc-reap` hourly |

## Alerts and self-healing

Three ntfy topics, on `ntfy.<tailnet>`:

- `ardent-forge`: alerts. Grafana's rules (`nix/services/monitoring.nix`), smartd, and `notebook-sync-check`.
- `ardent-forge-fixes`: what the box did or wants done about them: `alert-triage`'s verdicts and PRs, and each action `remedies` takes. Tapping a "Fix ready for review" opens the PR.
- `ardent-forge-deploys`: deploy results.

The path from an alert:

1. **`remedies`** (root, `nix/services/remedies.py`) handles the known cases mechanically, with no model involved. It runs `reset-failed` on a failed `user@<uid>.service` whose user is gone, and removes Galley target dirs idle for a day once `/` passes 90%. Pause it with `touch /var/lib/remedies/PAUSED`.
2. **`alert-triage`** (user, `nix/alert-triage.nix`) gives each new firing alert to `claude -p` with `nix/services/alert-triage-playbook.md`. It has no sudo and cannot push. If it commits a fix in its own clone, the runner builds it and opens a PR from a `triage/*` branch. Limits are in code: 8 runs and 1 PR a day, no re-triage within 72h of an alert that has not resolved since its last run, a reminder for a PR open more than a day. Verdicts are kept in `~/.local/state/alert-triage/verdicts/`. Pause it with `touch ~/.local/state/alert-triage/PAUSED`.
3. **Thomas** merges the PR, which deploys it, or act on a "Needs you".

A failure that keeps coming back belongs in `remedies.py` (if the fix is safe to run unattended) or in the playbook (if it needs judgement), not in a fourth triage of the same thing.

## Agents

`agents` (or `af agents`) lists every coding agent running on the box, with its state: `working`, `waiting` (on a person), `idle` (done, waiting for a prompt), or `running` (alive, nothing finer reported). The "Agents" Grafana dashboard shows the same over time, from `/run/agent-metrics/agents.prom`, which the `agents-export` user service rewrites every 15 seconds for node-exporter.

The registry is a directory, `/run/user/<uid>/agents`, of one JSON file per agent, written by:

- Claude Code: the `agent-registry` hook (`nix/claude-hooks/`), registered by hand in `~/.claude/settings.json` like the other hooks.
- Pi: the `agent-registry` extension (`nix/pi-extensions/`).
- Anything else: `agents run NAME -- CMD`, which runs CMD in its own scope under `agents.slice` and gives it `AGENT_ID`, so it can report `agents set working` and the like.

Entries whose process has gone are dropped on the next read. A process scan lists agents that never registered (Claude Code, Pi, OpenCode, Codex) as `unregistered`. The details are in `nix/services/agents.py`. To track a new kind of agent, give it an adapter that calls `agents set`, or add it to `kind_of()` so the scan finds it.

## Secrets

No secret is ever committed or written to the Nix store. Two layers:

1. `/etc/ardent-forge/op-token` holds `OP_SERVICE_ACCOUNT_TOKEN`. It is placed **by hand** on the box, not by Nix, and is what lets services call `op`.
2. Each service that needs credentials runs under `op run --env-file <file>`, where the env file contains `op://` **references only** and is committed. See `nix/services/workspace-init.env`.

To give a service a new secret, add the reference to its env file — never the value.

A token must not reach `.git/config` either. Don't put it in a clone URL (git saves the URL), and don't expand it into a configured credential helper; have the helper read the variable when git runs it, as `workspace-init.nix` does. A long-running service should not hold the token at all: notebook-sync and lab-sync ask 1Password through `nix/services/github-pat-credential.nix` whenever git needs it, so rotating `github-pat` needs no restart.

## Deployment

A push to `main` is a deploy: `af-rebuild.service` picks it up within two minutes (see "Working on this repo" above). There is no CI; `af build`, which the pre-push hook also runs, is the check before pushing. After it lands, `af status` shows the running commit, the result and whether a reboot is pending; `af log` has the details and any units that newly failed.

`/data/` is the persistent state root and is not managed by git: `/data/ardent-forge/notebook` (the Notebook clone), `/data/postgresql`, `/data/grafana`, `/data/prometheus`, `/data/loki`, `/data/ntfy`.
