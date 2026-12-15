# nomad-n8n

A Nomad job for a single [n8n](https://n8n.io/) instance, deployed with [Ramble](https://ramble.openwander.org/), the Nomad CLI or the [Wander](https://github.com/open-wander/wander) CLI. The job file parses under both Nomad and Wander.

n8n is fair-code software under the Sustainable Use License. It is not OSI open source. This job runs the Community Edition by default and can run an Enterprise-licensed instance by adding a license key.

## Overview

The job runs two tasks in one group:

- `n8n`: the `n8nio/n8n` image, serving the editor, API and webhooks on port 5678.
- `runner`: the `n8nio/runners` image as a poststart sidecar. n8n 3.x requires an external task runner for Code node execution.

The group uses bridge networking. Both tasks share one network namespace, so the runner reaches the task broker on `127.0.0.1:5679`. Only port 5678 is published. The broker port is not exposed.

Both images use the same version, set by `n8n_version`. The default is `3.5.8`.

## Prerequisites

1. Nomad clients with the Docker driver and the CNI plugins installed. Bridge networking requires the CNI plugins.

2. Secrets in a [Nomad Variable](https://developer.hashicorp.com/nomad/docs/concepts/variables). Generate the keys with `openssl rand -hex 32`:

```bash
nomad var put nomad/jobs/n8n \
  encryption_key="$(openssl rand -hex 32)" \
  runners_auth_token="$(openssl rand -hex 32)"
```

The job fails to start when a required key is missing. With an external PostgreSQL database, `postgres_user` and `postgres_password` are required as well. Add the credentials. Include all keys in one command, because `nomad var put` replaces the whole variable:

```bash
nomad var put nomad/jobs/n8n \
  encryption_key="..." \
  runners_auth_token="..." \
  postgres_user="n8n" \
  postgres_password="..."
```

Keep the encryption key. n8n cannot decrypt stored credentials without it.

3. Storage for `/home/node/.n8n`. The container runs as user `node` (uid 1000). Choose one approach:

   **Docker bind mount** (default):
   ```bash
   mkdir -p /opt/n8n/data
   chown 1000:1000 /opt/n8n/data
   ```

   Bind mounts need volumes enabled in the Docker plugin of the Nomad client config:

   ```hcl
   plugin "docker" {
     config {
       volumes {
         enabled = true
       }
     }
   }
   ```

   Warning: a bind mount is a directory on one client. If the allocation is rescheduled to another client, n8n starts with an empty data directory and, with SQLite, loses all workflows and credentials. Set `bind_node` to the name of the client that holds the directory to pin the allocation to it. For production, use a host volume or a CSI volume.

   **Nomad host volume**: configure a [host volume](https://developer.hashicorp.com/nomad/docs/configuration/client#host_volume-block) named `n8n-data` in the client config. The directory must be owned by uid 1000.

   **CSI volume**: register a CSI volume named `n8n-data` before deploying.

## Usage

With Ramble:

```bash
ramble job run lhaig/nomad-n8n
```

With the Nomad CLI:

```bash
nomad job run nomad-n8n.nomad.hcl
```

### With Traefik

```bash
nomad job run \
  -var="traefik_host=n8n.example.com" \
  nomad-n8n.nomad.hcl
```

When `traefik_host` is set, the job adds Traefik tags, sets `N8N_PROXY_HOPS=1`, and sets the editor and webhook URLs to `https://<traefik_host>`.

### With PostgreSQL

Without `postgres_host`, n8n uses SQLite in the data directory. To use PostgreSQL:

```bash
nomad job run \
  -var="postgres_host=db.example.com" \
  -var="postgres_database=n8n" \
  nomad-n8n.nomad.hcl
```

### With a Nomad host volume

```bash
nomad job run \
  -var="volume_type=host" \
  -var="volume_source=n8n-data" \
  nomad-n8n.nomad.hcl
```

### With a CSI volume

```bash
nomad job run \
  -var="volume_type=csi" \
  -var="volume_source=n8n-data" \
  nomad-n8n.nomad.hcl
```

## Variables

| Name | Description | Default |
|------|-------------|---------|
| `datacenters` | List of datacenters to deploy to | `["dc1"]` |
| `n8n_version` | Image tag for `n8nio/n8n` and `n8nio/runners` | `3.5.8` |
| `port` | Host port for n8n (0 for dynamic) | `0` |
| `cpu` | n8n CPU in MHz | `500` |
| `memory` | n8n memory in MB | `1024` |
| `runner_cpu` | Task runner CPU in MHz | `250` |
| `runner_memory` | Task runner memory in MB | `512` |
| `n8n_host` | Hostname n8n is reached on, used when `traefik_host` is empty | `localhost` |
| `n8n_protocol` | Protocol n8n is reached on. Always `https` when `traefik_host` is set | `http` |
| `timezone` | Timezone for schedules (`GENERIC_TIMEZONE` and `TZ`) | `UTC` |
| `traefik_host` | Hostname for Traefik routing. Empty disables Traefik tags | `""` |
| `traefik_entrypoint` | Traefik entrypoint | `https` |
| `volume_type` | `bind`, `host` or `csi` | `bind` |
| `host_data_path` | Host path for data (bind mode) | `/opt/n8n/data` |
| `bind_node` | Node name to pin the allocation to (bind mode only) | `""` |
| `volume_source` | Nomad volume name (host and csi modes) | `n8n-data` |
| `csi_access_mode` | CSI access mode | `single-node-writer` |
| `csi_attachment_mode` | CSI attachment mode | `file-system` |
| `postgres_host` | PostgreSQL host. Empty uses SQLite | `""` |
| `postgres_port` | PostgreSQL port | `5432` |
| `postgres_database` | PostgreSQL database | `n8n` |
| `postgres_schema` | PostgreSQL schema | `public` |
| `postgres_ssl` | Enable SSL for the database connection | `false` |
| `nomad_var_path` | Nomad Variable path for secrets | `nomad/jobs/n8n` |
| `service_provider` | Service discovery provider (`nomad` or `consul`) | `nomad` |

### Nomad Variable keys

| Key | Required | Description |
|-----|----------|-------------|
| `encryption_key` | yes | `N8N_ENCRYPTION_KEY` |
| `runners_auth_token` | yes | `N8N_RUNNERS_AUTH_TOKEN`, shared by n8n and the runner |
| `postgres_user` | with `postgres_host` | Database user |
| `postgres_password` | with `postgres_host` | Database password |
| `license_activation_key` | no | `N8N_LICENSE_ACTIVATION_KEY` for Enterprise features |

## Enterprise

The Community Edition needs no license entry. To run an Enterprise-licensed single instance, add `license_activation_key` to the Nomad Variable and redeploy:

```bash
nomad var get -out=json nomad/jobs/n8n   # review existing keys first
nomad var put -force nomad/jobs/n8n \
  encryption_key="..." \
  runners_auth_token="..." \
  license_activation_key="..."
```

Which features require a license is listed in the [n8n documentation](https://docs.n8n.io). The job passes the key to n8n unchanged and does not enforce any feature limits.

This job runs one instance. Queue mode and multi-main deployments are not covered here. Use pack-n8n for those.

## Health and shutdown

The service check calls `GET /healthz` on port 5678. The group sets `shutdown_delay` to 10 seconds so Traefik removes the allocation before n8n stops.

## Plain HTTP and secure cookies

n8n sets `N8N_SECURE_COOKIE=true` by default. When `n8n_host` is not `localhost` and `n8n_protocol` is `http`, the browser does not send the session cookie and login fails. Serve n8n over https, for example through Traefik with `traefik_host`. Setting `N8N_SECURE_COOKIE=false` is acceptable only for testing.

## Upgrading n8n

n8n migrates the database forward on start and has no down-migrations. For this reason the job sets `auto_revert = false`, and a failed deployment is not rolled back to the previous version.

Before changing `n8n_version`, back up `/home/node/.n8n` and, if `postgres_host` is set, the PostgreSQL database. To go back to an older version, restore both backups.

## Upgrading from n8n 2.x to 3.x

- Internal task runners are deprecated. This job sets `N8N_RUNNERS_MODE=external` and runs the `runner` task. Both sides need the same `runners_auth_token`.
- Binary data is stored in `~/.n8n/storage`. Do not set `N8N_DEFAULT_BINARY_DATA_MODE=default`, because the value is invalid in v3.
- `WEBHOOK_URL` is deprecated. This job sets `N8N_WEBHOOK_URL`.
- Back up the data directory and the database before upgrading. Keep the encryption key unchanged.
- Update `n8n_version` once. The job uses it for both images.

## Tests

```bash
./tests/validate.sh
```

The script also runs `wander job validate` and expects the `wander` binary in `PATH` or in `$HOME/go/bin`.

The script runs `nomad fmt -check` and `nomad job validate` against the default variables and several variants. It then renders each variant with `nomad job run -output` and checks the result with grep. No Nomad agent is required.

## License

MPL-2.0. This applies to the files in this repository, not to n8n.
