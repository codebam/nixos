{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.services.tailscale) package;
  tailscale = lib.getExe package;

  # sops-nix's default mount point for a secret named in the default sops file
  # (`/run/secrets/<name>`). Spelled out rather than read back through
  # `config.sops.secrets` because sops.nix declares these keys only once they
  # exist in secrets/secrets.yaml -- sops-install-secrets validates every
  # declared key at build time, so an unconditional declaration would make the
  # toplevel unbuildable until the OAuth client is created. A path that is not
  # mounted simply fails the `-r` test below, which is the "not configured"
  # branch.
  secretPath = name: "/run/secrets/${name}";
  oauthId = secretPath "tailscale-oauth-client-id";
  oauthSecret = secretPath "tailscale-oauth-client-secret";
  authKey = secretPath "tailscale-authkey";

  # No credential ever reaches a command line. /proc/<pid>/cmdline is
  # world-readable, and the unit's journal is not a secret store either, so
  # curl reads the OAuth client secret, the access token and the request body
  # from --config files in the unit's private tmpfs, and `tailscale up` reads
  # the key from a file (`--auth-key=file:`).
  joinScript = ''
    set -euo pipefail

    key_file="$RUNTIME_DIRECTORY/authkey"

    # -s, not -r: a declared secret that is mounted but still empty (the key
    # was added to secrets.yaml before its value) must read as "not configured"
    # instead of sending an empty client id to the API.
    if [[ -s ${lib.escapeShellArg oauthId} && -s ${lib.escapeShellArg oauthSecret} ]]; then
      umask 077

      # 1. Client-credentials grant: an OAuth client id/secret is not itself an
      # API credential, it has to be exchanged for a one-hour access token.
      # https://tailscale.com/kb/1215/oauth-clients
      {
        printf 'url = "%s"\n' 'https://api.tailscale.com/api/v2/oauth/token'
        printf 'data-urlencode = "client_id=%s"\n' "$(<${lib.escapeShellArg oauthId})"
        printf 'data-urlencode = "client_secret=%s"\n' "$(<${lib.escapeShellArg oauthSecret})"
        printf 'data-urlencode = "grant_type=client_credentials"\n'
      } > "$RUNTIME_DIRECTORY/token-curlrc"
      response="$(curl --config "$RUNTIME_DIRECTORY/token-curlrc" --silent --show-error --fail)"
      rm -f "$RUNTIME_DIRECTORY/token-curlrc"

      token="$(printf '%s' "$response" | jq -r '.access_token // empty')"
      if [[ -z "$token" ]]; then
        echo "tailscale-join: the Tailscale OAuth token endpoint returned no access token. The OAuth client needs the auth_keys scope (with tag:server selected); see docs/hetzner-ephemeral-server.md." >&2
        exit 1
      fi

      # 2. Mint the node key itself: single-use, ephemeral (it disappears from
      # the tailnet when this machine is destroyed) and preauthorised, so no
      # human has to approve the new node.
      printf '%s\n' '{"capabilities":{"devices":{"create":{"reusable":false,"ephemeral":true,"preauthorized":true,"tags":["tag:server"]}}},"expirySeconds":3600}' > "$RUNTIME_DIRECTORY/key-request.json"
      {
        printf 'url = "%s"\n' 'https://api.tailscale.com/api/v2/tailnet/-/keys'
        printf 'header = "Authorization: Bearer %s"\n' "$token"
        printf 'header = "%s"\n' 'Content-Type: application/json'
        printf 'data-binary = "@%s"\n' "$RUNTIME_DIRECTORY/key-request.json"
      } > "$RUNTIME_DIRECTORY/key-curlrc"
      response="$(curl --config "$RUNTIME_DIRECTORY/key-curlrc" --silent --show-error --fail)"
      rm -f "$RUNTIME_DIRECTORY/key-curlrc" "$RUNTIME_DIRECTORY/key-request.json"

      key="$(printf '%s' "$response" | jq -r '.key // empty')"
      if [[ -z "$key" ]]; then
        echo "tailscale-join: the Tailscale API returned no auth key. tag:server must be owned by the OAuth client in the ACL tagOwners section; see docs/hetzner-ephemeral-server.md." >&2
        exit 1
      fi
      printf '%s' "$key" > "$key_file"
      how="an API-minted ephemeral key"
    elif [[ -s ${lib.escapeShellArg authKey} ]]; then
      # Fallback for a hand-minted key: strip the trailing newline sops adds so
      # the value handed to tailscaled is exactly the tskey-auth-* string.
      tr -d '\r\n' < ${lib.escapeShellArg authKey} > "$key_file"
      how="the static tailscale-authkey secret"
    else
      echo "tailscale-join: no Tailscale credentials configured (sops secrets tailscale-oauth-client-id + tailscale-oauth-client-secret, or tailscale-authkey); leaving this node unjoined." >&2
      exit 0
    fi

    echo "tailscale-join: joining the tailnet with $how"
    # No --ssh: this host uses its own sshd with the fleet's keys. Tailscale
    # SSH would intercept :22 and demand an `ssh` block in the tailnet policy,
    # which is a second, independent authorisation surface for no gain here.
    # --advertise-exit-node repeats services.tailscale.extraSetFlags:
    # `tailscale up` rewrites the whole pref set, and dropping the flag here
    # would silently take the host out of its exit-node role.
    # Keep the tailnet node name aligned with the NixOS hostname: the ephemeral
    # nixos-server stays `nixos-server`, while the persistent Vultr server joins
    # as `nixos-server-persistent` instead of colliding with it.
    ${tailscale} up \
      --auth-key="file:$key_file" \
      --hostname=${config.networking.hostName} \
      --advertise-tags=tag:server \
      --advertise-exit-node \
      --accept-dns=false

    touch "$STATE_DIRECTORY/done"
  '';
in
{
  services.tailscale = {
    enable = true;
    # Open UDP 41641 on a public VPS so Tailscale establishes direct WireGuard
    # tunnels instead of relaying through DERP.
    openFirewall = true;
    # "both", not "client": this host relays for the tailnet as a subnet
    # router/exit node, and only "server"/"both" make the module enable
    # IPv4 and IPv6 forwarding (net.*.conf.all.forwarding) at boot. It is
    # still a tailnet client too -- MagicDNS, Serve -- hence "both" rather
    # than bare "server".
    useRoutingFeatures = "both";
    # Forwarding alone does not make the host serve: the advertisement is a
    # tailscaled pref that otherwise lives only in /var/lib/tailscale, so a
    # reprovision from a snapshot would silently drop it. Declaring it here
    # makes the module run `tailscale set` in a oneshot after tailscaled
    # starts. --operator lets user codebam drive the CLI without root.
    extraSetFlags = [
      "--operator=codebam"
      "--advertise-exit-node"
    ];
  };

  systemd.services.tailscale-join = {
    description = "Join the tailnet with an ephemeral key minted through the Tailscale API";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "network-online.target"
      "tailscaled.service"
    ];
    # sops-install-secrets is ordered but not required: with no credentials at
    # all the unit logs that and exits 0, so an image without secrets still
    # boots to a reachable sshd.
    after = [
      "network-online.target"
      "tailscaled.service"
      "sops-install-secrets.service"
    ];
    # One join per boot is enough. /var/lib/tailscale-join survives reboots on a
    # persistent-via-recreate host only within one instance's life: snapshots
    # are taken with the state scrubbed (docs/hetzner-ephemeral-server.md
    # §4b.4 stops tailscaled and removes /var/lib/tailscale and this marker
    # before create-image), so a server restored from a snapshot always
    # starts unjoined and mints a fresh ephemeral key at boot. A snapshot
    # that kept either path would bake in a node identity whose ephemeral
    # registration expires while the host is off -- unrecoverable except via
    # the Hetzner console -- which is why the scrub is a hard provisioning
    # step, not housekeeping. The stale registration left in the tailnet by
    # the deleted instance is pruned before create (§4b.5), so the join
    # lands on the exact hostname with no `-1` suffix.
    unitConfig = {
      ConditionPathExists = "!/var/lib/tailscale-join/done";
      StartLimitIntervalSec = 300;
      StartLimitBurst = 10;
    };
    path = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
      package
    ];
    script = joinScript;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Private tmpfs for the minted key and the curl configs; gone when the
      # unit stops, and 0700 so no other user on the box can read the key.
      RuntimeDirectory = "tailscale-join";
      RuntimeDirectoryMode = "0700";
      StateDirectory = "tailscale-join";
      # A failed API call is usually DNS/network not being ready yet on a fresh
      # boot, so retry rather than leaving the node unjoined.
      Restart = "on-failure";
      RestartSec = 15;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      LockPersonality = true;
      RestrictRealtime = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
      ];
    };
  };
}
