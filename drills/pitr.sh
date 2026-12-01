#!/usr/bin/env bash
# Drill 2: someone runs DROP TABLE in production.
#
# Writes 1,000 orders, records the database time, drops the table, then
# restores a NEW cluster to the moment before the drop from the base backup
# plus archived WAL, and checks that all 1,000 orders are back.
set -euo pipefail

NS="${NS:-databases}"
CLUSTER="${CLUSTER:-payments-db}"
RESTORE="${CLUSTER}-restore"

primary_of() {
  kubectl -n "$NS" get cluster "$1" -o jsonpath='{.status.currentPrimary}'
}

psql_on() {
  local pod="$1"
  shift
  kubectl -n "$NS" exec -i "$pod" -c postgres -- \
    psql -v ON_ERROR_STOP=1 -U postgres -d payments -At "$@"
}

PRIMARY="$(primary_of "$CLUSTER")"

echo "==> 1. Waiting for a completed base backup"
until kubectl -n "$NS" get backups.postgresql.cnpg.io \
  -o jsonpath="{.items[?(@.spec.cluster.name==\"${CLUSTER}\")].status.phase}" | grep -q completed; do
  sleep 5
done

echo "==> 2. Writing 1,000 orders on ${PRIMARY}"
psql_on "$PRIMARY" -c "CREATE TABLE IF NOT EXISTS orders (id int PRIMARY KEY, amount_cents int NOT NULL);"
psql_on "$PRIMARY" -c "INSERT INTO orders SELECT g, g * 100 FROM generate_series(1, 1000) g ON CONFLICT DO NOTHING;"
sleep 5

# Use the database clock, not the laptop clock, so there is no skew.
TARGET="$(psql_on "$PRIMARY" -c "SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"');")"
echo "    recovery target: ${TARGET}"
sleep 5

echo "==> 3. The incident: DROP TABLE orders"
psql_on "$PRIMARY" -c "DROP TABLE orders;"
# Close the current WAL segment so it is archived to object storage now.
psql_on "$PRIMARY" -c "SELECT pg_switch_wal();" > /dev/null
sleep 15

echo "==> 4. Restoring a new cluster '${RESTORE}' to ${TARGET}"
START="$(date +%s)"
kubectl -n "$NS" delete cluster "$RESTORE" --ignore-not-found --wait=true
sed "s/__TARGET_TIME__/${TARGET}/" k8s/restore-pitr.yaml | kubectl apply -f -
kubectl -n "$NS" wait --for=condition=Ready "cluster/${RESTORE}" --timeout=900s
echo "    restore ready after $(( $(date +%s) - START ))s"

echo "==> 5. Verifying"
COUNT="$(psql_on "$(primary_of "$RESTORE")" -c "SELECT count(*) FROM orders;")"
if [ "$COUNT" = "1000" ]; then
  echo "PASS: all 1000 orders restored"
else
  echo "FAIL: expected 1000 orders, found '${COUNT}'" >&2
  exit 1
fi
echo "Next step in a real incident: compare, then copy the missing rows back"
echo "(pg_dump -t orders from ${RESTORE}) instead of swapping whole clusters."
