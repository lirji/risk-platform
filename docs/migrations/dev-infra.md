# dev-infra migration record

Migration date: 2026-09-05.

## Sharing decision

| Dependency | Decision | Isolation |
| --- | --- | --- |
| MySQL | Share `dev-infra` MySQL 8.4 | `risk_platform` / `metastore_db` databases and dedicated users |
| Redis | Share `dev-infra` Redis 7 | mandatory `risk:` key prefix and authenticated connection |
| Kafka | Share `dev-infra` Kafka 3.8 | `risk.*` topics and project-prefixed consumer groups |
| MinIO | Share `dev-infra` MinIO | `risk-warehouse` / `risk-models` buckets and scoped user policy |
| Nacos | Share `dev-infra` Nacos 2.4.3 | `risk-platform` namespace |
| Elasticsearch / Kibana | Keep project-owned | no compatible shared service exists in `dev-infra` |
| SpiceDB PostgreSQL | Keep project-owned | third-party lifecycle data must remain isolated |
| Hive Metastore | Keep project-owned | service is project-specific; metadata database is shared-MySQL isolated |

The shared MySQL has `log_bin=ON`, `binlog_format=ROW` and `binlog_row_image=FULL`, matching the
existing Debezium source requirements. The application/Flyway smoke test completed successfully
against MySQL 8.4; the bundled Flyway version emits a forward-version advisory but validation and
migration both succeed.

## Migrated data and evidence

- `risk_platform`: all 17 tables matched the legacy instance by exact per-table `COUNT(*)`, 35 rows total.
- Critical business state includes 2 decisions, 2 cases, 10 audit rows and 4 Outbox rows.
- Existing Outbox/DLT physical topic names were translated to the isolated `risk.*` names.
- Redis: all 15 legacy keys were copied with TTL/type preserved and renamed under `risk:`; no type mismatch was found.
- MinIO: the old volume was inspected and mirrored. It contained no object payload; the two isolated target buckets were created.
- Kafka: the old broker had no persistent volume or running container, so there was no historical log to copy. Required topics were created explicitly because shared Kafka disables auto-creation. The relational Outbox remains the replay authority.
- Nacos: `fraud-gateway.yml` and `risk-admin.yml` were published and read back from the `risk-platform` namespace.
- A real `fraud-gateway` process loaded Nacos config, connected to shared MySQL 8.4, passed Flyway validation, connected to authenticated Redis, and returned `UP` from `/actuator/health`.

The successful backup is under
`.run/dev-infra-migration/20260905-221639/`. Earlier attempted-run backups are also retained.
This directory is ignored by Git.

## Rollback boundary

The migration stops, but does not remove, `risk-mysql` and `risk-redis`. Legacy named volumes,
including all three historical MySQL volumes, the Redis volume and the MinIO volume, are still
present. Do not delete them until the shared setup has completed at least one full development
cycle.

For a rollback, first stop all Risk Platform writers, start the legacy containers, restore the old
connection settings, and compare any writes made after cutover before choosing a source of truth.
Never overwrite either side after dual writes without reconciling the differences.

## Repeatable commands

`scripts/bootstrap-dev-infra.sh` is idempotent and is the daily resource check. The one-time
`scripts/migrate-to-dev-infra.sh` intentionally refuses to overwrite a shared database that already
contains tables. It always creates timestamped MySQL/Redis backups before importing and never
deletes old containers or volumes.
