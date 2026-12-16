# nix/galley-cache-prune.nix
#
# Once a day, remove Galley's per-lane Cargo target dirs that nothing has built
# into for three days. Each is 20-28 GB, and lanes that stop early leave theirs
# behind; those filled / four times in autumn 2026. The logic and its safety
# checks are in services/galley-cache-prune.py. remedies.nix runs the same
# script with a one-day threshold once / passes 90%.
#
# A user unit because the dirs belong to this user, and because a process's
# CARGO_TARGET_DIR, which the script checks before deleting, is only readable
# by its owner.
{ pkgs, ... }:

{
  systemd.user.services.galley-cache-prune = {
    Unit.Description = "Remove idle Galley Cargo target dirs";
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${./services/galley-cache-prune.py} --days 3";
      # Never compete with the builds it is cleaning up after.
      Nice = 19;
      IOSchedulingClass = "idle";
    };
  };

  systemd.user.timers.galley-cache-prune = {
    Unit.Description = "Remove idle Galley Cargo target dirs daily";
    Timer = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "1h";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
