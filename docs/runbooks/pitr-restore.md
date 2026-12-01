# Runbook: bad change in data (DROP, wrong UPDATE) – point-in-time restore

**Trigger:** a team reports deleted or corrupted data, or `PostgresWALArchivingFailing`.
**Rule:** never restore over the live database. Restore next to it, compare,
then copy back only what is missing. The live database may have newer good writes.

## 1. Find the target time

Ask the team for the time of the bad change. Confirm it in the PostgreSQL logs
(`log_min_duration_statement`, DDL in CloudWatch Logs on RDS). Pick a time a
few seconds **before** it, in UTC.

## 2. Check that recovery is possible

```bash
kubectl -n databases get backups.postgresql.cnpg.io            # a completed backup before the target
kubectl -n databases get cluster payments-db -o jsonpath='{.status.conditions}' | jq   # ContinuousArchiving=True
```

On RDS: the target must be inside the backup retention window and before
`LatestRestorableTime`.

## 3. Restore into a new cluster

```bash
sed "s/__TARGET_TIME__/2026-12-01T10:15:00Z/" k8s/restore-pitr.yaml | kubectl apply -f -
kubectl -n databases wait --for=condition=Ready cluster/payments-db-restore --timeout=900s
```

On RDS: `aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier dev-payments-ledger --target-db-instance-identifier dev-payments-ledger-restore --restore-time 2026-12-01T10:15:00Z`
(then attach the same subnet group, security group and parameter group).

## 4. Copy back, verify, clean up

- `pg_dump -t <table>` from the restored cluster, load into the live one
  (or `INSERT ... SELECT` over a temporary foreign server for single rows).
- Verify counts and checksums with the owning team.
- Delete the restore cluster once the team signs off; record the incident.
