# Service levels for the database platform

The platform team owns these targets for every database in the catalog.
Product teams own their queries and connection handling.

| SLI | How it is measured | `critical` tier | `standard` tier |
|---|---|---|---|
| Write availability | Share of successful writes from a synthetic probe (`drills/probe.py`) | 99.95% per month (about 22 min of error budget) | 99.9% per month (about 43 min) |
| Failover time (RTO, AZ or instance loss) | Time from primary loss to accepted writes | < 60 s | < 5 min |
| Data loss on failover (RPO) | Acknowledged writes missing after failover | 0 (synchronous replica / Multi-AZ) | 0 on RDS Multi-AZ; standard has no standby, so recovery is a restore |
| Point-in-time restore | Backup + WAL replay to a new instance, verified | Any second in the last 14 days, restore < 30 min for 50 GB | Last 7 days |
| Replication lag | `cnpg_pg_replication_lag` | < 10 s | n/a |
| Backup freshness | Age of last successful base backup | < 26 h | < 26 h |

## Error budget policy

- **Budget left:** normal change pace; engine minor upgrades and parameter
  changes go out in the maintenance window.
- **Budget below 25%:** only reliability fixes and changes that reduce risk.
- **Budget spent:** change freeze on the affected database until a
  postmortem with owners and dates is merged.

## Why these numbers

- Synchronous replication costs a little write latency (one network round
  trip to a replica). For a bank ledger that is the right trade: losing an
  acknowledged payment is worse than a slower commit.
- 26 h for backups gives one missed daily run plus 2 h of slack before
  anyone is paged, so a single flaky run does not wake people up.
