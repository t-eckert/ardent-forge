# nix/agents.nix
#
# The user half of the agent registry (nix/services/agents.nix has the system
# half, agents.py the rules):
#
# - agents-export, which rewrites /run/agent-metrics/agents.prom every 15
#   seconds for node-exporter. It is also what prunes the entries of agents
#   that died without saying so when nobody runs `agents` by hand.
# - The Pi extension that reports each Pi session, as
#   ~/.pi/agent/extensions/agent-registry.ts. Forced, like the Claude Code
#   hooks: the repo's copy wins over one edited in place.
{ pkgs, ... }:

let
  agents = import ./agents-package.nix { inherit pkgs; };
in
{
  home.file.".pi/agent/extensions/agent-registry.ts" = {
    source = ./pi-extensions/agent-registry.ts;
    force = true;
  };

  systemd.user.services.agents-export = {
    Unit.Description = "Write the agent registry as Prometheus metrics";
    Service = {
      ExecStart = "${agents}/bin/agents export --every 15";
      # git names the repo an unregistered agent is working in.
      Environment = "PATH=${pkgs.git}/bin";
      Restart = "always";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
