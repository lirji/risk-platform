#!/bin/sh
set -eu

nacos_addr="${NACOS_ADDR:-http://infra-nacos243:8848}"
namespace="${NACOS_NAMESPACE:-risk-platform}"
username="${NACOS_USERNAME:-}"
password="${NACOS_PASSWORD:-}"

attempt=0
until curl -fsS "$nacos_addr/nacos/v1/console/health/readiness" >/dev/null; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 60 ]; then
    echo "Nacos did not become ready" >&2
    exit 1
  fi
  sleep 2
done

# 共享 Nacos 必须使用项目 namespace；已存在时接口返回 false，不影响幂等发布。
curl -fsS -X POST "$nacos_addr/nacos/v1/console/namespaces" \
  --data-urlencode "customNamespaceId=$namespace" \
  --data-urlencode "namespaceName=$namespace" \
  --data-urlencode "namespaceDesc=Risk Platform local development" >/dev/null || true

for data_id in risk-admin.yml fraud-gateway.yml; do
  set -- -fsS -X POST "$nacos_addr/nacos/v1/cs/configs" \
    --data-urlencode "dataId=$data_id" \
    --data-urlencode "group=RISK_PLATFORM" \
    --data-urlencode "tenant=$namespace" \
    --data-urlencode "type=yaml" \
    --data-urlencode "content@/config/$data_id"
  if [ -n "$username" ]; then
    set -- "$@" --data-urlencode "username=$username"
  fi
  if [ -n "$password" ]; then
    set -- "$@" --data-urlencode "password=$password"
  fi
  curl "$@"
done

echo "Nacos risk configuration published"
