{
  config,
  pkgs,
  lib,
  dotfiles,
  locals,
  ...
}:

{
  imports = [
    ./claude-code-managed.nix
    ./services/postgresql.nix
    ./services/monitoring.nix
    ./services/caddy.nix
    ./services/ntfy.nix
    ./services/the-weather.nix
    ./services/notebook-sync.nix
    ./services/notebook-door.nix
    ./services/pocket-wiki.nix
    ./services/marimo.nix
    ./services/opencode.nix
    ./services/lab-sync.nix
    ./services/workspace-init.nix
    ./services/thomaseckert-dev.nix
    ./services/galley.nix
    ./services/memory-limits.nix
    ./services/crucible.nix
    ./services/smartd.nix
    ./services/samba.nix
    ./services/deploy.nix
    ./services/remedies.nix
    ./services/agents.nix
  ];

  # ── System ──────────────────────────────────────────────
  system.stateVersion = "24.11";
  nixpkgs.config.allowUnfree = true;
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # ── Nix store upkeep ────────────────────────────────────
  # Nothing reclaimed the store before this: it had reached 155GB across 107
  # system generations, more than half the disk in use. Every rebuild adds a
  # generation and each one is a GC root, so old toolchains never leave.
  #
  # 30d of generations is still a long rollback window on a box that is
  # rebuilt by hand, and boot.loader.systemd-boot.configurationLimit keeps the
  # boot menu from growing to match.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # rustup patches each toolchain it installs to call store paths by absolute
  # path (its own linker wrapper, glibc, zlib), and none of them is a GC root.
  # Unrooted, the first GC after a rustup or glibc update ages out breaks every
  # Rust build. The roots are rebuilt each run so a removed toolchain lets go.
  systemd.services.nix-gc.preStart = ''
    roots=/nix/var/nix/gcroots/rustup
    rm -rf "$roots"
    mkdir -p "$roots"
    toolchains=/home/${locals.username}/.rustup/toolchains
    [ -d "$toolchains" ] || exit 0
    grep -rhoaE '/nix/store/[0-9a-z]{32}' "$toolchains" | sort -u |
      while read -r hash; do
        found=
        for path in "$hash"-*; do
          if [ -e "$path" ]; then
            ln -s "$path" "$roots/''${path#/nix/store/}"
            found=1
          fi
        done
        if [ -z "$found" ]; then
          echo "a rustup toolchain refers to $hash, already collected; reinstall it" >&2
        fi
      done
    echo "rooted $(ls "$roots" | wc -l) store paths for rustup toolchains"
  '';

  # Hard-links identical files in the store. Typically reclaims 25-35% and is
  # independent of GC — it deduplicates what is kept rather than deleting.
  nix.optimise = {
    automatic = true;
    dates = [ "03:45" ];
  };

  # ── Boot ────────────────────────────────────────────────
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  # Without this the boot menu accumulates an entry per generation — there were
  # 107. GC prunes the store; this prunes what you have to scroll past at boot.
  boot.loader.systemd-boot.configurationLimit = 20;

  # ── Networking ──────────────────────────────────────────
  networking.nftables.enable = true;

  networking = {
    hostName = locals.hostName;
    interfaces.enp1s0.useDHCP = true;
    nameservers = [
      "1.1.1.1"
      "8.8.8.8"
    ];

    firewall = {
      enable = true;
      # Only allow traffic on Tailscale interface
      trustedInterfaces = [ "tailscale0" ];
      # Allow SSH and DHCP on LAN for initial setup
      allowedTCPPorts = [ 22 ];
      allowedUDPPorts = [ config.services.tailscale.port ];
    };
  };

  # ── Tailscale ───────────────────────────────────────────
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "server";
    extraSetFlags = [ "--ssh" ];
    permitCertUid = "caddy";
  };

  # ── Crucible: containment for workloads that must not touch production ──
  #
  # Left on permanently with no profiles defined. A profile costs nothing until
  # something is launched into it, and the module costs nothing with none at
  # all — so the next workload that needs containment gets it by adding a
  # profile here, not by rebuilding this decision from scratch.
  #
  #   crucible-app <profile> <app>       start one declared app
  #   crucible-shell <profile>           drop a shell in (asks for sudo)
  #   crucible-shell <profile> crucible-verify   prove the shield is real
  #
  # See nix/services/crucible.nix for why enforcement is two layers and why the
  # allowlist is by hostname rather than IP.
  ardentForge.crucible.enable = true;
  ardentForge.crucible.sudoUsers = [ "thomaseckert" ];

  # ── Time & Locale ──────────────────────────────────────
  time.timeZone = "America/Toronto";
  i18n.defaultLocale = "en_CA.UTF-8";

  # ── Users ───────────────────────────────────────────────
  users.users.${locals.username} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "podman"
    ];
    openssh.authorizedKeys.keys = locals.sshKeys;
    shell = pkgs.zsh;
  };
  # Let Grafana read git-managed dashboard JSON files from the repo
  users.users.grafana.extraGroups = [ "users" ];
  programs.zsh.enable = true;

  # ── SSH ─────────────────────────────────────────────────
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # ── Mosh ────────────────────────────────────────────────
  # Roaming terminal sessions that survive sleep and network changes.
  # System-level rather than a home package: this also installs the setgid
  # libutempter wrapper (so sessions show in `who`) and opens UDP 60000-61000.
  # The Tailscale path is already covered by trustedInterfaces; the firewall
  # ports matter for reaching the Forge over LAN.
  programs.mosh.enable = true;

  # ── Podman (for NTFY and The Weather containers) ───────
  virtualisation.podman = {
    enable = true;
    autoPrune.enable = true;
    defaultNetwork.settings.dns_enabled = true;
  };

  # ── nix-ld (run generic Linux binaries, e.g. workerd) ──
  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [
    stdenv.cc.cc.lib
    zlib
    openssl
    glibc
  ];

  # Workerd (bundled with wrangler) needs this to find CA certs on NixOS
  environment.variables.SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";

  # ── System packages ────────────────────────────────────
  environment.systemPackages = with pkgs; [
    git
    vim
    curl
    htop
    btop
    _1password-cli
    claude-code
    herdr # agent-aware terminal multiplexer for the Claude Code sessions
    (callPackage ./herdr-core.nix { }) # hc, what the Herdr Mac app connects to
    ghostty.terminfo
    openssl
  ];

  # ── Data directories ───────────────────────────────────
  # All persistent data lives under /data/<service>/
  systemd.tmpfiles.rules = [
    "d /data 0755 root root -"
    "d /data/ardent-forge 0750 ${locals.username} users -"
    "d /data/prometheus 0750 prometheus prometheus -"
    "d /data/grafana 0750 grafana grafana -"
    "d /data/loki 0750 loki loki -"
    "d /data/ntfy 0750 root root -"
    "d /data/postgresql 0750 postgres postgres -"
  ];
}
