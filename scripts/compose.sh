#!/usr/bin/env bash
# Risk Compose 统一入口：保留本地密钥 .env，并让中央注册表最终决定浏览器入口端口。

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
[[ -f "${REPO_ROOT}/.env" ]] || { echo "缺少 ${REPO_ROOT}/.env" >&2; exit 1; }

PLATFORM_PORTS_LOADER="${PLATFORM_PORTS_LOADER:-${REPO_ROOT}/../auth-platform/deploy/load-platform-ports.sh}"
ENV_ARGS=(--env-file "${REPO_ROOT}/.env")
if [[ -r "${PLATFORM_PORTS_LOADER}" ]]; then
  # shellcheck source=/dev/null
  . "${PLATFORM_PORTS_LOADER}"
  ENV_ARGS+=(--env-file "${PLATFORM_PORTS_FILE}")
fi
export RISK_UI_PORT="${RISK_UI_PORT:-15173}"
cd "${REPO_ROOT}"
exec docker compose "${ENV_ARGS[@]}" -f docker-compose.yml "$@"
