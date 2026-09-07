#!/usr/bin/env bash
# 初始化离线层 Hive (架构 A): 拉起 MinIO + Hive Metastore, 建 risk_dw 库 + 两张宽表并灌数。
# 存算分离: 元数据进共享 MySQL 独立库，parquet 落共享 MinIO 独立 bucket。
# 用法: ./scripts/setup-hive.sh
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi
: "${RISK_METASTORE_DB_PASSWORD:?set RISK_METASTORE_DB_PASSWORD in .env}"
: "${S3_ACCESS_KEY:?set S3_ACCESS_KEY in .env}"
: "${S3_SECRET_KEY:?set S3_SECRET_KEY in .env}"

echo "[1/5] 备 MySQL 驱动 jar 给 Metastore 容器挂载..."
if [ ! -f libs/mysql-connector-j.jar ]; then
  ./mvnw -q -pl rating-engine dependency:copy-dependencies \
    -DincludeArtifactIds=mysql-connector-j -DoutputDirectory="$PWD/libs"
  cp libs/mysql-connector-j-*.jar libs/mysql-connector-j.jar
fi

echo "[2/5] 确保 dev-infra 资源就绪，并拉起 Hive Metastore..."
./scripts/bootstrap-dev-infra.sh
docker compose --env-file .env --profile hive up -d hive-metastore

echo "[3/5] 等 Metastore(9083) 就绪..."
for i in $(seq 1 60); do
  if nc -z localhost 9083 2>/dev/null; then break; fi
  sleep 2
done
nc -z localhost 9083 2>/dev/null || { echo "Metastore 未就绪, 看日志: docker logs risk-hive-metastore"; exit 1; }

echo "[4/5] 建库并写入本地脱敏 fixture（正式事实表结构 + 评级兼容表）..."
./mvnw -q -pl rating-engine -am compile
ALLOW_FIXTURE_SEED=true ./mvnw -q -pl rating-engine exec:exec -DratingMainClass=com.lrj.risk.rating.HiveSeedJob

echo "[5/5] 完成。可运行离线画像、评级与案件标签模型训练；生产事实入湖使用 RiskFactIngestionJob。"
