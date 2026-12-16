# nix/services/agents.nix
#
# The agent registry: which coding agents are running on the box and what each
# is doing. The rules are in agents.py's docstring; this module installs the
# `agents` command and lets node-exporter read the metrics it writes.
#
# The user half is nix/agents.nix: the export service that writes
# /run/agent-metrics/agents.prom, and the Pi extension. The Claude Code hook
# is nix/claude-hooks/agent-registry.
{ pkgs, locals, ... }:

{
  environment.systemPackages = [ (import ../agents-package.nix { inherit pkgs; }) ];

  # Written by the user's export service, read by node-exporter. Under /run, so
  # a reboot does not leave the last agents of the previous boot behind.
  systemd.tmpfiles.rules = [ "d /run/agent-metrics 0755 ${locals.username} users -" ];

  services.prometheus.exporters.node = {
    enabledCollectors = [ "textfile" ];
    extraFlags = [ "--collector.textfile.directory=/run/agent-metrics" ];
  };
}
