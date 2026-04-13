# Traefik infrastructure project

This folder contains reverse proxy infrastructure for TheShop environment.

## What it provides

- Traefik v3.3 HTTPS entrypoint on port 443
- Dashboard on `https://<host>/traefik/`
- Shared Docker network `traefik` for routing app containers from other stacks
- Static certificate and dynamic route wiring from `/var/app/traefik/runtime`

Current local dynamic routes include:

- `https://local.theshop.com`
- `https://kibana.local.theshop.com`
- `https://portainer.local.theshop.com`
- `https://harbor.local.theshop.com`
- `https://db.local.theshop.com`
- `https://directus.local.theshop.com`
- `https://keycloak.local.theshop.com`
- `https://grafana.local.theshop.com`
- `https://prometheus.local.theshop.com`

## Prerequisites

The Traefik image is pulled from Harbor (`${IMAGE_PREFIX}`). Run Harbor init before first deploy:

```bash
./theshop-stack/deploy/init-harbor.sh local
```

## Requirements

- Docker and Docker Compose
- `TRAEFIK_DASHBOARD_AUTH` environment variable in htpasswd format
- Host app data root directory `/var/app` (or override with `APP_DATA_DIR`)
- Host log root directory `/var/logs` (or override with `LOGS_DIR`)

Example value generation:

```bash
printf "admin:$(openssl passwd -apr1 'admin')\n"
```

## Start

You can prepare the shared workspace runtime folders in one command from the workspace root:

```bash
cd /home/m.nozdrevatykh/_code/_workdir/TheShopProject
./bootstrap-local.sh
```

```bash
cd traefik
export TRAEFIK_DASHBOARD_AUTH='admin:$apr1$...'
docker compose up -d
```

## Deploy script

You can use the dedicated helper script for stg/prd flows:

```bash
cd traefik
export TRAEFIK_DASHBOARD_AUTH_STG='admin:$apr1$...'
./deploy.sh deploy stg
```

Common commands:

```bash
./deploy.sh up stg
./deploy.sh down stg
./deploy.sh restart stg
./deploy.sh config stg
```

Remote deploy example:

```bash
export DEPLOY_HOST_STG='user@217.154.114.251'
export APP_DATA_DIR_STG='/var/app'
export DEPLOY_DIR_STG='/var/app/traefik-stg'
export LOGS_DIR_STG='/var/logs'
./deploy.sh deploy stg
```

Traefik runtime files can live under `/var/app/traefik-<env>` by default via the deploy script.

## Native development mode

In native dev mode TheShop runs on the host JVM. Traefik needs to forward `local.theshop.com` to the host instead of the `webshop` Docker container. Two things are required:

1. `extra_hosts: - "host.docker.internal:host-gateway"` is set in `docker-compose.yml` so Traefik can resolve the host from inside the container.
2. `deploy-native-deps.sh start` writes a runtime route override file (`routes-native-override.yml` with priority 110) into the dynamic config directory, pointing `local.theshop.com` → `http://host.docker.internal:8080`.

This override is automatically removed by `deploy-native-deps.sh stop`.

## Mount Policy

Host-side bind mounts in this project are normalized to:

- `/var/app` (runtime configs, certs, dynamic routes)
- `/var/logs` (Traefik logs)

Approved exception:

- `/var/run/docker.sock` (read-only), required for Docker provider service discovery.

## Logs

Traefik writes logs to:

- `/var/logs/traefik/traefik.log`
- `/var/logs/traefik/access.log`

## Network contract with TheShop

- This project creates Docker network `traefik`.
- TheShop services that must be routed by Traefik should join this external network and set `traefik.docker.network=traefik` label.

## Certificates

Current cert files are under `certs/`.

Regenerate self-signed cert:

```bash
./certs/generate-cert.sh --cn 217.154.114.251 --san 217.154.114.251,localhost
```

For domain-based certs, include DNS names in `--san` (example: `--san staging.example.com,localhost`).
