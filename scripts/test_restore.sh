#!/usr/bin/env bash
#
# test_restore.sh
#
# Automates restoring the most recent backup into an isolated test
# namespace and validates that the restoration actually worked, not
# just that the restore command exited with status 0. This is meant
# to run on a schedule (weekly, via CI/CD), separate from the actual
# backups themselves.
#
# The single most common, most dangerous backup failure mode isn't
# "backups aren't running", it's "backups are running, but nobody
# has actually tried restoring one in months, and it turns out the
# restore process has been silently broken since a Kubernetes
# version upgrade three months ago." A backup that has never been
# successfully restored is a backup of unverified, unknown value.

set -euo pipefail

NAMESPACE_PREFIX="restore-test"
TEST_NAMESPACE="${NAMESPACE_PREFIX}-$(date +%Y%m%d-%H%M%S)"

echo "Starting automated restore test into namespace: ${TEST_NAMESPACE}"
echo "--------------------------------------------------------------"

# ---------------------------------------------------------------------
# Step 1: find the most recent successful backup. Testing an old
# backup feels productive but doesn't actually validate that the
# CURRENT backup process is working correctly.
# ---------------------------------------------------------------------
latest_backup=$(velero backup get --output json | \
  python3 -c "
import json, sys
backups = json.load(sys.stdin)['items']
completed = [b for b in backups if b['status']['phase'] == 'Completed']
completed.sort(key=lambda b: b['status']['completionTimestamp'], reverse=True)
print(completed[0]['metadata']['name'] if completed else '')
")

if [ -z "$latest_backup" ]; then
  echo "FAILED: no completed backups found to test"
  exit 1
fi

echo "Testing restore of backup: ${latest_backup}"

# ---------------------------------------------------------------------
# Step 2: restore into an isolated namespace, NEVER directly back
# into production. Restoring into the same namespace as the live
# environment during a test would overwrite real, current data with
# the (older) backup snapshot, turning a test into a self-inflicted
# incident.
# ---------------------------------------------------------------------
velero restore create "restore-test-${latest_backup}" \
  --from-backup "$latest_backup" \
  --namespace-mappings production:"${TEST_NAMESPACE}" \
  --wait

# ---------------------------------------------------------------------
# Step 3: validate the restore actually produced a working state,
# not just that Velero reported success. Checking pod readiness is
# the minimum bar -- a restore that completes but leaves every pod
# crash-looping is not a successful restore in any sense that matters.
# ---------------------------------------------------------------------
echo "Validating restored workload health..."
sleep 30  # give pods a moment to start scheduling

total_pods=$(kubectl get pods -n "$TEST_NAMESPACE" --no-headers | wc -l)
ready_pods=$(kubectl get pods -n "$TEST_NAMESPACE" --no-headers | grep -c "Running" || echo "0")

echo "Pods ready: ${ready_pods}/${total_pods}"

if [ "$total_pods" -eq 0 ]; then
  echo "FAILED: restore produced zero pods -- restore did not actually work"
  exit_code=1
elif [ "$ready_pods" -lt "$total_pods" ]; then
  echo "FAILED: not all restored pods reached Running state"
  exit_code=1
else
  echo "PASSED: all ${total_pods} pods restored and running successfully"
  exit_code=0
fi

# ---------------------------------------------------------------------
# Step 4: always clean up the test namespace, regardless of pass or
# fail, so repeated test runs don't accumulate orphaned test
# namespaces and resources consuming cluster capacity indefinitely.
# ---------------------------------------------------------------------
echo "Cleaning up test namespace: ${TEST_NAMESPACE}"
kubectl delete namespace "$TEST_NAMESPACE" --wait=false

echo "--------------------------------------------------------------"
if [ "$exit_code" -eq 0 ]; then
  echo "RESTORE TEST: PASSED"
else
  echo "RESTORE TEST: FAILED -- investigate immediately, this means current backups may not be restorable"
fi

exit "$exit_code"
