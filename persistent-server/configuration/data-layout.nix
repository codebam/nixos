_: {
  # Data-volume layout on the separate 200 GB block volume mounted at /srv by
  # boot.nix. Directories that Hermes/git workers write to are created (and
  # owned by codebam) at boot so the Home Manager activation symlinks in
  # home/hermes.nix always have a live target after /srv mounts. Their owning
  # user is codebam (the primary group is `users`, matching isNormalUser).
  # CouchDB and the backup staging dir are owned by their own services/modules.
  #
  # - /srv/git              git repositories (Viewport, hermes-skills, ...)
  # - /srv/hermes/workspaces Hermes Kanban worker workspaces
  systemd.tmpfiles.rules = [
    "d /srv/git 0755 codebam users -"
    "d /srv/hermes 0755 codebam users -"
    "d /srv/hermes/workspaces 0755 codebam users -"
  ];
}
