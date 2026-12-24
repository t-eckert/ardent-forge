# nix/improvement-loop.nix
#
# Once a night, run a repo's own improvement loop, which opens pull requests
# against that repo. The loop, its limits and its documentation live there,
# under improve/.
#
# The repo is private, so it is not named here: the unit runs whatever clone is
# at ~/.local/state/improvement-loop/runner, placed by hand, and does not start
# without one. The clone is reset to origin/main first, so only merged code of
# the loop runs.
#
# A user unit for the same reasons as alert-triage: `claude` authenticates from
# ~/.claude/.credentials.json, which also brings its connectors, and `gh` from
# the user's own config. bubblewrap is what the loop tests changed code in.
#
# Pause it with `touch ~/.local/state/improvement-loop/PAUSED`.
{ config, pkgs, ... }:

let
  stateDir = "${config.home.homeDirectory}/.local/state/improvement-loop";
  start = pkgs.writeShellScript "improvement-loop" ''
    set -euo pipefail
    git -C ${stateDir}/runner fetch -q origin main
    git -C ${stateDir}/runner checkout -q --detach -f origin/main
    exec node ${stateDir}/runner/improve/run.ts
  '';
in
{
  systemd.user.services.improvement-loop = {
    Unit = {
      Description = "Propose improvements to a repo as pull requests";
      After = [ "network-online.target" ];
      ConditionPathExists = "${stateDir}/runner/.git";
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "PATH=${config.home.homeDirectory}/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/${config.home.username}/bin"
        "IMPROVE_STATE_DIR=${stateDir}"
        "IMPROVE_BWRAP=${pkgs.bubblewrap}/bin/bwrap"
        "IMPROVE_NTFY=http://127.0.0.1:8090/ardent-forge-fixes"
      ];
      ExecStart = "${start}";
      # It typechecks and tests each change, so it gives way to people's work.
      Nice = 10;
      # Several changes, each with rounds of tests and a review.
      TimeoutStartSec = "6h";
    };
  };

  systemd.user.timers.improvement-loop = {
    Unit.Description = "Nightly improvement loop";
    Timer = {
      OnCalendar = "*-*-* 01:30:00";
      Unit = "improvement-loop.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
