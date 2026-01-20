#!/usr/bin/env bash
set -euo pipefail

WALLET_FILE="${WALLET_FILE:-/data/wallet/pool.wallet}"
WALLET_PASSWORD="${WALLET_PASSWORD:-}"
WALLET_PASSWORD_FILE="${WALLET_PASSWORD_FILE:-/data/wallet/wallet.password}"
DAEMON_RPC_HOST="${DAEMON_RPC_HOST:-127.0.0.1}"
DAEMON_RPC_PORT="${DAEMON_RPC_PORT:-11211}"
WALLET_RPC_BIND_IP="${WALLET_RPC_BIND_IP:-127.0.0.1}"
WALLET_RPC_PORT="${WALLET_RPC_PORT:-39996}"
POOL_CONFIG="${POOL_CONFIG:-/config/config.json}"
WALLET_ADDRESS_FILE="${WALLET_ADDRESS_FILE:-${WALLET_FILE}.address}"

wait_for_port() {
  local host="$1"
  local port="$2"
  local name="$3"
  local attempts=0

  while true; do
    if nc -z "${host}" "${port}"; then
      return 0
    fi
    attempts=$((attempts + 1))
    if [ $((attempts % 30)) -eq 0 ]; then
      echo "Waiting for ${name} at ${host}:${port}..."
    fi
    sleep 2
  done
}

generate_password() {
  LC_ALL=C od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
}

ensure_wallet_password() {
  local pwd_dir

  if [ -n "${WALLET_PASSWORD}" ] && [ "${WALLET_PASSWORD}" != "change-me" ] && [ "${WALLET_PASSWORD}" != "" ]; then
    return 0
  fi

  pwd_dir="$(dirname "${WALLET_PASSWORD_FILE}")"
  mkdir -p "${pwd_dir}"

  if [ -f "${WALLET_PASSWORD_FILE}" ]; then
    WALLET_PASSWORD="$(cat "${WALLET_PASSWORD_FILE}")"
    if [ -n "${WALLET_PASSWORD}" ]; then
      return 0
    fi
  fi

  WALLET_PASSWORD="$(generate_password)"
  if [ -z "${WALLET_PASSWORD}" ]; then
    echo "Failed to generate wallet password." >&2
    return 1
  fi
  printf '%s' "${WALLET_PASSWORD}" > "${WALLET_PASSWORD_FILE}"
  chmod 600 "${WALLET_PASSWORD_FILE}" || true
  echo "Generated wallet password and saved to ${WALLET_PASSWORD_FILE}"
}

ensure_pool_config() {
  if [ -f "${POOL_CONFIG}" ]; then
    return 0
  fi

  echo "Pool config not found, copying default to ${POOL_CONFIG}"
  mkdir -p "$(dirname "${POOL_CONFIG}")"
  cp /opt/pool/config.json "${POOL_CONFIG}"
}

extract_wallet_address() {
  local output="$1"
  local addr

  addr="$(printf "%s\n" "${output}" | awk '{for (i=1;i<=NF;i++) if ($i ~ /^Zx[0-9A-Za-z]+$/) {print $i; exit}}')"
  if [ -z "${addr}" ]; then
    addr="$(printf "%s\n" "${output}" | awk 'NF {line=$0} END {print line}')"
  fi
  printf "%s" "${addr}"
}

update_pool_address() {
  local addr="$1"

  if [ -z "${addr}" ]; then
    return 0
  fi

  POOL_CONFIG="${POOL_CONFIG}" POOL_ADDRESS="${addr}" node <<'NODE'
const fs = require('fs');

const configPath = process.env.POOL_CONFIG;
const addr = process.env.POOL_ADDRESS;

const raw = fs.readFileSync(configPath, 'utf8');
const cfg = JSON.parse(raw);

cfg.poolServer = cfg.poolServer || {};
const current = String(cfg.poolServer.poolAddress || '');
const normalized = current.trim().toLowerCase();
const placeholders = new Set([
  '',
  '** pool wallet **',
  'your wallet',
  'zano_pool_wallet_address',
  'zano pool wallet address',
]);

if (!current || placeholders.has(normalized)) {
  cfg.poolServer.poolAddress = addr;
  fs.writeFileSync(configPath, JSON.stringify(cfg, null, 4));
  console.log(`Updated poolAddress in ${configPath}`);
} else {
  console.log(`poolAddress already set in ${configPath}, leaving as-is.`);
}
NODE
}

wallet_dir="$(dirname "${WALLET_FILE}")"
mkdir -p "${wallet_dir}"

ensure_wallet_password
ensure_pool_config

DAEMON_RPC_ADDR="${DAEMON_RPC_HOST}:${DAEMON_RPC_PORT}"

wait_for_port "${DAEMON_RPC_HOST}" "${DAEMON_RPC_PORT}" "daemon RPC"

wallet_address=""
if [ -f "${WALLET_ADDRESS_FILE}" ]; then
  IFS= read -r wallet_address < "${WALLET_ADDRESS_FILE}" || true
fi

if [ ! -f "${WALLET_FILE}" ]; then
  echo "Wallet file not found, creating new wallet at ${WALLET_FILE}"

  # Step 1: Generate the wallet
  # simplewallet might return non-zero even on success when using --command exit
  /opt/zano/simplewallet \
    --generate-new-wallet="${WALLET_FILE}" \
    --password="${WALLET_PASSWORD}" \
    --daemon-address="${DAEMON_RPC_ADDR}" \
    --command exit || true

  if [ ! -f "${WALLET_FILE}" ]; then
    echo "Failed to generate new wallet (file not found)." >&2
    exit 1
  fi

  # Step 2: Extract the address
  address_output="$(/opt/zano/simplewallet \
    --wallet-file="${WALLET_FILE}" \
    --password="${WALLET_PASSWORD}" \
    --daemon-address="${DAEMON_RPC_ADDR}" \
    --command address 2>&1)"

  wallet_address="$(extract_wallet_address "${address_output}")"
  if [ -z "${wallet_address}" ]; then
    echo "${address_output}" >&2
    echo "Failed to read wallet address from simplewallet output." >&2
    exit 1
  fi

  echo "${wallet_address}" > "${WALLET_ADDRESS_FILE}"
  chmod 600 "${WALLET_ADDRESS_FILE}" || true
  echo "Wallet address saved to ${WALLET_ADDRESS_FILE}"
elif [ -z "${wallet_address}" ]; then
  address_output="$(/opt/zano/simplewallet \
    --wallet-file="${WALLET_FILE}" \
    --password="${WALLET_PASSWORD}" \
    --daemon-address="${DAEMON_RPC_ADDR}" \
    --command address 2>&1)"
  wallet_address="$(extract_wallet_address "${address_output}")"
  if [ -n "${wallet_address}" ]; then
    echo "${wallet_address}" > "${WALLET_ADDRESS_FILE}"
    chmod 600 "${WALLET_ADDRESS_FILE}" || true
    echo "Wallet address saved to ${WALLET_ADDRESS_FILE}"
  fi
fi

update_pool_address "${wallet_address}"

exec /opt/zano/simplewallet \
  --wallet-file="${WALLET_FILE}" \
  --password="${WALLET_PASSWORD}" \
  --daemon-address="${DAEMON_RPC_ADDR}" \
  --rpc-bind-ip="${WALLET_RPC_BIND_IP}" \
  --rpc-bind-port="${WALLET_RPC_PORT}" \
  --log-level=0
