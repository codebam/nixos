# Consistent nightly backup of the Obsidian LiveSync CouchDB database to
# Cloudflare R2. Invoked by obsidian-couchdb-backup.service (writeShellApplication
# provides strict shell options and runtimeInputs). The admin password and R2
# credentials arrive through EnvironmentFile/RCLONE_CONFIG_PATH, never argv;
# curl reads its auth header from a 0600 config in the unit's RuntimeDirectory.
couchdb_url="${COUCHDB_URL:?COUCHDB_URL is required}"
couchdb_database="${COUCHDB_DATABASE:?COUCHDB_DATABASE is required}"
couchdb_admin_password="${COUCHDB_ADMIN_PASSWORD:?COUCHDB_ADMIN_PASSWORD is required}"
backup_local_dir="${BACKUP_LOCAL_DIR:?BACKUP_LOCAL_DIR is required}"
keep_days="${BACKUP_KEEP_DAYS:?BACKUP_KEEP_DAYS is required}"
r2_bucket="${R2_BUCKET:?R2_BUCKET is required}"
r2_prefix="${R2_PREFIX:-}"
rclone_remote="${RCLONE_REMOTE:?RCLONE_REMOTE is required}"
rclone_config="${RCLONE_CONFIG_PATH:?RCLONE_CONFIG_PATH is required}"
runtime_dir="${RUNTIME_DIRECTORY:?RUNTIME_DIRECTORY is required}"

log() { printf 'obsidian-couchdb-backup: %s\n' "$*"; }
die() {
  printf 'obsidian-couchdb-backup: ERROR: %s\n' "$*" >&2
  exit 1
}

umask 077
curl_config="$runtime_dir/curl-auth.conf"
auth_b64="$(printf 'admin:%s' "$couchdb_admin_password" | base64 -w0)"
printf 'silent\nshow-error\nfail\nheader = "Authorization: Basic %s"\n' "$auth_b64" > "$curl_config"
unset auth_b64

ts="$(date -u +%Y%m%dT%H%M%SZ)"
filename="obsidiannotes-${ts}.json.gz"
mkdir -p "$backup_local_dir"
local_file="$backup_local_dir/$filename"
tmp_file="$(mktemp "$backup_local_dir/.${filename}.XXXXXX")"
cleanup() { rm -f "$tmp_file" "$curl_config"; }
trap cleanup EXIT

log "dumping $couchdb_database from $couchdb_url"
# `_all_docs?include_docs=true&attachments=true` reads a consistent CouchDB
# view of every document (including design docs and base64 attachments)
# through the live HTTP API; it never copies the on-disk database/WAL files.
if ! curl --config "$curl_config" \
  --retry 3 --retry-delay 5 --retry-all-errors \
  --max-time 3600 \
  "$couchdb_url/$couchdb_database/_all_docs?include_docs=true&attachments=true" \
  | gzip -9 > "$tmp_file"; then
  die "CouchDB dump failed"
fi
gzip -t "$tmp_file" || die "dump failed gzip integrity check"
[ -s "$tmp_file" ] || die "dump file is empty"
size="$(stat -c '%s' "$tmp_file")"
mv -f "$tmp_file" "$local_file"
tmp_file=""

remote_target="$rclone_remote:$r2_bucket"
if [ -n "$r2_prefix" ]; then
  remote_target="$remote_target/$r2_prefix"
fi
log "uploading $filename ($size bytes) to $remote_target/"
if ! rclone --config "$rclone_config" copyto "$local_file" "$remote_target/$filename"; then
  die "rclone upload failed (dump kept at $local_file for inspection)"
fi

# Retention: keep the last N days both locally and in R2. Local pruning runs
# only after a successful upload; remote pruning is a separate loud failure.
log "pruning local backups older than ${keep_days} days"
find "$backup_local_dir" -maxdepth 1 -type f -name 'obsidiannotes-*.json.gz' -mtime "+${keep_days}" -delete
log "pruning remote backups older than ${keep_days} days"
if ! rclone --config "$rclone_config" delete "$remote_target" \
  --include 'obsidiannotes-*.json.gz' --min-age "${keep_days}d"; then
  die "rclone remote retention failed"
fi

log "backup complete: $filename"
