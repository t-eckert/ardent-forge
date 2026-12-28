# nix/services/pocket-wiki.nix
#
# Serves the Notebook's Wiki folder, read-only, to the Pocket Wiki app on the
# Xteink e-reader. The reader cannot join the tailnet, so this is the one app
# here reachable from the LAN: its port is open on enp1s0 and nowhere else, and
# every request needs the token. It is plain HTTP, so anyone able to intercept
# LAN traffic could read the pages. That is fine for the Wiki. Don't point it at
# anything personal without putting TLS in front.
#
# The unit sees the Wiki and nothing else under /data or /home, so a bug in the
# server cannot reach the rest of the Notebook.
{ pkgs, locals, pocket-wiki, ... }:

let
  port = 8737;
  wiki = "/data/ardent-forge/notebook/Wiki";
in {
  systemd.services.pocket-wiki = {
    description = "Pocket Wiki, the Wiki for the e-reader";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "ardent-forge-notebook-sync.service" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathIsDirectory = wiki;

    environment.HOME = "/tmp";

    serviceConfig = {
      Type = "simple";
      # The Notebook clone is readable only by its owner and group.
      User = locals.username;
      Group = "users";
      # OP_SERVICE_ACCOUNT_TOKEN, to read the one secret below. The server
      # itself is started without it.
      EnvironmentFile = "/etc/ardent-forge/op-token";
      ExecStart = pkgs.writeShellScript "pocket-wiki-start" ''
        set -eu
        # --cache=false, or op leaves a daemon running in this unit.
        POCKETWIKI_TOKEN=$(${pkgs._1password-cli}/bin/op read --cache=false "op://Ardent Forge/pocket-wiki-token/credential")
        export POCKETWIKI_TOKEN
        unset OP_SERVICE_ACCOUNT_TOKEN
        exec ${pkgs.python313}/bin/python3 -I ${pocket-wiki}/server/pocketwiki.py \
          --root ${wiki} --host 0.0.0.0 --port ${toString port}
      '';
      Restart = "on-failure";
      RestartSec = 30;

      TemporaryFileSystem = "/data:ro";
      BindReadOnlyPaths = [ wiki ];
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      MemoryMax = "256M";
    };
  };

  networking.firewall.interfaces.enp1s0.allowedTCPPorts = [ port ];
}
