_: {
  # Data layout under /srv on the main disk. Directories that Hermes/git
  # workers write to are created (and owned by codebam) at boot so the Home
  # Manager activation symlinks in home/hermes.nix always have a live target.
  # Their owning user is codebam (the primary group is `users`, matching
  # isNormalUser). CouchDB and the backup staging dir are owned by their own
  # services/modules.
  #
  # - /srv/git              git repositories (Viewport, hermes-skills, ...)
  # - /srv/hermes/workspaces Hermes Kanban worker workspaces
  systemd.tmpfiles.rules = [
    "d /srv 0755 root root -"
    "d /srv/git 0755 codebam users -"
    "d /srv/hermes 0755 codebam users -"
    "d /srv/hermes/workspaces 0755 codebam users -"
  ];
}
