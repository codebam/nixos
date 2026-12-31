_:

{
  imports = [
    # shell
    ./shell-common.nix
    ./terminal.nix
    # compositor
    ./sway.nix
    ./viewport.nix
    ./waybar.nix
    ./stylix.nix
    ./xdg.nix
    # user services (swayidle, gpg-agent, tmux)
    ./services.nix
    # periodic stale-worktree target/ sweep (disk hygiene)
    ./sweep-targets.nix
    ./merge-train.nix
    ./viewport-jobs.nix
    ./gcp-cloud-build.nix
    # Idle-capacity auto-filer; internally gated to nixos-server, so absent on
    # desktop/laptop/steamdeck. nixos-server does not import this file and
    # lists the module explicitly in flake.nix.
    ./hermes-idle-scheduler.nix
    # apps / data
    ./home.nix
    ./programs.nix
    ./agents.nix
    ./dsh.nix
    ./hermes.nix
    ./tinyasr-dictate.nix
    # /rewrite: one prompt-improver across all harnesses
    ./rewrite.nix
  ];
}
