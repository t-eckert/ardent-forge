# nix/galley-grind.nix
#
# Each night, open a Zellij tab in the `galley` session running an interactive
# Claude Code session that works every GAL ticket labelled `Grind`, through the
# galley repo's own /grind skill, to pull requests against `dev`.
#
# A tab rather than `claude -p`: /grind runs its lanes as background agents and
# waits for them, and a print-mode run ends with its first turn, taking the
# lanes with it. The tab is also Thomas's to watch or steer from his phone.
#
# A user unit for the same reasons as galley-drift-audit: `claude` signs in
# from ~/.claude/.credentials.json, so the run draws on the account's included
# usage and not the API.
#
# The unit only opens the tab. It fails, and pings, when the `galley` Zellij
# session is not running, when the session is at its tab limit, or when the
# box is short of memory; `spawn` refuses each of those.
{ config, pkgs, lib, ... }:

let
  home = config.home.homeDirectory;
  galley = "${home}/Repos/github.com/t-eckert/galley";
  prompt = lib.concatStringsSep " " [
    "This is the nightly /grind run Thomas scheduled; nobody is watching."
    "Use the grind skill. The batch is every open GAL ticket labelled Grind."
    "List them first. If there are none, say so and stop."
    "Leave out any ticket delegated to caret, as the skill says, and name each."
    "Follow the skill and .claude/skills/grind/lane-rules.md as written: two"
    "building lanes at most, a pull request into dev per ticket, never a merge,"
    "an approval or a push to dev or main."
    "When the batch is done, write the run up with the work-report skill."
    "Ping Thomas with the ping-thomas skill only if the run is blocked on"
    "something only he can do."
  ];
  start = pkgs.writeShellScript "galley-grind-start" ''
    set -u
    name="Grind $(date +%d-%b)"
    if ! ${home}/.claude/skills/spawn-tab/spawn -s galley -d ${lib.escapeShellArg galley} "$name" ${lib.escapeShellArg prompt} -- --permission-mode auto; then
      ${home}/.claude/skills/ping-thomas/ping -p default -t "galley: the nightly grind did not start" \
        "The timer could not open its tab in the galley Zellij session. See: journalctl --user -u galley-grind" || true
      exit 1
    fi
  '';
in
{
  systemd.user.services.galley-grind = {
    Unit = {
      Description = "Open the nightly /grind session for Galley";
      After = [ "network-online.target" ];
    };
    Service = {
      Type = "oneshot";
      # A user unit does not source the login shell, so the tools the script
      # and the session run have to be put on PATH explicitly.
      Environment = [
        "PATH=${home}/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/${config.home.username}/bin"
      ];
      WorkingDirectory = galley;
      ExecStart = "${start}";
    };
  };

  systemd.user.timers.galley-grind = {
    Unit.Description = "Nightly /grind over Galley's tickets labelled Grind";
    Timer = {
      # After the evening's attended work, so the run has the dev stack and
      # both building lanes. Not Persistent: a run missed while the box was
      # down would otherwise start at boot, in the middle of a working day.
      OnCalendar = "*-*-* 01:00:00";
      Unit = "galley-grind.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
