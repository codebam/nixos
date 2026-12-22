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
    # apps / data
    ./home.nix
    ./programs.nix
    ./agents.nix
    ./hermes.nix
    ./ember-dictate.nix
    # /rewrite: one prompt-improver across all harnesses
    ./rewrite.nix
  ];
}
