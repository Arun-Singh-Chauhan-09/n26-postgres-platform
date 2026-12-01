#!/usr/bin/env bash
# Drill 1: the primary dies while an application is writing.
#
# Starts the write probe, waits for a clean baseline, then force-deletes the
# primary pod (a hard crash, no graceful shutdown). Reports how long it took
# to promote a replica and what the application saw: write downtime and
# whether any acknowledged write was lost.
set -euo pipefail

NS="${NS:-databases}"
CLUSTER="${CLUSTER:-payments-db}"
BASELINE_SECONDS="${BASELINE_SECONDS:-30}"

primary() {
  kubectl -n "$NS" get cluster "$CLUSTER" -o jsonpath='{.status.currentPrimary}'
}

echo "==> Deploying write probe"
kubectl -n "$NS" create configmap write-probe --from-file=probe.py=drills/probe.py \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" delete job write-probe --ignore-not-found --wait=true
kubectl apply -f k8s/probe-job.yaml
kubectl -n "$NS" wait --for=condition=Ready pod -l job-name=write-probe --timeout=180s

echo "==> Baseline: letting the probe write for ${BASELINE_SECONDS}s"
sleep "$BASELINE_SECONDS"

OLD_PRIMARY="$(primary)"
echo "==> Killing primary ${OLD_PRIMARY} (force delete, no graceful shutdown)"
START="$(date +%s)"
kubectl -n "$NS" delete pod "$OLD_PRIMARY" --grace-period=0 --force

NEW_PRIMARY="$OLD_PRIMARY"
until [ -n "$NEW_PRIMARY" ] && [ "$NEW_PRIMARY" != "$OLD_PRIMARY" ]; do
  sleep 1
  NEW_PRIMARY="$(primary || true)"
  if [ $(( $(date +%s) - START )) -gt 300 ]; then
    echo "FAIL: no new primary after 300s" >&2
    exit 1
  fi
done
echo "==> New primary ${NEW_PRIMARY} promoted after $(( $(date +%s) - START ))s"

echo "==> Waiting for the probe to finish"
for _ in $(seq 1 60); do
  DONE="$(kubectl -n "$NS" get job write-probe -o jsonpath='{.status.succeeded}{.status.failed}')"
  [ -n "$DONE" ] && break
  sleep 5
done

kubectl -n "$NS" logs job/write-probe | grep -vi "pip" | tail -n 25
kubectl -n "$NS" get cluster "$CLUSTER"
