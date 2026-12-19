{ lib, pkgs, ... }:
let
  # Official Self-hosted LiveSync CLI, pinned by the 1.0.57-cli image digest
  # (the same headless protocol implementation as the Obsidian plugin). The
  # server keeps a real filesystem mirror of the CouchDB vault so the obsidian
  # MCP server and the archiver cron can run on this host with the desktop off.
  cliImage = "ghcr.io/vrtmrz/livesync-cli@sha256:9830f3cb71fa60b30dcd04031da72f5d926d91b0ece2e576055b5079f8c114f8";

  # Non-secret settings copied from the vault's desktop LiveSync profile.
  # Content-affecting fields (pathNormalizationVersion=0, E2EEAlgorithm=v2,
  # encryptInternalMetadata, usePathObfuscation) must match or document IDs
  # and paths diverge.
  baseSettings = {
    E2EEAlgorithm = "v2";
    encrypt = true;
    encryptInternalMetadata = true;
    usePathObfuscation = true;
    idDerivationVersion = 1;
    configPassphraseStore = "";
    couchDB_URI = "http://127.0.0.1:5984";
    couchDB_USER = "livesync";
    couchDB_DBNAME = "obsidiannotes";
    activeConfigurationId = "local-couchdb";
    remoteType = "";
    isConfigured = true;
    pathNormalizationVersion = 0;
    hashAlg = "xxhash64";
    chunkSplitterVersion = "v3-rabin-karp";
    disableRequestURI = true;
    gcDelay = 0;
    liveSync = true;
    useHistory = true;
    notifyThresholdOfRemoteStorageSize = 0;
    additionalSuffixOfDatabaseName = "53c8d4e46cec6156";
    deviceAndVaultName = "nixos-server";
    settingVersion = 10;
  };

  baseSettingsJson = pkgs.writeText "obsidian-livesync-base-settings.json" (
    builtins.toJSON baseSettings
  );

  # The secrets arrive as separate root-only sops files, so compose the JSON
  # with jq (never string-interpolate secrets into JSON). The CLI expects
  # encryptedIdDerivationKey (idDerivationVersion=1) and decrypts it with the
  # plugin's fixed empty-config passphrase "*", the same as the desktop file.
  settingsScript = pkgs.writeShellApplication {
    name = "obsidian-livesync-settings";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      set -euo pipefail
      out="$1"
      pass="$(cat /run/secrets/obsidian-livesync-e2ee-passphrase)"
      idenc="$(cat /run/secrets/obsidian-livesync-id-derivation-key-encrypted)"
      couchpw="$(cat /run/secrets/livesync-password)"
      uri="sls+http://livesync:$(jq -rn --arg v "$couchpw" '$v|@uri')@127.0.0.1:5984?db=obsidiannotes"
      tmp="$(mktemp "$out.XXXXXX")"
      trap 'rm -f "$tmp"' EXIT
      jq -n --slurpfile base ${baseSettingsJson} \
        --arg pass "$pass" --arg idenc "$idenc" --arg couchpw "$couchpw" --arg uri "$uri" '
        $base[0] + {
          passphrase: $pass,
          encryptedIdDerivationKey: $idenc,
          couchDB_PASSWORD: $couchpw,
          remoteConfigurations: {
            "local-couchdb": {
              id: "local-couchdb",
              name: "CouchDB 127.0.0.1",
              uri: $uri,
              isEncrypted: false
            }
          }
        }' > "$tmp"
      install -m 0400 -o codebam -g users "$tmp" "$out"
      rm -f "$tmp"
    '';
  };
in
{
  systemd.tmpfiles.rules = [
    "d /srv/obsidian 0755 codebam users -"
    "d /srv/obsidian/livesync-db 0700 codebam users -"
  ];

  systemd.services.obsidian-vault-sync = {
    description = "Headless Self-hosted LiveSync mirror for the Obsidian vault";
    after = [
      "couchdb.service"
      "couchdb-livesync-bootstrap.service"
      "sops-install-secrets.service"
      "srv.mount"
    ];
    wants = [
      "couchdb.service"
      "couchdb-livesync-bootstrap.service"
    ];
    requires = [ "srv.mount" ];
    wantedBy = [ "multi-user.target" ];

    path = [ pkgs.podman ];

    serviceConfig = {
      Type = "simple";
      Restart = "always";
      RestartSec = 10;
      TimeoutStartSec = 0;
      TimeoutStopSec = 30;
      RuntimeDirectory = "obsidian-livesync";
      RuntimeDirectoryMode = "0700";
      ExecStartPre = [
        # obsidian-mcp requires a `.obsidian` directory to treat the mirror as
        # an initialized vault; LiveSync ignores hidden dirs so create it here.
        "${pkgs.coreutils}/bin/install -d -m 0755 -o codebam -g users /home/codebam/Documents/notes /home/codebam/Documents/notes/.obsidian"
        "${lib.getExe settingsScript} /run/obsidian-livesync/settings.json"
      ];
      ExecStart = lib.escapeShellArgs [
        (lib.getExe' pkgs.podman "podman")
        "run"
        "--rm"
        "--replace"
        "--name"
        "obsidian-vault-sync"
        "--network"
        "host"
        "--user"
        "1000:100"
        "-e"
        "HOME=/tmp"
        "-v"
        "/srv/obsidian/livesync-db:/data"
        "-v"
        "/home/codebam/Documents/notes:/vault"
        "-v"
        "/run/obsidian-livesync/settings.json:/settings.json:ro"
        cliImage
        "--settings"
        "/settings.json"
        "--vault"
        "/vault"
        "daemon"
      ];
    };
  };
}
