#!/usr/bin/env bash
# check-cx43.sh — Hermes no-agent cron: watch Hetzner cx43 restock (twice daily).
#
# Silent (empty stdout) while every location reports available=false, so the
# cron delivers nothing unless the server type can actually be ordered. When
# one or more locations flip to available=true, prints a single line naming
# them (cron delivers stdout verbatim to Telegram). Exits 1 with a stderr
# diagnostic on token/API failure so the cron failure notice surfaces instead
# of being indistinguishable from "still sold out".
#
# Token: HCLOUD_TOKEN if exported, else HCLOUD_TOKEN_FILE, else the
# codebam-owned sops mount /run/secrets/hcloud-token
# (persistent-server/configuration/sops.nix).
set -euo pipefail

# cron/systemd user units can have a minimal PATH; pin the profile + system
# bins (curl lives in /run/current-system, jq in the per-user profile).
export PATH="/etc/profiles/per-user/codebam/bin:/run/current-system/sw/bin:$PATH"

TOKEN="${HCLOUD_TOKEN:-}"
token_file="${HCLOUD_TOKEN_FILE:-/run/secrets/hcloud-token}"
if [ -z "$TOKEN" ] && [ -r "$token_file" ]; then
  TOKEN="$(tr -d '\n' < "$token_file")"
fi
if [ -z "$TOKEN" ]; then
  echo "cx43-check: no readable Hetzner API token (looked for $token_file); see docs/nixos-server-persistent.md" >&2
  exit 1
fi

curlrc="$(mktemp)"
chmod 0600 "$curlrc"
trap 'rm -f "$curlrc"' EXIT
{
  printf 'url = "%s"\n' "https://api.hetzner.cloud/v1/server_types?name=cx43"
  printf 'header = "Authorization: Bearer %s"\n' "$TOKEN"
} > "$curlrc"
resp="$(curl -fsS --max-time 20 --config "$curlrc")"
rm -f "$curlrc"

available="$(jq -r '
  .server_types[]? | select(.name == "cx43")
  | .locations[]? | select(.available == true) | .name
' <<<"$resp" | paste -sd ', ' -)"

if [ -z "$available" ]; then
  exit 0  # sold out everywhere — stay silent
fi
echo "Hetzner cx43 is available now: $available (https://console.hetzner.cloud/)"
