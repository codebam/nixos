{
  config,
  pkgs,
  lib,
  ...
}:
let
  # Render the CouchDB [admins] section from SOPS at activation instead of
  # putting the admin password in the Nix store (`services.couchdb.adminPass`
  # stays null). The module appends this file last, so it overrides anything
  # generated from options; CouchDB owns it 0400 so the service user can read
  # its own admin config.
  couchdbAdminsTemplate = config.sops.templates."couchdb-admins.ini".path;

  # Environment file for the oneshot bootstrap: the admin password drives the
  # privileged CouchDB API calls, the livesync password becomes the dedicated
  # user document in `_users`. Root-only 0400; never printed into the journal.
  couchdbLivesyncEnv = config.sops.templates."couchdb-livesync.env".path;

  # Idempotent provisioning for Self-hosted LiveSync (obsidian-livesync):
  # ensure the system DBs and `obsidiannotes` exist, upsert the dedicated
  # `livesync` user (GET first so a password rotation updates the same doc
  # with its `_rev`), lock the database to admin + livesync via `/_security`,
  # then prove the user can authenticate against it. Passwords stay in the
  # environment and jq --arg, never on disk or in arguments echoed to logs.
  couchdbLivesyncBootstrap = pkgs.writeShellApplication {
    name = "couchdb-livesync-bootstrap";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      base="http://127.0.0.1:5984"
      admin_auth="admin:$COUCHDB_ADMIN_PASSWORD"

      ready=0
      for _ in $(seq 1 60); do
        if curl -fsS -u "$admin_auth" "$base/" >/dev/null 2>&1; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ "$ready" -ne 1 ]; then
        echo "couchdb did not become ready at $base within 60s" >&2
        exit 1
      fi

      create_db() {
        local db="$1" status
        status="$(curl -sS -u "$admin_auth" -o /dev/null -w '%{http_code}' -X PUT "$base/$db")"
        case "$status" in
          201|412) ;;
          *)
            echo "PUT /$db failed with HTTP $status" >&2
            exit 1
            ;;
        esac
      }

      # `_users`/`_replicator` are normally created by `couchdb.single_node`,
      # and `obsidiannotes` by the first run; 412 means already present.
      create_db _users
      create_db obsidiannotes

      user_doc="$base/_users/org.couchdb.user:livesync"
      existing_status="$(curl -sS -u "$admin_auth" -o /dev/null -w '%{http_code}' "$user_doc")"
      rev=""
      if [ "$existing_status" = 200 ]; then
        rev="$(curl -fsS -u "$admin_auth" "$user_doc" | jq -r '._rev')"
      elif [ "$existing_status" != 404 ]; then
        echo "GET $user_doc failed with HTTP $existing_status" >&2
        exit 1
      fi

      if [ -n "$rev" ]; then
        user_payload="$(jq -n --arg rev "$rev" --arg pw "$LIVESYNC_PASSWORD" \
          '{_rev: $rev, name: "livesync", type: "user", roles: [], password: $pw}')"
      else
        user_payload="$(jq -n --arg pw "$LIVESYNC_PASSWORD" \
          '{name: "livesync", type: "user", roles: [], password: $pw}')"
      fi

      user_status="$(curl -sS -u "$admin_auth" -o /dev/null -w '%{http_code}' \
        -X PUT -H 'Content-Type: application/json' --data "$user_payload" "$user_doc")"
      case "$user_status" in
        201|202) ;;
        *)
          echo "PUT $user_doc failed with HTTP $user_status" >&2
          exit 1
          ;;
      esac

      security='{"admins":{"names":["admin"],"roles":[]},"members":{"names":["livesync"],"roles":[]}}'
      security_status="$(curl -sS -u "$admin_auth" -o /dev/null -w '%{http_code}' \
        -X PUT -H 'Content-Type: application/json' --data "$security" "$base/obsidiannotes/_security")"
      if [ "$security_status" != 200 ]; then
        echo "PUT /obsidiannotes/_security failed with HTTP $security_status" >&2
        exit 1
      fi

      if ! curl -fsS -u "livesync:$LIVESYNC_PASSWORD" "$base/obsidiannotes" >/dev/null; then
        echo "livesync user cannot authenticate against /obsidiannotes" >&2
        exit 1
      fi

      echo "couchdb livesync bootstrap complete"
    '';
  };
in
{
  sops.templates."couchdb-admins.ini" = {
    owner = "couchdb";
    group = "couchdb";
    mode = "0400";
    content = ''
      [admins]
      admin = ${config.sops.placeholder.couchdb-admin-password}
    '';
    restartUnits = [ "couchdb.service" ];
  };

  sops.templates."couchdb-livesync.env" = {
    owner = "root";
    mode = "0400";
    content = ''
      COUCHDB_ADMIN_PASSWORD=${config.sops.placeholder.couchdb-admin-password}
      LIVESYNC_PASSWORD=${config.sops.placeholder.livesync-password}
    '';
    restartUnits = [
      "couchdb.service"
      "couchdb-livesync-bootstrap.service"
    ];
  };

  # Single-node CouchDB for Self-hosted LiveSync. Bound to loopback: the only
  # path in from the network is cloudflared -> loopback nginx -> 127.0.0.1:5984
  # (desktop/configuration/cloudflared.nix). The admin password comes solely
  # from the SOPS-rendered couchdb-admins.ini, never from `adminPass` (which
  # would land in the Nix store).
  services.couchdb = {
    enable = true;
    bindAddress = "127.0.0.1";
    port = 5984;

    # `single_node` creates `_users`/`_replicator` at startup without an
    # explicit POST /_cluster_setup; the rest mirror the official
    # self-hosted-livesync-server `conf/local.ini` and obsidian-livesync's
    # provision.ts checks. Values are strings because `lib.generators.toINI`
    # serializes Nix bools/ints in a form CouchDB's INI parser does not expect.
    extraConfigFiles = [ couchdbAdminsTemplate ];
    extraConfig = {
      couchdb = {
        single_node = "true";
        max_document_size = "50000000";
      };
      chttpd = {
        require_valid_user = "true";
        enable_cors = "true";
        max_http_request_size = "4294967296";
      };
      chttpd_auth.require_valid_user = "true";
      httpd = {
        "WWW-Authenticate" = ''Basic realm="couchdb"'';
        enable_cors = "true";
      };
      # LiveSync runs both in Electron (`app://obsidian.md`) and the mobile
      # WebView (`capacitor://localhost`), and the tunnel exposes this without
      # Cloudflare Access (the plugin cannot complete Access OAuth), so
      # CouchDB's own require_valid_user + CORS is the boundary.
      cors = {
        credentials = "true";
        origins = "app://obsidian.md,capacitor://localhost,http://localhost";
        headers = "accept, authorization, content-type, origin, referer";
        methods = "GET, PUT, POST, HEAD, DELETE";
        max_age = "3600";
      };
    };
  };

  systemd.services.couchdb-livesync-bootstrap = {
    description = "Provision CouchDB database and user for Self-hosted LiveSync";
    wants = [ "couchdb.service" ];
    after = [ "couchdb.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      EnvironmentFile = couchdbLivesyncEnv;
      ExecStart = lib.getExe couchdbLivesyncBootstrap;
    };
  };

  services.nginx.virtualHosts."obsidian.codebam.ca" = {
    listen = [
      {
        addr = "127.0.0.1";
        port = 80;
      }
      {
        addr = "[::1]";
        port = 80;
      }
    ];
    extraConfig = ''
      allow 127.0.0.1;
      allow ::1;
      deny all;
    '';
    locations."/" = {
      proxyPass = "http://127.0.0.1:5984";
      extraConfig = ''
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_buffering off;
        proxy_request_buffering off;
        proxy_read_timeout 3600s;
        client_max_body_size 100m;
      '';
    };
  };
}
