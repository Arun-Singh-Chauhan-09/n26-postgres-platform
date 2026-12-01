# Runbook: PostgreSQL primary lost / PostgresInstanceDown

**Alert:** `PostgresInstanceDown` (page) or RDS event `failover started`.
**Impact:** writes fail until a replica is promoted; reads from replicas keep working.

## 1. Confirm what is happening (2 min)

```bash
kubectl -n databases get cluster payments-db            # phase, current primary
kubectl -n databases get pods -l cnpg.io/cluster=payments-db -o wide
kubectl -n databases describe cluster payments-db | sed -n '/Status/,$p'
```

On RDS: check the instance's *Events* tab and CloudWatch `DatabaseConnections`.

## 2. Let automation do its job

Failover is automatic (CloudNativePG promotes the most advanced synchronous
replica; RDS Multi-AZ flips DNS to the standby). Do **not** restart pods or
reboot the instance while the promotion is running; that can make it slower.

Expected: new primary in under 60 seconds, applications reconnect through the
`-rw` service (or the RDS endpoint) without config changes.

## 3. If no new primary after 2 minutes

- Are replicas healthy and streaming? `kubectl cnpg status payments-db`
  (needs the `cnpg` kubectl plugin).
- Is replication lag high? A replica far behind cannot be promoted safely
  with synchronous replication; check `PostgresReplicationLagHigh`.
- Node or storage problem? `kubectl describe pod <pod>` for volume attach errors.
- Escalate to the database platform secondary on-call.

## 4. After recovery

- Confirm the old primary rejoined as a replica (3 instances ready).
- Check applications: connection error rate back to baseline.
- Check data: no acknowledged writes lost (Drill 1 proves the design;
  in a real incident compare application idempotency keys if in doubt).
- Write the postmortem: timeline, detection time, failover time, error budget used.
