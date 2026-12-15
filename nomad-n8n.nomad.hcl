# The "n8n" job runs a single n8n instance (Community Edition, or Enterprise
# with a license key) together with an external task runner sidecar.
#
# n8n is fair-code software under the Sustainable Use License. For more
# information on n8n, refer to:
#
#     https://docs.n8n.io
#
# Secrets are read from a Nomad Variable (see nomad_var_path). Required keys:
# encryption_key and runners_auth_token. Optional keys: postgres_user and
# postgres_password (when postgres_host is set) and license_activation_key.

variable "datacenters" {
  description = "List of datacenters to deploy to"
  type        = list(string)
  default     = ["dc1"]
}

variable "n8n_version" {
  description = "n8n and n8n runners Docker image tag (both images must use the same version)"
  type        = string
  default     = "3.5.8"
}

variable "port" {
  description = "Host port to expose n8n on (0 for dynamic)"
  type        = number
  default     = 0
}

variable "cpu" {
  description = "n8n CPU allocation in MHz"
  type        = number
  default     = 500
}

variable "memory" {
  description = "n8n memory allocation in MB"
  type        = number
  default     = 1024
}

variable "runner_cpu" {
  description = "Task runner CPU allocation in MHz"
  type        = number
  default     = 250
}

variable "runner_memory" {
  description = "Task runner memory allocation in MB"
  type        = number
  default     = 512
}

variable "n8n_host" {
  description = "Hostname n8n is reached on (used when traefik_host is empty)"
  type        = string
  default     = "localhost"
}

variable "n8n_protocol" {
  description = "Protocol n8n is reached on (http or https). Always https when traefik_host is set"
  type        = string
  default     = "http"
}

variable "timezone" {
  description = "Timezone for n8n schedules (GENERIC_TIMEZONE and TZ)"
  type        = string
  default     = "UTC"
}

variable "traefik_host" {
  description = "Hostname for Traefik routing (empty to disable Traefik tags)"
  type        = string
  default     = ""
}

variable "traefik_entrypoint" {
  description = "Traefik entrypoint to attach the router to"
  type        = string
  default     = "https"
}

variable "volume_type" {
  description = "Storage type for /home/node/.n8n: bind, host or csi"
  type        = string
  default     = "bind"
}

variable "host_data_path" {
  description = "Host path for n8n data (bind mode, must be owned by uid 1000)"
  type        = string
  default     = "/opt/n8n/data"
}

variable "bind_node" {
  description = "Node name to pin the allocation to (bind mode only). Without it a reschedule starts with empty data"
  type        = string
  default     = ""
}

variable "volume_source" {
  description = "Nomad volume name (host and csi modes)"
  type        = string
  default     = "n8n-data"
}

variable "csi_access_mode" {
  description = "CSI access mode (csi mode)"
  type        = string
  default     = "single-node-writer"
}

variable "csi_attachment_mode" {
  description = "CSI attachment mode (csi mode)"
  type        = string
  default     = "file-system"
}

variable "postgres_host" {
  description = "PostgreSQL host (empty to use SQLite)"
  type        = string
  default     = ""
}

variable "postgres_port" {
  description = "PostgreSQL port"
  type        = number
  default     = 5432
}

variable "postgres_database" {
  description = "PostgreSQL database name"
  type        = string
  default     = "n8n"
}

variable "postgres_schema" {
  description = "PostgreSQL schema"
  type        = string
  default     = "public"
}

variable "postgres_ssl" {
  description = "Enable SSL for the PostgreSQL connection"
  type        = bool
  default     = false
}

variable "nomad_var_path" {
  description = "Nomad Variable path holding the secrets"
  type        = string
  default     = "nomad/jobs/n8n"
}

variable "service_provider" {
  description = "Service discovery provider (nomad or consul)"
  type        = string
  default     = "nomad"
}

locals {
  use_traefik = var.traefik_host != ""
  use_pg      = var.postgres_host != ""
  host        = local.use_traefik ? var.traefik_host : var.n8n_host
  protocol    = local.use_traefik ? "https" : var.n8n_protocol
  public_url  = "${local.protocol}://${local.host}"
}

job "n8n" {
  datacenters = var.datacenters
  type        = "service"

  # For more information and examples on the "update" block, refer to:
  #
  #     https://developer.hashicorp.com/nomad/docs/job-specification/update
  #
  update {
    max_parallel      = 1
    min_healthy_time  = "30s"
    healthy_deadline  = "5m"
    progress_deadline = "10m"
    # n8n migrates the database forward on start and has no down-migrations,
    # so reverting to the previous version would not roll the data back.
    auto_revert = false
  }

  migrate {
    max_parallel     = 1
    health_check     = "checks"
    min_healthy_time = "30s"
    healthy_deadline = "5m"
  }

  ui {
    description = "n8n - Workflow automation"
    link {
      label = "n8n documentation"
      url   = "https://docs.n8n.io"
    }
  }

  group "n8n" {
    count = 1

    # Let Traefik drop the allocation from its routes before the task stops.
    shutdown_delay = "10s"

    restart {
      attempts = 3
      interval = "30m"
      delay    = "15s"
      mode     = "fail"
    }

    # Bridge mode gives n8n and the runner one shared network namespace, so
    # the runner reaches the task broker on 127.0.0.1:5679. Only the editor
    # and webhook port is published; the broker port is not.
    network {
      mode = "bridge"

      # Dynamic host port by default; a static one when port is above 0.
      dynamic "port" {
        for_each = var.port > 0 ? [1] : []
        labels   = ["http"]

        content {
          static = var.port
          to     = 5678
        }
      }

      dynamic "port" {
        for_each = var.port > 0 ? [] : [1]
        labels   = ["http"]

        content {
          to = 5678
        }
      }
    }

    # Bind mounts live on one node's disk. Pin the allocation to that node so
    # a reschedule never starts n8n with an empty data directory.
    dynamic "constraint" {
      for_each = var.volume_type == "bind" && var.bind_node != "" ? [1] : []

      content {
        attribute = "$${node.unique.name}"
        value     = var.bind_node
      }
    }

    # Nomad host and CSI volumes are declared at group level. Bind mode uses
    # a Docker volume on the n8n task instead.
    dynamic "volume" {
      for_each = var.volume_type == "host" ? [1] : []
      labels   = ["n8n-data"]

      content {
        type      = "host"
        source    = var.volume_source
        read_only = false
      }
    }

    dynamic "volume" {
      for_each = var.volume_type == "csi" ? [1] : []
      labels   = ["n8n-data"]

      content {
        type            = "csi"
        source          = var.volume_source
        read_only       = false
        attachment_mode = var.csi_attachment_mode
        access_mode     = var.csi_access_mode
      }
    }

    # For more information and examples on the "service" block, refer to:
    #
    #     https://developer.hashicorp.com/nomad/docs/job-specification/service
    #
    service {
      name     = "n8n"
      port     = "http"
      provider = var.service_provider

      tags = flatten([
        ["n8n", "automation"],
        local.use_traefik ? [
          "traefik.enable=true",
          "traefik.http.routers.n8n.rule=Host(`${var.traefik_host}`)",
          "traefik.http.routers.n8n.entrypoints=${var.traefik_entrypoint}",
          "traefik.http.routers.n8n.tls=true",
        ] : [],
      ])

      check {
        name     = "healthz"
        type     = "http"
        path     = "/healthz"
        interval = "15s"
        timeout  = "5s"

        check_restart {
          limit = 3
          grace = "90s"
        }
      }
    }

    task "n8n" {
      driver = "docker"

      config {
        image          = "n8nio/n8n:${var.n8n_version}"
        ports          = ["http"]
        auth_soft_fail = true

        volumes = var.volume_type == "bind" ? ["${var.host_data_path}:/home/node/.n8n"] : []
      }

      dynamic "volume_mount" {
        for_each = var.volume_type == "bind" ? [] : [1]

        content {
          volume      = "n8n-data"
          destination = "/home/node/.n8n"
          read_only   = false
        }
      }

      # Non-secret configuration. Database variables are only set when
      # postgres_host is set; otherwise n8n uses SQLite in /home/node/.n8n.
      env = merge(
        {
          N8N_PORT         = "5678"
          N8N_HOST         = local.host
          N8N_PROTOCOL     = local.protocol
          GENERIC_TIMEZONE = var.timezone
          TZ               = var.timezone
          N8N_RUNNERS_MODE = "external"
        },
        local.host != "localhost" ? {
          N8N_EDITOR_BASE_URL = local.public_url
          N8N_WEBHOOK_URL     = "${local.public_url}/"
        } : {},
        local.use_traefik ? {
          N8N_PROXY_HOPS = "1"
        } : {},
        local.use_pg ? {
          DB_TYPE                   = "postgresdb"
          DB_POSTGRESDB_HOST        = var.postgres_host
          DB_POSTGRESDB_PORT        = "${var.postgres_port}"
          DB_POSTGRESDB_DATABASE    = var.postgres_database
          DB_POSTGRESDB_SCHEMA      = var.postgres_schema
          DB_POSTGRESDB_SSL_ENABLED = "${var.postgres_ssl}"
        } : {},
      )

      # Required secrets. error_on_missing_key fails the render when a key is
      # missing instead of writing <no value>. Values are written with toJSON
      # so characters such as # and quotes survive the env file parser.
      template {
        data = <<-EOT
{{ with nomadVar "${var.nomad_var_path}" }}
N8N_ENCRYPTION_KEY={{ .encryption_key | toJSON }}
N8N_RUNNERS_AUTH_TOKEN={{ .runners_auth_token | toJSON }}
%{if local.use_pg~}
DB_POSTGRESDB_USER={{ .postgres_user | toJSON }}
DB_POSTGRESDB_PASSWORD={{ .postgres_password | toJSON }}
%{endif~}
{{ end }}
        EOT

        destination          = "secrets/n8n.env"
        env                  = true
        error_on_missing_key = true
      }

      # Optional secret in its own template: with error_on_missing_key even
      # "with .missing" would fail, so this one cannot use it. Nomad Variable
      # items are structs, so the guard converts to a string with printf first.
      template {
        data = <<-EOT
{{ with nomadVar "${var.nomad_var_path}" }}{{ with printf "%s" .license_activation_key }}N8N_LICENSE_ACTIVATION_KEY={{ . | toJSON }}{{ end }}{{ end }}
        EOT

        destination = "secrets/license.env"
        env         = true
      }

      resources {
        cpu    = var.cpu
        memory = var.memory
      }
    }

    # External task runner (required in n8n v3). It connects to the broker
    # in the n8n task over the shared loopback interface.
    task "runner" {
      driver = "docker"

      lifecycle {
        hook    = "poststart"
        sidecar = true
      }

      config {
        image          = "n8nio/runners:${var.n8n_version}"
        auth_soft_fail = true
      }

      env {
        N8N_RUNNERS_TASK_BROKER_URI = "http://127.0.0.1:5679"
        GENERIC_TIMEZONE            = var.timezone
        TZ                          = var.timezone
      }

      template {
        data = <<-EOT
{{ with nomadVar "${var.nomad_var_path}" }}
N8N_RUNNERS_AUTH_TOKEN={{ .runners_auth_token | toJSON }}
{{ end }}
        EOT

        destination          = "secrets/runner.env"
        env                  = true
        error_on_missing_key = true
      }

      resources {
        cpu    = var.runner_cpu
        memory = var.runner_memory
      }
    }
  }
}
