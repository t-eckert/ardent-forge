# nix/agents-package.nix
#
# The `agents` command (nix/services/agents.py). Called from both the system
# module, which puts it on PATH, and the home module, whose export service
# runs it; the two calls produce the same store path.
{ pkgs }:

pkgs.writeShellScriptBin "agents" ''
  exec ${pkgs.python3}/bin/python3 -I ${./services/agents.py} "$@"
''
