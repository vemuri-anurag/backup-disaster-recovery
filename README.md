# Backup & Disaster Recovery: Velero with Automated Restore Testing

A Velero backup configuration for Kubernetes, paired with an automated restore test script that runs on a schedule, because a backup strategy without regular restore testing is, in practice, just a hope.

## The core principle this project is built around

Backups failing silently is one of the most common and most dangerous categories of infrastructure failure, precisely because nothing visibly breaks when it happens. Backups can run successfully, report success, accumulate for months, and still turn out to be unrestorable when actually needed, due to a schema change, a Kubernetes version upgrade that altered some resource format, or a subtle configuration drift nobody noticed. The only way to actually know backups work is to regularly, automatically prove it by restoring them, not by trusting that a green checkmark on the backup job means the data is genuinely recoverable.

## Backup configuration ([`velero-config/`](./velero-config))

- **`backup-schedules.yaml`** — two schedules with different retention windows: daily backups (30-day retention) for protecting against losing recent work, and weekly backups (90-day retention) for catching problems discovered well after the fact, like a slow data corruption issue that isn't noticed for weeks. Both include `snapshotVolumes: true`, since backing up Kubernetes object definitions without also snapshotting the actual data in persistent volumes isn't a real backup for any stateful workload.
- **`backup-storage-location.yaml`** — stores backup data in a **different AWS region** from production. This is a deliberate, important choice: a region-wide AWS event affecting the primary production region should not also take out the backups meant to recover from exactly that kind of event.

## The actual point of this project: automated restore testing ([`scripts/test_restore.sh`](./scripts/test_restore.sh))

This script:

1. Finds the most recently completed backup (testing an old backup doesn't validate that the *current* backup process works)
2. Restores it into a clearly-named, isolated test namespace, **never back into production** (restoring a test directly into the live namespace would overwrite real current data with the older backup snapshot, turning a test into a self-inflicted incident)
3. Validates that the restore actually produced healthy, running pods, not just that the `velero restore` command exited successfully, since a restore that "completes" but leaves every pod crash-looping isn't meaningfully successful
4. Cleans up the test namespace afterward regardless of pass or fail, so repeated runs don't leave orphaned test resources accumulating on the cluster

This is meant to run on a schedule (weekly, via the CI/CD pipeline pattern from my [cicd-github-actions-pipeline](https://github.com/vemuri-anurag/cicd-github-actions-pipeline) project), with failures treated as a genuine, paged alert, completely separate from any actual disaster, because finding out a restore is broken on a quiet Tuesday is infinitely better than finding out during a real incident.

## How this connects to my other DR work

This project is the data-recovery half of a complete disaster recovery story; the [dr-multi-region-failover](https://github.com/vemuri-anurag/dr-multi-region-failover) project in my profile covers the infrastructure-failover half (routing traffic to a healthy region). Its DR readiness validation script explicitly checks "has a restore test run recently," which is exactly the script in this repository, tying the two projects together as one coherent DR strategy rather than two unrelated pieces.

## What this doesn't cover (by design)

This focuses on Kubernetes-native backup/restore via Velero specifically. It doesn't cover database-level backup strategies (RDS automated snapshots, point-in-time recovery configuration), which are a separate, complementary concern typically handled through the database service's own native backup tooling rather than through Velero.
