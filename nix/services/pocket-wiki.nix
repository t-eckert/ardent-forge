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
    after = [ "network-online.target" "ardent-forge-notebook-sync.service" "pocket-wiki-token.service" ];
    requires = [ "pocket-wiki-token.service" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathIsDirectory = wiki;

    environment.HOME = "/tmp";

    serviceConfig = {
      Type = "simple";
      # The Notebook clone is readable only by its owner and group.
      User = locals.username;
      Group = "users";
      LoadCredential = "token:/run/pocket-wiki-token/token";
      ExecStart = pkgs.writeShellScript "pocket-wiki-start" ''
        set -eu
        POCKETWIKI_TOKEN=$(cat "$CREDENTIALS_DIRECTORY/token")
        export POCKETWIKI_TOKEN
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

  # Fetches the reader's token from 1Password each time pocket-wiki starts. It is
  # its own unit because op leaves a daemon behind that holds the service account
  # token, even with --cache=false: systemd kills it when this unit finishes, and
  # the server, which listens on the LAN, never shares a unit with that token.
  systemd.services.pocket-wiki-token = {
    description = "Fetch the token for Pocket Wiki";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.HOME = "/tmp";
    serviceConfig = {
      Type = "oneshot";
      User = locals.username;
      Group = "users";
      EnvironmentFile = "/etc/ardent-forge/op-token";
      RuntimeDirectory = "pocket-wiki-token";
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = true;
      UMask = "0077";
      ExecStart = pkgs.writeShellScript "pocket-wiki-token" ''
        set -eu
        ${pkgs._1password-cli}/bin/op read "op://Ardent Forge/pocket-wiki-token/credential" \
          > "$RUNTIME_DIRECTORY/token"
      '';
      # direct: pocket-wiki keeps waiting through a retry instead of failing.
      Restart = "on-failure";
      RestartMode = "direct";
      RestartSec = 30;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  networking.firewall.interfaces.enp1s0.allowedTCPPorts = [ port ];
}
