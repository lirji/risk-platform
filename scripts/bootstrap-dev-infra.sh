#!/usr/bin/env bash
# 幂等初始化 Risk Platform 在 dev-infra 中的隔离资源，不删除任何数据。
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ENV="${RISK_ENV_FILE:-${REPO_ROOT}/.env}"
DEV_INFRA_DIR="${DEV_INFRA_DIR:-${REPO_ROOT}/../dev-infra}"
DEV_INFRA_ENV="${DEV_INFRA_ENV_FILE:-${DEV_INFRA_DIR}/.env}"

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
require_file() { [[ -f "$1" ]] || die "missing $1"; }
require_value() {
  local name="$1"
  local value="${!name:-}"
  [[ -n "${value}" && "${value}" != replace-* && "${value}" != change-me* ]] ||
    die "set a non-placeholder ${name} in ${PROJECT_ENV}"
}
require_identifier() {
  local name="$1"
  local value="${!name:-}"
  [[ "${value}" =~ ^[A-Za-z0-9_]+$ ]] || die "${name} must contain only letters, numbers, and underscore"
}
require_safe_secret() {
  local name="$1"
  local value="${!name:-}"
  [[ "${value}" =~ ^[A-Za-z0-9._~-]+$ ]] ||
    die "${name} must be URL/SQL-safe: letters, numbers, dot, underscore, tilde, or hyphen"
}

require_file "${PROJECT_ENV}"
require_file "${DEV_INFRA_ENV}"
require_file "${DEV_INFRA_DIR}/bin/dev-infra"
set -a
# shellcheck disable=SC1090
. "${PROJECT_ENV}"
# shellcheck disable=SC1090
. "${DEV_INFRA_ENV}"
set +a

require_value RISK_DB_PASSWORD
require_value RISK_METASTORE_DB_PASSWORD
require_value DEBEZIUM_DB_PASSWORD
require_value DEV_INFRA_REDIS_PASSWORD
require_value S3_SECRET_KEY
require_identifier RISK_DB_USER
require_identifier RISK_METASTORE_DB_USER
require_identifier DEBEZIUM_DB_USER
require_safe_secret RISK_DB_PASSWORD
require_safe_secret RISK_METASTORE_DB_PASSWORD
require_safe_secret DEBEZIUM_DB_PASSWORD
require_safe_secret DEV_INFRA_REDIS_PASSWORD
require_safe_secret S3_SECRET_KEY
[[ "${DEV_INFRA_REDIS_PASSWORD}" == "${REDIS7_PASSWORD}" ]] ||
  die "DEV_INFRA_REDIS_PASSWORD must match REDIS7_PASSWORD in ${DEV_INFRA_ENV}"

printf '[1/5] Starting shared services...\n'
DEV_INFRA_ENV_FILE="${DEV_INFRA_ENV}" "${DEV_INFRA_DIR}/bin/dev-infra" network
DEV_INFRA_ENV_FILE="${DEV_INFRA_ENV}" "${DEV_INFRA_DIR}/bin/dev-infra" up mysql84 redis7 kafka38 minio nacos243
for service in dev-infra-mysql84-1 dev-infra-redis7-1 dev-infra-kafka38-1 dev-infra-minio-1 dev-infra-nacos243-1; do
  for _ in {1..60}; do
    health="$(docker inspect "${service}" --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' 2>/dev/null || true)"
    [[ "${health}" == healthy || "${health}" == running ]] && break
    sleep 2
  done
  [[ "${health:-}" == healthy || "${health:-}" == running ]] || die "${service} did not become ready"
done

printf '[2/5] Creating isolated MySQL databases and users...\n'
docker exec \
  -e RISK_DB_USER="${RISK_DB_USER:-risk_platform}" \
  -e RISK_DB_PASSWORD="${RISK_DB_PASSWORD}" \
  -e METASTORE_USER="${RISK_METASTORE_DB_USER:-risk_metastore}" \
  -e METASTORE_PASSWORD="${RISK_METASTORE_DB_PASSWORD}" \
  -e DEBEZIUM_USER="${DEBEZIUM_DB_USER:-risk_debezium}" \
  -e DEBEZIUM_PASSWORD="${DEBEZIUM_DB_PASSWORD}" \
  dev-infra-mysql84-1 sh -eu -c '
    mysql -uroot -p"$MYSQL_ROOT_PASSWORD" <<SQL
CREATE DATABASE IF NOT EXISTS risk_platform CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE DATABASE IF NOT EXISTS metastore_db CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '\''${RISK_DB_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${RISK_DB_PASSWORD}'\'';
ALTER USER '\''${RISK_DB_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${RISK_DB_PASSWORD}'\'';
GRANT ALL PRIVILEGES ON risk_platform.* TO '\''${RISK_DB_USER}'\''@'\''%'\'';
CREATE USER IF NOT EXISTS '\''${METASTORE_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${METASTORE_PASSWORD}'\'';
ALTER USER '\''${METASTORE_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${METASTORE_PASSWORD}'\'';
GRANT ALL PRIVILEGES ON metastore_db.* TO '\''${METASTORE_USER}'\''@'\''%'\'';
CREATE USER IF NOT EXISTS '\''${DEBEZIUM_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${DEBEZIUM_PASSWORD}'\'';
ALTER USER '\''${DEBEZIUM_USER}'\''@'\''%'\'' IDENTIFIED BY '\''${DEBEZIUM_PASSWORD}'\'';
GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT, LOCK TABLES ON *.* TO '\''${DEBEZIUM_USER}'\''@'\''%'\'';
FLUSH PRIVILEGES;
SQL
  ' >/dev/null

printf '[3/5] Creating prefixed Kafka topics...\n'
topics=(
  risk.transaction.v1 risk.transaction.v1.DLT
  risk.decision.v1 risk.decision.v1.DLT
  risk.signal.v1
  risk.business-transaction.cdc.v1 risk.business-transaction.cdc.v1.DLT
  risk-cdc.schema-history
)
for topic in "${topics[@]}"; do
  docker exec dev-infra-kafka38-1 /opt/kafka/bin/kafka-topics.sh \
    --bootstrap-server localhost:9092 --create --if-not-exists \
    --topic "${topic}" --partitions 3 --replication-factor 1 >/dev/null
done
for topic in risk-connect-configs risk-connect-offsets risk-connect-status; do
  docker exec dev-infra-kafka38-1 /opt/kafka/bin/kafka-topics.sh \
    --bootstrap-server localhost:9092 --create --if-not-exists \
    --topic "${topic}" --partitions 1 --replication-factor 1 \
    --config cleanup.policy=compact >/dev/null
done

printf '[4/5] Creating isolated MinIO user and buckets...\n'
docker run --rm --network dev-infra \
  -e SHARED_MINIO_USER="${MINIO_ROOT_USER}" \
  -e SHARED_MINIO_PASSWORD="${MINIO_ROOT_PASSWORD}" \
  -e RISK_S3_ACCESS_KEY="${S3_ACCESS_KEY:-risk-platform}" \
  -e RISK_S3_SECRET_KEY="${S3_SECRET_KEY}" \
  -v "${REPO_ROOT}/deploy/dev-infra/minio-policy.json:/policy/risk-platform.json:ro" \
  --entrypoint /bin/sh \
  minio/mc@sha256:a7fe349ef4bd8521fb8497f55c6042871b2ae640607cf99d9bede5e9bdf11727 -eu -c '
    mc alias set shared http://infra-minio:9000 "$SHARED_MINIO_USER" "$SHARED_MINIO_PASSWORD" >/dev/null
    mc mb --ignore-existing shared/risk-warehouse shared/risk-models >/dev/null
    mc admin user add shared "$RISK_S3_ACCESS_KEY" "$RISK_S3_SECRET_KEY" >/dev/null
    mc admin policy create shared risk-platform /policy/risk-platform.json >/dev/null 2>&1 || true
    mc admin policy attach shared risk-platform --user "$RISK_S3_ACCESS_KEY" >/dev/null
    mc anonymous set download shared/risk-models >/dev/null
  '

printf '[5/5] Publishing configuration to the project Nacos namespace...\n'
docker run --rm --network dev-infra \
  -e NACOS_ADDR=http://infra-nacos243:8848 \
  -e NACOS_NAMESPACE=risk-platform \
  -v "${REPO_ROOT}/nacos:/config:ro" \
  --entrypoint /bin/sh curlimages/curl:8.10.1 /config/publish.sh >/dev/null

printf 'dev-infra resources are ready.\n'
