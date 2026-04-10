#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$ROOT_DIR/docker-compose.yml"
CONFIG_BASE_DIR="${CONFIG_BASE_DIR:-/var/app/config}"

load_env_file() {
  local target_env="$1"
  local env_file=""
  local server_env_file="$CONFIG_BASE_DIR/traefik/$target_env.env"

  if [ "$target_env" = "prd" ] && [ -n "${DEPLOY_ENV_FILE_PRD:-}" ]; then
    env_file="$DEPLOY_ENV_FILE_PRD"
  elif [ "$target_env" = "stg" ] && [ -n "${DEPLOY_ENV_FILE_STG:-}" ]; then
    env_file="$DEPLOY_ENV_FILE_STG"
  elif [ -n "${DEPLOY_ENV_FILE:-}" ]; then
    env_file="$DEPLOY_ENV_FILE"
  elif [ -f "$server_env_file" ]; then
    env_file="$server_env_file"
  fi

  if [ ! -f "$env_file" ]; then
    echo "Traefik env file not found: $server_env_file" >&2
    exit 1
  fi

  echo "Loading deploy env file: $env_file"
  set -a
  # shellcheck disable=SC1090
  . "$env_file"
  set +a
}

usage() {
  cat <<'EOF'
Usage: ./deploy.sh [command] [stg|prd]

Commands:
  deploy      Run Traefik stack (docker compose up -d)
  up          Alias for deploy
  down        Stop Traefik stack (docker compose down)
  restart     Restart Traefik stack
  config      Print rendered compose config
  help        Show this help

Environment variables:
  TRAEFIK_DASHBOARD_AUTH           Required dashboard basic auth hash
  APP_DATA_DIR                     Optional host app data base dir (default: /var/app)
  LOGS_DIR                         Optional host logs base dir (default: /var/logs)
  HARBOR_DOCKER_REGISTRY      Required Harbor Docker registry host (e.g. localhost:8082)
  HARBOR_DOCKER_REPO          Required Harbor Docker repo key (e.g. docker-virtual)
  DEPLOY_DIR                       Optional remote target dir (default: /var/app/traefik-<env>)
  DEPLOY_HOST                      Optional SSH target (e.g. user@217.154.114.251)

Environment-specific overrides (suffix with _STG or _PRD):
  TRAEFIK_DASHBOARD_AUTH_STG / TRAEFIK_DASHBOARD_AUTH_PRD
  APP_DATA_DIR_STG / APP_DATA_DIR_PRD
  LOGS_DIR_STG / LOGS_DIR_PRD
  HARBOR_DOCKER_REGISTRY_STG / HARBOR_DOCKER_REGISTRY_PRD
  HARBOR_DOCKER_REPO_STG / HARBOR_DOCKER_REPO_PRD
  DEPLOY_DIR_STG / DEPLOY_DIR_PRD
  DEPLOY_HOST_STG / DEPLOY_HOST_PRD
EOF
}

resolve_env_var() {
  local base_name="$1"
  local target_env="$2"
  local default_value="$3"
  local suffix
  local scoped_var_name

  if [ "$target_env" = "prd" ]; then
    suffix="PRD"
  else
    suffix="STG"
  fi

  scoped_var_name="${base_name}_${suffix}"
  if [ -n "${!scoped_var_name:-}" ]; then
    echo "${!scoped_var_name}"
  elif [ -n "${!base_name:-}" ]; then
    echo "${!base_name}"
  else
    echo "$default_value"
  fi
}

run_compose_local() {
  local command="$1"
  local dashboard_auth="$2"
  local app_data_dir="$3"
  local logs_dir="$4"
  local docker_registry="$5"
  local docker_repo="$6"

  case "$command" in
    deploy|up)
      TRAEFIK_DASHBOARD_AUTH="$dashboard_auth" APP_DATA_DIR="$app_data_dir" LOGS_DIR="$logs_dir" HARBOR_DOCKER_REGISTRY="$docker_registry" HARBOR_DOCKER_REPO="$docker_repo" docker compose -f "$COMPOSE_FILE" up -d
      ;;
    down)
      TRAEFIK_DASHBOARD_AUTH="$dashboard_auth" APP_DATA_DIR="$app_data_dir" LOGS_DIR="$logs_dir" HARBOR_DOCKER_REGISTRY="$docker_registry" HARBOR_DOCKER_REPO="$docker_repo" docker compose -f "$COMPOSE_FILE" down
      ;;
    restart)
      TRAEFIK_DASHBOARD_AUTH="$dashboard_auth" APP_DATA_DIR="$app_data_dir" LOGS_DIR="$logs_dir" HARBOR_DOCKER_REGISTRY="$docker_registry" HARBOR_DOCKER_REPO="$docker_repo" docker compose -f "$COMPOSE_FILE" down
      TRAEFIK_DASHBOARD_AUTH="$dashboard_auth" APP_DATA_DIR="$app_data_dir" LOGS_DIR="$logs_dir" HARBOR_DOCKER_REGISTRY="$docker_registry" HARBOR_DOCKER_REPO="$docker_repo" docker compose -f "$COMPOSE_FILE" up -d
      ;;
    config)
      TRAEFIK_DASHBOARD_AUTH="$dashboard_auth" APP_DATA_DIR="$app_data_dir" LOGS_DIR="$logs_dir" HARBOR_DOCKER_REGISTRY="$docker_registry" HARBOR_DOCKER_REPO="$docker_repo" docker compose -f "$COMPOSE_FILE" config
      ;;
    *)
      echo "Unknown command '$command'" >&2
      usage >&2
      exit 1
      ;;
  esac
}

run_privileged() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    echo "This command needs elevated privileges to prepare Traefik runtime directories" >&2
    exit 1
  fi
}

prepare_runtime_assets_local() {
  local app_data_dir="$1"

  run_privileged mkdir -p "$app_data_dir/traefik/runtime"
  run_privileged rm -rf "$app_data_dir/traefik/runtime/dynamic" "$app_data_dir/traefik/runtime/certs"
  run_privileged cp -R "$ROOT_DIR/dynamic" "$app_data_dir/traefik/runtime/dynamic"
  run_privileged cp -R "$ROOT_DIR/certs" "$app_data_dir/traefik/runtime/certs"
}

ensure_harbor_images() {
  if [ "${SKIP_HARBOR_MIRROR:-false}" = "true" ]; then
    return
  fi

  local target_env="$1"
  local mirror_script="$ROOT_DIR/../harbor/mirror-images.sh"

  if [ ! -x "$mirror_script" ]; then
    echo "Mirror script not executable: $mirror_script" >&2
    echo "Run: chmod +x $mirror_script" >&2
    exit 1
  fi

  HARBOR_ENV="$target_env" "$mirror_script" "$target_env" --project traefik
}

run_compose_remote() {
  local command="$1"
  local dashboard_auth="$2"
  local deploy_host="$3"
  local deploy_dir="$4"
  local app_data_dir="$5"
  local logs_dir="$6"
  local docker_registry="$7"
  local docker_repo="$8"

  echo "Syncing Traefik files to $deploy_host:$deploy_dir"
  ssh "$deploy_host" "mkdir -p '$deploy_dir' '$logs_dir/traefik' '$app_data_dir/traefik/runtime'"
  rsync -az --delete \
    --exclude='.git' \
    --exclude='*.log' \
    "$ROOT_DIR/" "$deploy_host:$deploy_dir/"

  ssh "$deploy_host" "rm -rf '$app_data_dir/traefik/runtime/dynamic' '$app_data_dir/traefik/runtime/certs'"
  rsync -az "$ROOT_DIR/dynamic/" "$deploy_host:$app_data_dir/traefik/runtime/dynamic/"
  rsync -az "$ROOT_DIR/certs/" "$deploy_host:$app_data_dir/traefik/runtime/certs/"

  local remote_compose="TRAEFIK_DASHBOARD_AUTH='$dashboard_auth' APP_DATA_DIR='$app_data_dir' LOGS_DIR='$logs_dir' HARBOR_DOCKER_REGISTRY='$docker_registry' HARBOR_DOCKER_REPO='$docker_repo' docker compose -f '$deploy_dir/docker-compose.yml'"

  case "$command" in
    deploy|up)
      ssh "$deploy_host" "$remote_compose up -d"
      ;;
    down)
      ssh "$deploy_host" "$remote_compose down"
      ;;
    restart)
      ssh "$deploy_host" "$remote_compose down"
      ssh "$deploy_host" "$remote_compose up -d"
      ;;
    config)
      ssh "$deploy_host" "$remote_compose config"
      ;;
    *)
      echo "Unknown command '$command'" >&2
      usage >&2
      exit 1
      ;;
  esac
}

main() {
  local command="${1:-deploy}"
  local target_env="${2:-${DEPLOY_ENV:-stg}}"

  case "$target_env" in
    stg|prd)
      ;;
    *)
      echo "Unknown environment '$target_env'. Use 'stg' or 'prd'." >&2
      exit 1
      ;;
  esac

  if [ "$command" = "help" ] || [ "$command" = "-h" ] || [ "$command" = "--help" ]; then
    usage
    exit 0
  fi

  load_env_file "$target_env"

  local dashboard_auth
  dashboard_auth="$(resolve_env_var "TRAEFIK_DASHBOARD_AUTH" "$target_env" "")"
  if [ -z "$dashboard_auth" ]; then
    echo "TRAEFIK_DASHBOARD_AUTH (or TRAEFIK_DASHBOARD_AUTH_${target_env^^}) must be set" >&2
    exit 1
  fi

  local deploy_host
  deploy_host="$(resolve_env_var "DEPLOY_HOST" "$target_env" "")"

  local app_data_dir
  app_data_dir="$(resolve_env_var "APP_DATA_DIR" "$target_env" "/var/app")"

  local logs_dir
  logs_dir="$(resolve_env_var "LOGS_DIR" "$target_env" "/var/logs")"

  local deploy_dir
  deploy_dir="$(resolve_env_var "DEPLOY_DIR" "$target_env" "$app_data_dir/traefik-$target_env")"

  case "$command" in
    deploy|up|restart)
      ensure_harbor_images "$target_env"
      ;;
  esac

  local docker_registry
  docker_registry="$(resolve_env_var "HARBOR_DOCKER_REGISTRY" "$target_env" "")"
  if [ -z "$docker_registry" ]; then
    echo "HARBOR_DOCKER_REGISTRY (or HARBOR_DOCKER_REGISTRY_${target_env^^}) must be set" >&2
    exit 1
  fi

  local docker_repo
  docker_repo="$(resolve_env_var "HARBOR_DOCKER_REPO" "$target_env" "")"
  if [ -z "$docker_repo" ]; then
    echo "HARBOR_DOCKER_REPO (or HARBOR_DOCKER_REPO_${target_env^^}) must be set" >&2
    exit 1
  fi

  if [ -n "$deploy_host" ] && [ "$deploy_host" != "LOCAL" ]; then
    run_compose_remote "$command" "$dashboard_auth" "$deploy_host" "$deploy_dir" "$app_data_dir" "$logs_dir" "$docker_registry" "$docker_repo"
  else
    if [ "$command" != "down" ]; then
      prepare_runtime_assets_local "$app_data_dir"
    fi
    run_compose_local "$command" "$dashboard_auth" "$app_data_dir" "$logs_dir" "$docker_registry" "$docker_repo"
  fi
}

main "$@"
