#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CN="${CN:-}"
SAN_INPUT="${SAN:-}"
DAYS="${DAYS:-825}"

usage() {
  cat <<'EOF'
Usage: ./generate-cert.sh --cn <common-name> --san <san1,san2,...> [--days <days>]

Examples:
  ./generate-cert.sh --cn 217.154.114.251 --san 217.154.114.251,localhost
  ./generate-cert.sh --cn 217.154.114.252 --san 217.154.114.252,localhost
  ./generate-cert.sh --cn staging.example.com --san staging.example.com,localhost

Outputs:
  - openssl.cnf
  - cert.pem
  - key.pem
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --cn)
      CN="$2"
      shift 2
      ;;
    --san)
      SAN_INPUT="$2"
      shift 2
      ;;
    --days)
      DAYS="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ -z "$CN" ] || [ -z "$SAN_INPUT" ]; then
  echo "Both --cn and --san are required." >&2
  usage >&2
  exit 1
fi

if ! command -v openssl >/dev/null 2>&1; then
  echo "openssl is required" >&2
  exit 1
fi

IFS=',' read -r -a SAN_LIST <<< "$SAN_INPUT"

ALT_NAMES=""
IP_INDEX=1
DNS_INDEX=1
for raw_value in "${SAN_LIST[@]}"; do
  value="${raw_value#${raw_value%%[![:space:]]*}}"
  value="${value%${value##*[![:space:]]}}"
  [ -z "$value" ] && continue

  if [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    ALT_NAMES+="IP.${IP_INDEX} = ${value}"$'\n'
    IP_INDEX=$((IP_INDEX + 1))
  else
    ALT_NAMES+="DNS.${DNS_INDEX} = ${value}"$'\n'
    DNS_INDEX=$((DNS_INDEX + 1))
  fi
done

if [ -z "$ALT_NAMES" ]; then
  echo "No valid SAN entries provided." >&2
  exit 1
fi

cat > "$SCRIPT_DIR/openssl.cnf" <<EOF
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = v3_req

[dn]
CN = $CN

[v3_req]
subjectAltName = @alt_names

[alt_names]
${ALT_NAMES}
EOF

openssl req -x509 -nodes -days "$DAYS" -newkey rsa:2048 \
  -keyout "$SCRIPT_DIR/key.pem" \
  -out "$SCRIPT_DIR/cert.pem" \
  -config "$SCRIPT_DIR/openssl.cnf"

echo "Generated $SCRIPT_DIR/cert.pem and $SCRIPT_DIR/key.pem"
