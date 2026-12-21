# nix/galley-drift-audit.nix
#
# Once a week, check Galley's repo prose against the Notebook's decisions by
# running the repo's drift-auditor agent through `claude -p`, and file what it
# finds as one ticket in Linear's Triage. A run that finds nothing files
# nothing.
#
# A user unit for the same reasons as add-weather: `claude` authenticates from
# ~/.claude/.credentials.json, and the Linear connector comes with that login.
# Lingering is enabled, so it runs without anyone logged in.
#
# The run reads and files; it edits nothing. The allowlist has no Edit or
# Write, git is denied outright, and the only Linear tools are the two that
# list and save an issue.
{ config, pkgs, lib, ... }:

let
  galley = "${config.home.homeDirectory}/Repos/github.com/t-eckert/galley";
  prompt = lib.concatStringsSep " " [
    "Run the drift-auditor agent on this repository and wait for its report."
    "If it reports no contradiction, say so and stop without writing anything."
    "Otherwise read .claude/guides/linear.md and the write-ticket skill, then"
    "file ONE ticket in the GAL team's Triage, titled 'Repo prose and Notebook"
    "disagree, week of <date>', listing each finding with the file and line on"
    "both sides. First list open GAL tickets whose title starts 'Repo prose and"
    "Notebook disagree'; if one is open, replace its description with the"
    "current findings and file no second ticket."
    "Never edit a file, never resolve a finding, and never link to a Notebook"
    "note from the ticket; quote the sentence."
  ];
  allowed = [
    "Read" "Glob" "Grep" "Agent" "Skill"
    "Bash(git log:*)" "Bash(git show:*)" "Bash(ls:*)" "Bash(date:*)"
    "mcp__claude_ai_Linear__list_issues" "mcp__claude_ai_Linear__save_issue"
  ];
  denied = [
    "Edit" "Write" "NotebookEdit"
    "Bash(git push:*)" "Bash(git commit:*)" "Bash(rm:*)" "Bash(sudo:*)"
  ];
in
{
  systemd.user.services.galley-drift-audit = {
    Unit = {
      Description = "Check Galley's repo prose against the Notebook";
      After = [ "network-online.target" ];
    };
    Service = {
      Type = "oneshot";
      # A user unit does not source the login shell, so the tools claude runs
      # have to be put on PATH explicitly.
      Environment = [
        "PATH=${config.home.homeDirectory}/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/${config.home.username}/bin"
      ];
      WorkingDirectory = galley;
      # claude is named by absolute path: systemd looks up a bare ExecStart
      # name on its own search path, not the PATH set above.
      ExecStart = lib.escapeShellArgs [
        "${config.home.homeDirectory}/.local/bin/claude" "-p" prompt
        "--allowedTools" (lib.concatStringsSep "," allowed)
        "--disallowedTools" (lib.concatStringsSep "," denied)
      ];
      # The agent reads every AGENTS.md, skill and agent definition against
      # the Notebook. The cap stops a wedged run holding the unit.
      TimeoutStartSec = "45min";
    };
  };

  systemd.user.timers.galley-drift-audit = {
    Unit.Description = "Weekly drift audit of Galley's repo prose";
    Timer = {
      # Early Saturday, before the Saturday block. Persistent catches up a
      # run missed while the box was down.
      OnCalendar = "Sat *-*-* 04:40:00";
      Persistent = true;
      Unit = "galley-drift-audit.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
