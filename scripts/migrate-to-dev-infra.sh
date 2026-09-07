#!/usr/bin/env bash
# 将旧独立 MySQL/Redis/MinIO 数据迁入 dev-infra；旧卷和备份始终保留用于回滚。
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_ENV="${RISK_ENV_FILE:-${REPO_ROOT}/.env}"
DEV_INFRA_DIR="${DEV_INFRA_DIR:-${REPO_ROOT}/../dev-infra}"
DEV_INFRA_ENV="${DEV_INFRA_ENV_FILE:-${DEV_INFRA_DIR}/.env}"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${REPO_ROOT}/.run/dev-infra-migration/${STAMP}"
OLD_MYSQL_CONTAINER="risk-mysql"
OLD_REDIS_CONTAINER="risk-redis"
TEMP_MINIO_CONTAINER="risk-minio-migration"

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
require_file() { [[ -f "$1" ]] || die "missing $1"; }

# 只修改已忽略的本机 .env；不把生成的凭据写入版本库。
upsert_env() {
  local name="$1" value="$2" temp
  temp="$(mktemp)"
  awk -v key="${name}" -v replacement="${name}=${value}" '
    BEGIN { found=0 }
    index($0, key "=") == 1 { print replacement; found=1; next }
    { print }
    END { if (!found) print replacement }
  ' "${PROJECT_ENV}" > "${temp}"
  mv "${temp}" "${PROJECT_ENV}"
}

ensure_secret() {
  local name="$1" current="${!name:-}"
  if [[ -z "${current}" || "${current}" == replace-* || "${current}" == change-me* ]]; then
    current="$(openssl rand -hex 24)"
    upsert_env "${name}" "${current}"
  fi
  printf -v "${name}" '%s' "${current}"
  export "${name}"
}

cleanup() {
  docker rm -f "${TEMP_MINIO_CONTAINER}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

require_file "${PROJECT_ENV}"
require_file "${DEV_INFRA_ENV}"
mkdir -p "${BACKUP_DIR}"
set -a
# shellcheck disable=SC1090
. "${PROJECT_ENV}"
OLD_MINIO_ROOT_USER="${MINIO_ROOT_USER:-}"
OLD_MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD:-}"
# shellcheck disable=SC1090
. "${DEV_INFRA_ENV}"
SHARED_MINIO_ROOT_USER="${MINIO_ROOT_USER:-devinfra}"
SHARED_MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD}"
set +a

ensure_secret RISK_DB_PASSWORD
ensure_secret RISK_METASTORE_DB_PASSWORD
ensure_secret DEBEZIUM_DB_PASSWORD
ensure_secret S3_SECRET_KEY
upsert_env RISK_DB_USER "risk_platform"
upsert_env RISK_METASTORE_DB_USER "risk_metastore"
upsert_env DEBEZIUM_DB_USER "risk_debezium"
upsert_env S3_ACCESS_KEY "risk-platform"
upsert_env DEV_INFRA_REDIS_PASSWORD "${REDIS7_PASSWORD}"
upsert_env MYSQL_USER "risk_platform"
upsert_env MYSQL_PWD "${RISK_DB_PASSWORD}"
upsert_env REDIS_PASSWORD "${REDIS7_PASSWORD}"
upsert_env REDIS_KEY_PREFIX "risk:"
upsert_env MYSQL_HOST "127.0.0.1"
upsert_env MYSQL_PORT "${MYSQL84_HOST_PORT:-43306}"
upsert_env REDIS_HOST "127.0.0.1"
upsert_env REDIS_PORT "${REDIS7_HOST_PORT:-46379}"
upsert_env KAFKA_BOOTSTRAP "127.0.0.1:${KAFKA38_HOST_PORT:-49092}"
upsert_env S3_ENDPOINT "http://127.0.0.1:${MINIO_API_HOST_PORT:-49000}"
upsert_env MODEL_ARTIFACT_PREFIX "http://127.0.0.1:${MINIO_API_HOST_PORT:-49000}/risk-models/"
upsert_env WAREHOUSE_BASE "s3a://risk-warehouse/risk_dw"
upsert_env NACOS_SERVER_ADDR "127.0.0.1:${NACOS243_HTTP_HOST_PORT:-48848}"
upsert_env NACOS_NAMESPACE "risk-platform"
upsert_env RISK_KAFKA_TRANSACTION_TOPIC "risk.transaction.v1"
upsert_env RISK_KAFKA_TRANSACTION_DLT_TOPIC "risk.transaction.v1.DLT"
upsert_env RISK_KAFKA_DECISION_TOPIC "risk.decision.v1"
upsert_env RISK_KAFKA_DECISION_DLT_TOPIC "risk.decision.v1.DLT"
upsert_env RISK_KAFKA_SIGNAL_TOPIC "risk.signal.v1"

# 重新载入刚生成的本机凭据。
set -a
# shellcheck disable=SC1090
. "${PROJECT_ENV}"
set +a

printf '[1/7] Checking legacy containers and creating backups...\n'
docker inspect "${OLD_MYSQL_CONTAINER}" >/dev/null 2>&1 ||
  die "${OLD_MYSQL_CONTAINER} is absent; start it with the legacy Compose definition before migrating"
docker inspect "${OLD_REDIS_CONTAINER}" >/dev/null 2>&1 ||
  die "${OLD_REDIS_CONTAINER} is absent; start it with the legacy Compose definition before migrating"
docker start "${OLD_MYSQL_CONTAINER}" "${OLD_REDIS_CONTAINER}" >/dev/null
for _ in {1..60}; do
  [[ "$(docker inspect "${OLD_MYSQL_CONTAINER}" --format '{{.State.Health.Status}}' 2>/dev/null || true)" == healthy ]] && break
  sleep 2
done
[[ "$(docker inspect "${OLD_MYSQL_CONTAINER}" --format '{{.State.Health.Status}}')" == healthy ]] ||
  die "legacy MySQL did not become healthy"
docker exec "${OLD_MYSQL_CONTAINER}" sh -c \
  'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --routines --triggers --events --databases risk_platform metastore_db' \
  > "${BACKUP_DIR}/mysql.sql"
[[ -s "${BACKUP_DIR}/mysql.sql" ]] || die "MySQL backup is empty"
docker exec "${OLD_REDIS_CONTAINER}" redis-cli SAVE >/dev/null
docker cp "${OLD_REDIS_CONTAINER}:/data/dump.rdb" "${BACKUP_DIR}/redis.rdb" >/dev/null

printf '[2/7] Bootstrapping shared resources...\n'
RISK_ENV_FILE="${PROJECT_ENV}" DEV_INFRA_DIR="${DEV_INFRA_DIR}" DEV_INFRA_ENV_FILE="${DEV_INFRA_ENV}" \
  "${SCRIPT_DIR}/bootstrap-dev-infra.sh"

printf '[3/7] Importing MySQL databases...\n'
target_tables="$(docker exec dev-infra-mysql84-1 sh -c \
  'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -NBe "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema IN (\"risk_platform\",\"metastore_db\")"' 2>/dev/null)"
[[ "${target_tables}" == 0 ]] || die "shared target already has ${target_tables} tables; refusing to overwrite"
docker exec -i dev-infra-mysql84-1 sh -c 'exec mysql -uroot -p"$MYSQL_ROOT_PASSWORD"' \
  < "${BACKUP_DIR}/mysql.sql"
# 已存 Outbox/DLT 需要改成共享 Broker 的项目前缀 Topic，否则重放会落入公共名称。
docker exec dev-infra-mysql84-1 sh -c '
  mysql -uroot -p"$MYSQL_ROOT_PASSWORD" risk_platform -e "
    UPDATE outbox_event SET topic=CASE topic
      WHEN '\''transaction.v1'\'' THEN '\''risk.transaction.v1'\''
      WHEN '\''decision.v1'\'' THEN '\''risk.decision.v1'\'' ELSE topic END;
    UPDATE dead_letter_event SET
      dlt_topic=CASE dlt_topic
        WHEN '\''transaction.v1.DLT'\'' THEN '\''risk.transaction.v1.DLT'\''
        WHEN '\''decision.v1.DLT'\'' THEN '\''risk.decision.v1.DLT'\'' ELSE dlt_topic END,
      original_topic=CASE original_topic
        WHEN '\''transaction.v1'\'' THEN '\''risk.transaction.v1'\''
        WHEN '\''decision.v1'\'' THEN '\''risk.decision.v1'\'' ELSE original_topic END;
  "
' >/dev/null

printf '[4/7] Copying and prefixing Redis keys...\n'
if ! docker inspect "${OLD_REDIS_CONTAINER}" --format '{{json .NetworkSettings.Networks}}' | grep -q 'dev-infra'; then
  docker network connect dev-infra "${OLD_REDIS_CONTAINER}"
fi
redis_count=0
while IFS= read -r key; do
  [[ -n "${key}" ]] || continue
  target_key="${key}"
  [[ "${target_key}" == risk:* ]] || target_key="risk:${target_key}"
  generic_exists="$(docker exec -e REDIS_PASSWORD="${DEV_INFRA_REDIS_PASSWORD}" dev-infra-redis7-1 sh -eu -c '
    redis-cli -a "$REDIS_PASSWORD" --no-auth-warning EXISTS "$1"
  ' sh "${key}")"
  [[ "${generic_exists}" == 0 || "${target_key}" == "${key}" ]] ||
    die "shared Redis already contains unprefixed key ${key}; refusing to overwrite another project"
  docker exec -e TARGET_REDIS_PASSWORD="${DEV_INFRA_REDIS_PASSWORD}" "${OLD_REDIS_CONTAINER}" sh -eu -c '
    redis-cli MIGRATE infra-redis7 6379 "" 0 5000 COPY REPLACE AUTH "$TARGET_REDIS_PASSWORD" KEYS "$1" >/dev/null
  ' sh "${key}"
  if [[ "${target_key}" != "${key}" ]]; then
    docker exec -e REDIS_PASSWORD="${DEV_INFRA_REDIS_PASSWORD}" dev-infra-redis7-1 sh -eu -c '
      redis-cli -a "$REDIS_PASSWORD" --no-auth-warning RENAME "$1" "$2" >/dev/null
    ' sh "${key}" "${target_key}"
  fi
  redis_count=$((redis_count + 1))
done < <(docker exec "${OLD_REDIS_CONTAINER}" redis-cli --scan)

printf '[5/7] Copying MinIO objects into project buckets...\n'
if docker volume inspect risk-platform_minio-data >/dev/null 2>&1; then
  docker run -d --rm --name "${TEMP_MINIO_CONTAINER}" --network dev-infra \
    -e MINIO_ROOT_USER="${OLD_MINIO_ROOT_USER}" -e MINIO_ROOT_PASSWORD="${OLD_MINIO_ROOT_PASSWORD}" \
    -v risk-platform_minio-data:/data \
    minio/minio@sha256:14cea493d9a34af32f524e538b8346cf79f3321eff8e708c1e2960462bd8936e \
    server /data >/dev/null
  for _ in {1..30}; do
    docker logs "${TEMP_MINIO_CONTAINER}" 2>&1 | grep -q 'API:' && break
    sleep 1
  done
  docker run --rm --network dev-infra \
    -e OLD_USER="${OLD_MINIO_ROOT_USER}" -e OLD_PASSWORD="${OLD_MINIO_ROOT_PASSWORD}" \
    -e SHARED_USER="${SHARED_MINIO_ROOT_USER}" -e SHARED_PASSWORD="${SHARED_MINIO_ROOT_PASSWORD}" \
    --entrypoint /bin/sh \
    minio/mc@sha256:a7fe349ef4bd8521fb8497f55c6042871b2ae640607cf99d9bede5e9bdf11727 -eu -c '
      mc alias set old http://risk-minio-migration:9000 "$OLD_USER" "$OLD_PASSWORD" >/dev/null
      mc alias set shared http://infra-minio:9000 "$SHARED_USER" "$SHARED_PASSWORD" >/dev/null
      mc ls old/warehouse >/dev/null 2>&1 && mc mirror --overwrite old/warehouse shared/risk-warehouse >/dev/null || true
      mc ls old/models >/dev/null 2>&1 && mc mirror --overwrite old/models shared/risk-models >/dev/null || true
    '
fi

printf '[6/7] Verifying row and key counts...\n'
docker exec "${OLD_MYSQL_CONTAINER}" sh -c '
  tables=$(mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -NBe "SELECT table_name FROM information_schema.tables WHERE table_schema=\"risk_platform\" ORDER BY table_name" 2>/dev/null)
  for table in $tables; do
    count=$(mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -NBe "SELECT COUNT(*) FROM risk_platform.\`$table\`" 2>/dev/null)
    printf "%s\t%s\n" "$table" "$count"
  done
' > "${BACKUP_DIR}/source-row-counts.tsv"
docker exec dev-infra-mysql84-1 sh -c '
  tables=$(mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -NBe "SELECT table_name FROM information_schema.tables WHERE table_schema=\"risk_platform\" ORDER BY table_name" 2>/dev/null)
  for table in $tables; do
    count=$(mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -NBe "SELECT COUNT(*) FROM risk_platform.\`$table\`" 2>/dev/null)
    printf "%s\t%s\n" "$table" "$count"
  done
' > "${BACKUP_DIR}/target-row-counts.tsv"
diff -u "${BACKUP_DIR}/source-row-counts.tsv" "${BACKUP_DIR}/target-row-counts.tsv" >/dev/null ||
  die "MySQL exact per-table row counts differ; legacy containers were left running"
source_rows="$(awk '{ total += $2 } END { print total + 0 }' "${BACKUP_DIR}/source-row-counts.tsv")"
target_rows="$(awk '{ total += $2 } END { print total + 0 }' "${BACKUP_DIR}/target-row-counts.tsv")"
target_redis_count="$(docker exec -e REDIS_PASSWORD="${DEV_INFRA_REDIS_PASSWORD}" dev-infra-redis7-1 sh -c \
  'redis-cli -a "$REDIS_PASSWORD" --no-auth-warning --scan --pattern "risk:*" | wc -l | tr -d " "')"
[[ "${target_redis_count}" -ge "${redis_count}" ]] || die "Redis verification failed"

printf '[7/7] Stopping legacy containers while preserving containers and volumes...\n'
docker stop "${OLD_MYSQL_CONTAINER}" "${OLD_REDIS_CONTAINER}" >/dev/null

printf 'Migration complete. Backup: %s\n' "${BACKUP_DIR}"
printf 'MySQL exact rows: source=%s target=%s; Redis keys copied=%s target risk keys=%s\n' \
  "${source_rows:-0}" "${target_rows:-0}" "${redis_count}" "${target_redis_count}"
