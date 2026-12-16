# nix/services/remedies.nix
#
# Self-healing for failures whose fix is known and mechanical, in two parts:
#
# - galley-cache-prune, a daily user timer (nix/galley-cache-prune.nix) that
#   removes Galley Cargo target dirs nothing has built into for three days. This is prevention: it keeps / from filling.
# - remedies, this root timer, for the cases that need root: resetting the
#   failed user manager of a user that no longer exists, and pruning harder
#   (one idle day) once / passes 90%.
#
# Both are plain code. The model-driven alert-triage diagnoses and proposes;
# these act, and only on the conditions written in remedies.py. Each action is
# reported on the ardent-forge-fixes ntfy topic.
{ pkgs, locals, ... }:

{
  systemd.services.remedies = {
    description = "Fixed remedies for known failures";
    path = with pkgs; [ curl systemd util-linux ];
    environment = {
      REMEDIES_USER = locals.username;
      REMEDIES_PRUNE = "${./galley-cache-prune.py}";
      REMEDIES_PYTHON = "${pkgs.python3}/bin/python3";
      REMEDIES_NTFY = "http://127.0.0.1:8090/ardent-forge-fixes";
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${./remedies.py}";
      StateDirectory = "remedies";
      TimeoutStartSec = "30min";
    };
  };

  systemd.timers.remedies = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Five minutes is fast against a disk filling at build speed (it went
      # from 84% to 87% in minutes on 2 Dec) and slow enough to cost nothing.
      OnBootSec = "5min";
      OnUnitActiveSec = "5min";
    };
  };
}
