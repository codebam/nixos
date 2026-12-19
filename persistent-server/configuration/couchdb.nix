_: {
  # Persistent host data lives on the 200 GB block volume mounted at /srv, so
  # CouchDB state (and its local backup staging) survives reboots and OS
  # reinstalls and is separate from the 160 GB root filesystem. The shared
  # LiveSync module owns the loopback listener, SOPS templates, and bootstrap
  # service.
  services.couchdb = {
    databaseDir = "/srv/couchdb";
    viewIndexDir = "/srv/couchdb";
    logFile = "/srv/couchdb/couchdb.log";
    configFile = "/srv/couchdb/local.ini";
  };

  systemd.services.couchdb.unitConfig.RequiresMountsFor = [ "/srv/couchdb" ];
}
