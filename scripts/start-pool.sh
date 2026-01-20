#!/usr/bin/env bash
set -euo pipefail

POOL_CONFIG="${POOL_CONFIG:-/config/config.json}"
REDIS_HOST="${REDIS_HOST:-127.0.0.1}"
REDIS_PORT="${REDIS_PORT:-6379}"
DAEMON_RPC_HOST="${DAEMON_RPC_HOST:-127.0.0.1}"
DAEMON_RPC_PORT="${DAEMON_RPC_PORT:-11211}"
WALLET_RPC_HOST="${WALLET_RPC_HOST:-127.0.0.1}"
WALLET_RPC_PORT="${WALLET_RPC_PORT:-39996}"

if [ ! -f "${POOL_CONFIG}" ]; then
  echo "Pool config not found: ${POOL_CONFIG}" >&2
  exit 1
fi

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

wait_for_port "${REDIS_HOST}" "${REDIS_PORT}" "redis"
wait_for_port "${DAEMON_RPC_HOST}" "${DAEMON_RPC_PORT}" "daemon RPC"
wait_for_port "${WALLET_RPC_HOST}" "${WALLET_RPC_PORT}" "wallet RPC"

ZMQ_ENDPOINT="$(node -e "const c=require(process.env.POOL_CONFIG); if (c.zmq && c.zmq.enabled) { const host=c.zmq.host||'127.0.0.1'; const port=c.zmq.port||39995; console.log(host+':'+port); }")"
if [ -n "${ZMQ_ENDPOINT}" ]; then
  ZMQ_HOST="${ZMQ_ENDPOINT%:*}"
  ZMQ_PORT="${ZMQ_ENDPOINT#*:}"
  wait_for_port "${ZMQ_HOST}" "${ZMQ_PORT}" "ZMQ"
fi

exec node /opt/pool/init.js -config="${POOL_CONFIG}"
