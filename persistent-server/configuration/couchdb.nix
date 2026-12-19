_: {
  # Persistent host data lives under /srv on the main 320 GB local SSD (the
  # separate block volume was retired), so CouchDB state and its local backup
  # staging live on the root disk. The shared LiveSync module owns the
  # loopback listener, SOPS templates, and bootstrap service.
  services.couchdb = {
    databaseDir = "/srv/couchdb";
    viewIndexDir = "/srv/couchdb";
    logFile = "/srv/couchdb/couchdb.log";
    configFile = "/srv/couchdb/local.ini";
  };

  systemd.services.couchdb.unitConfig.RequiresMountsFor = [ "/srv/couchdb" ];
}
