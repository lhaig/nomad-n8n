#!/usr/bin/env bash
# Validates nomad-n8n.nomad.hcl offline. No Nomad agent is needed.
#
#   - nomad fmt -check
#   - nomad job validate (NOMAD_ADDR points at a closed port, so it stays local)
#   - nomad job run -output renders the parsed job as JSON for each variant;
#     content assertions grep that JSON and the raw HCL.
#
# Exits non-zero on the first set of failures (all failures are reported).

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JOB="$ROOT/nomad-n8n.nomad.hcl"
export NOMAD_ADDR="http://127.0.0.1:1"
export PATH="$HOME/go/bin:$PATH"

FAILS=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); }

# check NAME COMMAND...  : passes when the command exits 0
check() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi
}

# has NAME FILE PATTERN : fixed-string grep must match
has() {
  if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1 (missing: $3)"; fi
}

# lacks NAME FILE PATTERN : fixed-string grep must not match
lacks() {
  if grep -qF -- "$3" "$2"; then fail "$1 (found: $3)"; else pass "$1"; fi
}

# hasre NAME FILE REGEX : extended regex must match
hasre() {
  if LC_ALL=C grep -qE -- "$3" "$2"; then pass "$1"; else fail "$1 (no match: $3)"; fi
}

# lacksre NAME FILE REGEX : extended regex must not match
lacksre() {
  if LC_ALL=C grep -qE -- "$3" "$2"; then fail "$1 (found: $3)"; else pass "$1"; fi
}

if [ ! -f "$JOB" ]; then
  fail "job file exists ($JOB)"
  printf '\n%d failure(s)\n' "$FAILS"
  exit 1
fi
pass "job file exists"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# render NAME [-var ...] : writes parsed job JSON to $TMP/NAME.json
render() {
  local name="$1"; shift
  nomad job run -output "$@" "$JOB" >"$TMP/$name.json" 2>"$TMP/$name.err" \
    || { fail "render $name ($(head -c 300 "$TMP/$name.err"))"; : >"$TMP/$name.json"; }
}

# --- formatting and validation ---------------------------------------------
check "nomad fmt -check" nomad fmt -check "$JOB"

PG_VARS=(-var postgres_host=db.example.com)
TF_VARS=(-var traefik_host=n8n.example.com)
HOST_VARS=(-var volume_type=host -var volume_source=n8n-data)
CSI_VARS=(-var volume_type=csi -var volume_source=n8n-data)
ALL_VARS=("${PG_VARS[@]}" "${TF_VARS[@]}" "${HOST_VARS[@]}")

check "validate default"            nomad job validate "$JOB"
check "validate postgres"           nomad job validate "${PG_VARS[@]}" "$JOB"
check "validate traefik"            nomad job validate "${TF_VARS[@]}" "$JOB"
check "validate host volume"        nomad job validate "${HOST_VARS[@]}" "$JOB"
check "validate csi volume"         nomad job validate "${CSI_VARS[@]}" "$JOB"
check "validate postgres+traefik+host" nomad job validate "${ALL_VARS[@]}" "$JOB"
check "validate static port"        nomad job validate -var port=5678 "$JOB"

# Wander (MPL fork of Nomad) must parse the same job.
check "wander validate default"     wander job validate "$JOB"
check "wander validate postgres+traefik+host" wander job validate "${ALL_VARS[@]}" "$JOB"
check "wander validate csi volume"  wander job validate "${CSI_VARS[@]}" "$JOB"
check "wander validate static port" wander job validate -var port=5678 "$JOB"

# --- raw HCL assertions ----------------------------------------------------
has    "HCL: runner task present"          "$JOB" 'task "runner"'
has    "HCL: n8n task present"             "$JOB" 'task "n8n"'
has    "HCL: ui block present"             "$JOB" 'ui {'
has    "HCL: bridge network"               "$JOB" 'mode = "bridge"'
hasre  "HCL: external runners mode"        "$JOB" 'N8N_RUNNERS_MODE[[:space:]]*=[[:space:]]*"external"'
has    "HCL: runner reaches broker on loopback" "$JOB" 'N8N_RUNNERS_TASK_BROKER_URI = "http://127.0.0.1:5679"'
has    "HCL: runner auth token on both sides" "$JOB" 'N8N_RUNNERS_AUTH_TOKEN={{ .runners_auth_token | toJSON }}'
has    "HCL: encryption key from nomadVar" "$JOB" 'N8N_ENCRYPTION_KEY={{ .encryption_key | toJSON }}'
has    "HCL: license guarded by printf"    "$JOB" '{{ with printf "%s" .license_activation_key }}N8N_LICENSE_ACTIVATION_KEY={{ . | toJSON }}{{ end }}'
# Nomad Variable items are structs, so a bare "with .key" is always true.
lacksre "HCL: no bare with guards"         "$JOB" '\{\{ *with \.[a-z_]+'
has    "HCL: runner image"                 "$JOB" 'n8nio/runners:'
has    "HCL: n8n image"                    "$JOB" 'n8nio/n8n:'
has    "HCL: healthz check"                "$JOB" 'path     = "/healthz"'
has    "HCL: shutdown_delay"               "$JOB" 'shutdown_delay'
has    "HCL: data dir"                     "$JOB" '/home/node/.n8n'
has    "HCL: poststart sidecar"            "$JOB" 'hook    = "poststart"'
has    "HCL: nomadVar used"                "$JOB" 'nomadVar'
lacks  "HCL: no latest tag"                "$JOB" ':latest'
lacksre "HCL: no latest version default"   "$JOB" 'default[[:space:]]*=[[:space:]]*"latest"'
lacksre "HCL: no deprecated WEBHOOK_URL"   "$JOB" '(^|[^_A-Z])WEBHOOK_URL'
lacksre "HCL: no bare secret references"   "$JOB" '\{\{ *\.[a-z_]+ *\}\}'
lacksre "HCL: no bare dot values"          "$JOB" '\{\{ *\. *\}\}'
hasre  "HCL: auto_revert disabled"         "$JOB" 'auto_revert[[:space:]]*=[[:space:]]*false'
has    "HCL: bind_node variable"           "$JOB" 'variable "bind_node"'
has    "HCL: bind_node constraint"         "$JOB" '$${node.unique.name}'
hasre  "HCL: postgres secrets quoted"      "$JOB" 'DB_POSTGRESDB_PASSWORD=\{\{ \.postgres_password \| toJSON \}\}'
if [ "$(grep -c 'error_on_missing_key = true' "$JOB")" -ge 2 ]; then
  pass "HCL: required secrets use error_on_missing_key (n8n and runner)"
else
  fail "HCL: required secrets use error_on_missing_key (n8n and runner)"
fi
lacks  "HCL: no invalid binary data mode"  "$JOB" 'N8N_DEFAULT_BINARY_DATA_MODE'
lacksre "HCL: no CDN links"                "$JOB" 'unpkg|cdnjs|jsdelivr|googleapis|cloudflare'
lacksre "HCL: no hardcoded key values"     "$JOB" '(ENCRYPTION_KEY|AUTH_TOKEN|PASSWORD|ACTIVATION_KEY)[[:space:]]*=[[:space:]]*"[^"]+"'
lacks  "HCL: broker port not declared as port" "$JOB" 'port "broker"'
lacksre "HCL: no non-ASCII characters (emoji)" "$JOB" '[^[:print:][:space:]]'

# --- rendered job: default (SQLite, no traefik, bind volume) ---------------
render default
D="$TMP/default.json"
has    "default: image pinned"             "$D" 'n8nio/n8n:3.5.8'
has    "default: runner image pinned"      "$D" 'n8nio/runners:3.5.8'
has    "default: bridge mode"              "$D" '"Mode": "bridge"'
has    "default: http port"                "$D" '"Label": "http"'
lacks  "default: no DB_TYPE"               "$D" 'DB_TYPE'
lacks  "default: no DB_POSTGRESDB"         "$D" 'DB_POSTGRESDB'
lacks  "default: no postgres_user"         "$D" 'postgres_user'
lacks  "default: no traefik tags"          "$D" 'traefik.enable'
lacks  "default: no PROXY_HOPS"            "$D" 'N8N_PROXY_HOPS'
has    "default: bind mount of data dir"   "$D" ':/home/node/.n8n'
if [ "$(grep -c '"VolumeMounts": null' "$D")" -eq 2 ]; then
  pass "default: no volume_mount on either task (bind uses docker volumes)"
else
  fail "default: no volume_mount on either task (bind uses docker volumes)"
fi
lacks  "default: no :latest"               "$D" ':latest'
has    "default: user runs as node mount path" "$D" '/home/node/.n8n'
has    "default: encryption key templated" "$D" 'N8N_ENCRYPTION_KEY'
lacks  "default: no node constraint"       "$D" 'node.unique.name'
has    "default: healthz"                  "$D" '/healthz'
has    "default: external runners"         "$D" '"N8N_RUNNERS_MODE": "external"'
has    "default: timezone"                 "$D" '"GENERIC_TIMEZONE": "UTC"'

# --- rendered job: postgres ------------------------------------------------
render postgres "${PG_VARS[@]}"
P="$TMP/postgres.json"
has    "postgres: DB_TYPE"                 "$P" '"DB_TYPE": "postgresdb"'
has    "postgres: host"                    "$P" '"DB_POSTGRESDB_HOST": "db.example.com"'
has    "postgres: port"                    "$P" '"DB_POSTGRESDB_PORT": "5432"'
has    "postgres: database"                "$P" '"DB_POSTGRESDB_DATABASE": "n8n"'
has    "postgres: schema"                  "$P" '"DB_POSTGRESDB_SCHEMA": "public"'
has    "postgres: ssl flag"                "$P" '"DB_POSTGRESDB_SSL_ENABLED": "false"'
has    "postgres: user from nomadVar"      "$P" 'DB_POSTGRESDB_USER={{ .postgres_user | toJSON }}'
has    "postgres: password from nomadVar"  "$P" 'DB_POSTGRESDB_PASSWORD={{ .postgres_password | toJSON }}'

# --- rendered job: bind_node ------------------------------------------------
render pinned -var bind_node=client-1
N="$TMP/pinned.json"
has    "bind_node: constraint attribute"   "$N" '${node.unique.name}'
has    "bind_node: constraint value"       "$N" '"RTarget": "client-1"'
render pinnedhost -var bind_node=client-1 "${HOST_VARS[@]}"
lacks  "bind_node: ignored for host volumes" "$TMP/pinnedhost.json" 'node.unique.name'

# --- rendered job: traefik -------------------------------------------------
render traefik "${TF_VARS[@]}"
T="$TMP/traefik.json"
has    "traefik: enable tag"               "$T" 'traefik.enable=true'
has    "traefik: host rule"                "$T" 'Host(`n8n.example.com`)'
has    "traefik: entrypoint"               "$T" 'traefik.http.routers.n8n.entrypoints=https'
has    "traefik: proxy hops"               "$T" '"N8N_PROXY_HOPS": "1"'
has    "traefik: editor base url"          "$T" '"N8N_EDITOR_BASE_URL": "https://n8n.example.com"'
has    "traefik: webhook url"              "$T" '"N8N_WEBHOOK_URL": "https://n8n.example.com/"'
lacks  "traefik: no DB_TYPE"               "$T" 'DB_TYPE'

# --- rendered job: host volume ---------------------------------------------
render host "${HOST_VARS[@]}"
H="$TMP/host.json"
has    "host: group volume"                "$H" '"Type": "host"'
has    "host: volume source"               "$H" '"Source": "n8n-data"'
has    "host: volume_mount destination"    "$H" '"Destination": "/home/node/.n8n"'
lacks  "host: no docker bind"              "$H" ':/home/node/.n8n"'

# --- rendered job: csi volume ----------------------------------------------
render csi "${CSI_VARS[@]}"
C="$TMP/csi.json"
has    "csi: group volume"                 "$C" '"Type": "csi"'
has    "csi: attachment mode"              "$C" '"AttachmentMode": "file-system"'
has    "csi: access mode"                  "$C" '"AccessMode": "single-node-writer"'
has    "csi: volume_mount destination"     "$C" '"Destination": "/home/node/.n8n"'

# --- combined --------------------------------------------------------------
render all "${ALL_VARS[@]}"
A="$TMP/all.json"
has    "all: DB_TYPE"                      "$A" '"DB_TYPE": "postgresdb"'
has    "all: traefik"                      "$A" 'traefik.enable=true'
has    "all: host volume"                  "$A" '"Type": "host"'

# --- repo-wide hygiene -----------------------------------------------------
FILES=$(cd "$ROOT" && find . -type f -not -path './.git/*' -not -path './prds/*' -not -name LICENSE -not -path './tests/validate.sh')
hyg() { (cd "$ROOT" && printf '%s\n' "$FILES" | xargs grep -lE "$1" 2>/dev/null); }
if [ -n "$(hyg 'unpkg\.com|cdnjs|jsdelivr')" ]; then fail "no CDN links in repo"; else pass "no CDN links in repo"; fi
if [ -n "$(cd "$ROOT" && printf '%s\n' "$FILES" | LC_ALL=C xargs grep -lE '[^[:print:][:space:]]' 2>/dev/null)" ]; then
  fail "no non-ASCII (emoji) in repo files"; else pass "no non-ASCII (emoji) in repo files"; fi
if [ -n "$(hyg ':latest')" ]; then
  fail "no :latest tags in repo"; else pass "no :latest tags in repo"; fi

printf '\n'
if [ "$FAILS" -gt 0 ]; then
  printf '%d failure(s)\n' "$FAILS"
  exit 1
fi
printf 'all checks passed\n'
