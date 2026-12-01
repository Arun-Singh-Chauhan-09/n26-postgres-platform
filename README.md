# n26-postgres-platform

**A self-service PostgreSQL platform: product teams request a database with a
pull request, the platform provisions it securely on AWS RDS, and a local
Kubernetes lab proves the high-availability and recovery story with drills.**

> Personal portfolio project by Arun Singh Chauhan, built while applying for the
> Site Reliability Engineer – Data Platform role at N26. It is **not affiliated
> with or endorsed by N26** and contains no N26 code or data.

## Why this exists

A database platform team in a bank has three jobs: make getting a database
easy, make every database safe by default, and make sure it survives failures
without losing money. This repository covers each one:

| The role asks for | Where it is in this repo |
|---|---|
| Seamless database provisioning for product teams | [`catalog/databases.yaml`](catalog/databases.yaml) + policy check + [provisioning pipeline](.github/workflows/provision.yml) |
| Reliable, secure, scalable database infrastructure on AWS | [`terraform/modules/rds-postgres`](terraform/modules/rds-postgres): Multi-AZ, encryption, TLS-only, Secrets Manager passwords, IAM auth, no public access |
| Cloud, networking and CI/CD best practices | Per-database security group with private CIDRs only, GitHub OIDC (no stored AWS keys), [CI](.github/workflows/ci.yml) |
| Observability, SLOs and availability targets | [`docs/slo.md`](docs/slo.md), [Prometheus alerts](monitoring/prometheus-rules.yaml), CloudWatch alarms, write probe |
| On-call and troubleshooting | [Runbooks](docs/runbooks) and two failure drills |
| Nice to have: replication, failover, HA | CloudNativePG 3-instance cluster with synchronous replication, [failover drill](drills/failover.sh) |
| Python | [Catalog policy check](scripts/validate_catalog.py) with tests, [write probe](drills/probe.py) |

## Architecture

```mermaid
flowchart LR
  team["Product team"] -->|"PR: add one entry"| cat["catalog/databases.yaml"]
  cat --> ci["CI: policy check, terraform validate, Checkov"]
  ci -->|"plan as PR comment"| team
  ci -->|"merge + approval (OIDC)"| tf["Terraform apply"]
  tf --> rds[("RDS PostgreSQL<br/>Multi-AZ, encrypted, TLS only")]
  rds --> sm["Secrets Manager<br/>rotated password"]
  rds --> cw["CloudWatch alarms -> SNS"]

  subgraph lab["Local lab on kind: proves HA and recovery"]
    probe["Write probe"] -->|"-rw service"| pg[("CloudNativePG<br/>1 primary + 2 sync replicas")]
    pg -->|"WAL + base backups"| minio["MinIO (S3)"]
    pg -->|"metrics"| prom["Prometheus, Alertmanager, Grafana"]
  end
```

**AWS (production path).** Each catalog entry becomes one RDS PostgreSQL
instance. Teams pick only `tier` and `size`; the platform decides what that
means:

| Tier | Multi-AZ | Backups (PITR window) | Deletion protection |
|---|---|---|---|
| `critical` | yes | 14 days | yes |
| `standard` | no | 7 days | no |

Every database gets, without anyone asking: storage encryption (KMS), TLS
enforced (`rds.force_ssl=1`), no public endpoint, a security group that
allows only the listed private ranges, a master password managed and rotated by
Secrets Manager, IAM database auth, slow-query/connection logging to
CloudWatch Logs, Performance Insights, Enhanced Monitoring, and CPU/storage
alarms.

**Policy before Terraform.** `scripts/validate_catalog.py` rejects a request
before anything is planned: public or `/8`-wide CIDRs, unknown tiers and sizes,
duplicate names, and *confidential data on a non-critical tier*. A team gets a
readable error in its PR instead of a failed apply.

**Local lab (HA proof).** RDS Multi-AZ failover can't be practised on a
laptop, so the lab runs the same ideas on Kubernetes with the CloudNativePG
operator: three instances on three nodes, synchronous replication, continuous
WAL archiving to S3-compatible storage, and Prometheus alerts on the
operator's built-in metrics.

## Repository layout

```
catalog/databases.yaml        the self-service interface
scripts/validate_catalog.py   policy check (+ tests/)
terraform/modules/rds-postgres  secure-by-default RDS PostgreSQL module
terraform/live/dev            catalog -> module, tier/size mapping
k8s/                          lab: CNPG cluster, backups, PITR restore, probe job, MinIO
monitoring/                   kube-prometheus-stack values + PrometheusRules
drills/                       failover.sh, pitr.sh, probe.py
docs/slo.md, docs/runbooks/   SLOs, error budget policy, on-call runbooks
.github/workflows/            ci.yml (checks), provision.yml (plan/apply via OIDC)
```

## Run it

Requirements: Docker, kind, kubectl, helm, Python 3.12.

```bash
make test             # unit tests + catalog policy check
make lab              # kind + Prometheus stack + CloudNativePG + HA database (~5-8 min)
make drill-failover   # Drill 1
make drill-pitr       # Drill 2
make down
```

Grafana: `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80`
(admin / `lab-only-change-me`), then import the CloudNativePG dashboard from
[cloudnative-pg/grafana-dashboards](https://github.com/cloudnative-pg/grafana-dashboards).

AWS: copy `backend.hcl.example` and `dev.tfvars.example` in `terraform/live/dev`,
then `terraform init -backend-config=backend.hcl && terraform plan -var-file=dev.tfvars`.

## Drills: break it on purpose

### Drill 1: the primary crashes during payments traffic

`drills/failover.sh` starts a client that writes every 200 ms through the
read-write service and remembers every write the database confirmed. After a
30-second baseline it force-deletes the primary pod (a crash, not a clean
shutdown), waits for a replica to be promoted, and prints what the
application experienced:

```
write availability    : ...%
longest outage        : ...s
acknowledged writes   : ...
LOST acknowledged     : 0
```

**The break/fix story behind it.** Failover time is only half the question.
With PostgreSQL's default *asynchronous* replication, the primary confirms a
commit before any replica has it. If the primary dies in that gap, the
promoted replica never saw the write: the application told a customer
"payment done" and the record is gone. The probe catches exactly this by
checking every acknowledged id after failover.

The fix is in [`k8s/cluster.yaml`](k8s/cluster.yaml): `minSyncReplicas: 1`.
A commit is now confirmed only after one replica has it, so failover cannot
lose an acknowledged write (RPO = 0). The price is one extra network round
trip per commit, which is the right trade for a ledger. To see the failure
mode yourself, set `minSyncReplicas: 0` and `maxSyncReplicas: 0`, run the
drill a few times under load, and watch the last line. On AWS the same
guarantee comes from RDS Multi-AZ, whose standby is synchronous; that is why
the `critical` tier, and confidential data, require it.

### Drill 2: `DROP TABLE` in production

`drills/pitr.sh` writes 1,000 orders, records the database time, drops the
table, and forces the WAL segment to be archived. Then it restores a **new**
cluster to the second before the drop from the base backup plus WAL, and checks
that all 1,000 orders are back. The runbook explains why you never restore over
the live database: it may already hold newer good writes, so you copy back
only what is missing.

### Drill 3: a risky request never reaches AWS

Change `allowed_cidrs` of any entry to `0.0.0.0/0` (or mark it confidential on
the `standard` tier) and run `make test`. The policy check fails with a
message the requesting team can act on; in a PR, CI blocks the merge before
Terraform plans anything.

## Status and honest limits

- **AWS:** code only. Terraform is checked in CI (`fmt`, `validate`, Checkov),
  but this has not been applied to a live AWS account. `provision.yml`
  stays inactive until the AWS repository variables are set.
- **Lab:** scripted for kind; drill output depends on your machine.
- **Checkov** runs in report-only mode. Known findings I would handle in a real
  setup: a customer-managed KMS key by default instead of AWS-managed keys, and
  RDS Proxy or PgBouncer in front of busy databases.
- **Not covered yet:** connection pooling, major version upgrades
  (blue/green deployments), read replicas, and sharding.
- MinIO and the CloudNativePG versions are for the lab; production would use S3
  with a bucket policy, versioning, and object lock for backups.
