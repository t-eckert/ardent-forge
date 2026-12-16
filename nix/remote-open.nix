# nix/remote-open.nix
#
# Open URLs in the browser on Thomas's Mac from this headless box, so
# `gh repo view -w`, `gh pr view -w` and anything else that honours $BROWSER or
# calls xdg-open lands in a real browser instead of failing.
#
# How it works: `remote-open URL` SSHes to the Mac over the tailnet with a
# dedicated key, ~/.ssh/mac-open. On the Mac that key is pinned in
# authorized_keys to a forced command (`open-url`, in the t-eckert/dotfiles
# darwin module) that accepts a single http(s) URL and runs `open` on it. The
# key can do nothing else: no shell, no forwarding, no pty. That restriction is
# why this uses the Mac's own sshd and not Tailscale SSH, which has no
# forced-command equivalent and would hand this box a full shell on the Mac.
#
# The key is made by hand, once, and never goes in the store:
#   ssh-keygen -t ed25519 -N "" -C "ardent-forge remote-open" -f ~/.ssh/mac-open
# Its public half is the one in the dotfiles darwin module; regenerate both
# together.
#
# If the Mac can't be reached (asleep, off the tailnet), the URL is printed
# instead so it can still be clicked in the terminal.
{ pkgs, locals, ... }:

let
  remoteOpen = pkgs.writeShellScriptBin "remote-open" ''
    set -u
    host="''${REMOTE_OPEN_HOST:-thomas-macbook-pro}"
    user="''${REMOTE_OPEN_USER:-${locals.username}}"
    key="$HOME/.ssh/mac-open"

    if [ "$#" -ne 1 ]; then
      echo "usage: remote-open URL" >&2
      exit 2
    fi
    url="$1"

    case "$url" in
      http://* | https://*) ;;
      *)
        echo "remote-open: only http(s) URLs can be sent to the Mac: $url" >&2
        exit 2
        ;;
    esac

    if ${pkgs.openssh}/bin/ssh \
         -i "$key" \
         -o IdentitiesOnly=yes \
         -o IdentityAgent=none \
         -o BatchMode=yes \
         -o ConnectTimeout=5 \
         -o StrictHostKeyChecking=accept-new \
         -T "$user@$host" -- "$url"; then
      exit 0
    fi

    echo "remote-open: couldn't reach $host; open it yourself:" >&2
    echo "$url"
    exit 1
  '';

  # Many tools skip $BROWSER and call xdg-open directly. Nothing else provides
  # xdg-open on this box; this one only knows how to hand URLs to the Mac.
  xdgOpen = pkgs.writeShellScriptBin "xdg-open" ''
    exec ${remoteOpen}/bin/remote-open "$@"
  '';
in
{
  home.packages = [ remoteOpen xdgOpen ];

  # gh reads GH_BROWSER first, then BROWSER; Python's webbrowser and most other
  # CLIs read BROWSER.
  home.sessionVariables.BROWSER = "${remoteOpen}/bin/remote-open";
}
