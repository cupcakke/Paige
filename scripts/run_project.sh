#!/usr/bin/env bash

# Single-process supervisor for the AgentOS development workflow.
# It keeps Redis and the V API server together so the project needs
# only one workflow and can keep running unattended for long periods.
# Subtask execution runs inside the server process (no external workers).

set -Eeuo pipefail

REDIS_PID=""
API_PID=""
SHUTTING_DOWN=0

log() {
  printf '[project] %s\n' "$*"
}

stop_pid() {
  local pid="${1:-}"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
}

cleanup() {
  SHUTTING_DOWN=1
  log "Shutting down project services"
  stop_pid "$API_PID"
  stop_pid "$REDIS_PID"
}

trap cleanup EXIT INT TERM

start_redis() {
  if redis-cli -h 127.0.0.1 -p 6379 ping >/dev/null 2>&1; then
    log "Redis is already running"
    REDIS_PID=""
    return 0
  fi

  log "Starting Redis"
  redis-server --bind 127.0.0.1 --port 6379 --daemonize no &
  REDIS_PID=$!

  for _ in {1..60}; do
    if redis-cli -h 127.0.0.1 -p 6379 ping >/dev/null 2>&1; then
      log "Redis is ready"
      return 0
    fi
    sleep 1
  done

  log "Redis did not become ready"
  return 1
}

start_api() {
  log "Building V server"
  (cd "$(dirname "$0")/.." && v -o /tmp/agentos_server .)
  log "Starting API"
  (
    cd "$(dirname "$0")/.."
    exec /tmp/agentos_server
  ) &
  API_PID=$!
}

start_redis
start_api

while [[ "$SHUTTING_DOWN" -eq 0 ]]; do
  sleep 5

  if [[ -n "$REDIS_PID" ]] && ! kill -0 "$REDIS_PID" 2>/dev/null; then
    log "Redis stopped; restarting it"
    start_redis
  fi

  if [[ -n "$API_PID" ]] && ! kill -0 "$API_PID" 2>/dev/null; then
    log "API stopped; restarting it"
    start_api
  fi
done
