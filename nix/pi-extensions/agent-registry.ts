// agent-registry: report this Pi session's state to the box's agent registry.
//
// Installed as ~/.pi/agent/extensions/agent-registry.ts by nix/agents.nix.
// Each change of state runs `agents set` (nix/services/agents.py, which has
// the registry's rules); the session's end runs `agents clear`. Calls are
// queued so they land in the order the events fired, and a failure is
// ignored: the registry must never get in a session's way.
//
//   session_start            idle
//   agent_start              working
//   agent_settled            idle      (agent_end is not final: Pi may retry)
//   ui_prompt_start          waiting   (a dialog is waiting on a person)
//   ui_prompt_end            working, or idle if nothing is running
//   session_shutdown         cleared
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { execFile } from "node:child_process";
import { existsSync } from "node:fs";

const AGENTS = existsSync("/run/current-system/sw/bin/agents")
  ? "/run/current-system/sw/bin/agents"
  : "agents";

export default function (pi: ExtensionAPI) {
  let queue: Promise<void> = Promise.resolve();

  const run = (args: string[]) => {
    queue = queue.then(
      () =>
        new Promise<void>((resolve) => {
          execFile(AGENTS, args, { timeout: 5000 }, () => resolve());
        }),
    );
  };

  const ident = (ctx: ExtensionContext) => {
    let session = "";
    try {
      session = ctx.sessionManager.getSessionId() ?? "";
    } catch {}
    return {
      id: `pi-${session || process.pid}`,
      args: ["--pid", String(process.pid), ...(session ? ["--session", session] : [])],
    };
  };

  const set = (state: string, ctx: ExtensionContext) => {
    const { id, args } = ident(ctx);
    run(["set", state, "--id", id, "--kind", "pi", "--cwd", ctx.cwd, ...args]);
  };

  pi.on("session_start", (_event, ctx) => set("idle", ctx));
  pi.on("agent_start", (_event, ctx) => set("working", ctx));
  pi.on("agent_settled", (_event, ctx) => set("idle", ctx));
  pi.on("ui_prompt_start", (_event, ctx) => set("waiting", ctx));
  pi.on("ui_prompt_end", (_event, ctx) => set(ctx.isIdle() ? "idle" : "working", ctx));
  pi.on("session_shutdown", async (_event, ctx) => {
    const { id } = ident(ctx);
    run(["clear", "--id", id, "--pid", String(process.pid)]);
    // Pi may exit right after this handler: let the queue drain first.
    await queue;
  });
}
