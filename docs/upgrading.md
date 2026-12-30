# Upgrading Currents On-Prem

This guide covers upgrading your Currents on-prem deployment to a new version.

## Before You Begin

1. Check the [CHANGELOG](https://github.com/currents-dev/docker/blob/main/on-prem/CHANGELOG.md) for the version you're upgrading to
2. Review any breaking changes or required configuration updates
3. Back up your data (see [Backup and Restore](./backup-restore.md))

Each release is a tag, `on-prem/<version>`. Upgrade by checking out the tag of the version you're upgrading to, not by pulling `main`: `main` can hold compose file changes for images that are not released yet. List the releases with `git tag -l 'on-prem/*' --sort=-v:refname`.

## Upgrade Types

Every update ends with `docker compose up -d`. Then check that the scheduler logged `Startup tasks complete`, as in [Database migration issues](#database-migration-issues): if a migration failed, the services keep running but the remaining migrations wait for a scheduler restart.

### Image-Only Updates

When a new version only includes updated container images (no compose or config changes):

```bash
cd on-prem

# Update the image tag in your .env file
# Change DC_CURRENTS_IMAGE_TAG to the new version (e.g., 2026-01-26-001)

# Pull the new images
docker compose pull

# Restart with new images
docker compose up -d
```

> **Note:** The `DC_CURRENTS_IMAGE_TAG` in your `.env` file controls which version of Currents images are pulled. You must update this value to pull a new version. Run `./scripts/check-env.sh` to see if your tag differs from the current release.

### Updates with Compose File Changes

When the CHANGELOG indicates compose file changes:

```bash
cd on-prem

# Check out the release you're upgrading to
git fetch --tags
git checkout on-prem/<version>

# Update DC_CURRENTS_IMAGE_TAG in your .env file to the new version
# Check VERSION file for the current release version: cat VERSION

# Regenerate your compose file (if using custom profile)
./scripts/generate-compose.sh <your-profile>

# Or if using a pre-generated profile, checking out the tag updated it

# Pull the new images while the running version keeps serving
docker compose pull

# Replace the containers
docker compose up -d
```

Don't stop the services before `docker compose pull`. After `docker compose down`, nothing runs while the images download, which took over 2 minutes in testing. Test reporters retry a failed request for about 50 seconds and then give up, so CI runs recording through a longer outage lose their results while their CI jobs still pass. With the images pulled first, `docker compose up -d` replaces the containers in about 15 seconds, and the reporters retry through it.

### Updates with New Environment Variables

When the CHANGELOG indicates new environment variables:

```bash
cd on-prem

# Check out the release you're upgrading to
git fetch --tags
git checkout on-prem/<version>

# Check for missing variables and version discrepancies
./scripts/check-env.sh

# Add any missing variables to your .env file
# The script will show which variables are missing

# Update DC_CURRENTS_IMAGE_TAG in your .env file to the new version
# Check VERSION file for the current release version: cat VERSION

# Pull new images and restart
docker compose pull
docker compose up -d
```

## Credential Encryption Key

Set `CREDENTIALS_ENCRYPTION_KEYS` before your next upgrade. Without it, integration credentials (Slack and Teams webhook URLs, webhook headers, and GitHub, Bitbucket, GitLab and Jira tokens) are stored in MongoDB as plain text, and the on-prem release after this one does not start without a key. `setup.sh` generates one for a new install, but an install created before this release has none; `./scripts/check-env.sh` warns when it is missing.

Add the key to `.env` before `docker compose up -d` of the upgrade:

```bash
echo "CREDENTIALS_ENCRYPTION_KEYS=k1:$(openssl rand -base64 32)" >> .env
```

If you have already upgraded, add it and run `docker compose up -d` again on the same version.

- Credentials are encrypted when they are saved. Credentials saved before the key was set keep working, and the scheduler encrypts them a day after it first starts with the key.
- **Back the key up apart from the database** (see [Backup and Restore](./backup-restore.md#credential-encryption-key)). If you lose it, every integration has to be reconnected.
- **Never remove a key from the list while values encrypted with it are stored.** To rotate, put the new key first and keep the old one after it. See [Credential Encryption Key](./configuration.md#credential-encryption-key).

## Index Builds Before an Upgrade

A release that declares a new index builds it the first time the new scheduler starts, as part of its startup tasks. On a large `instances` collection that has taken about an hour, and the services are up but incomplete the whole time: `docker compose up -d` returns immediately, while the API answers against a database that is still building.

Between `docker compose pull` and `docker compose up -d` the new images are on disk and the old containers are still running. That is the window to find out what the build will cost:

```bash
docker compose run --rm scheduler \
  node /app/packages/mongo/dist/scripts/migrate.js index-plan --gate
```

This only reads. It runs the image you are upgrading **to** — `docker compose run` uses the `DC_CURRENTS_IMAGE_TAG` already set in your `.env`, which is the new version by this point in the upgrade.

- **Exit 0** — nothing pending, or the estimate is under ten minutes. Carry on with `docker compose up -d`.
- **Exit 2** — the estimated build is over ten minutes. The output names the collections, their sizes and the indexes:

```
Index build estimated at 64 minutes, which is over the limit of 10 minutes.

  instances: 109.0 GB, about 62 minutes (createdAt_1)

Estimated at 30.0 MB/s, the built-in default — this deployment has recorded no index builds of its own, so the real build may be several times faster.
```

- **Any other exit code** — the check itself failed. That is a different problem from a slow build; read the error before deciding.

That rate line matters. Until a build has been recorded the estimate uses a deliberately slow rate, so a first upgrade can report an hour for something that really takes a few minutes. Once one build has been recorded the estimate uses this deployment's own measured rate and the figure is worth trusting.

Pass `--gate-seconds <n>` to use a limit other than 600.

### Building the Indexes First

If the estimate is more downtime than you want, build the indexes before the upgrade, while the old containers keep serving:

```bash
docker compose run --rm scheduler \
  node /app/packages/mongo/dist/scripts/migrate.js sync-indexes
```

Same image, same database. Index sync only adds indexes, so the running version gets indexes it does not use yet and is otherwise unaffected. Index builds read whole collections, so pick a quiet window — nothing is down, but the database is busy.

When it finishes, run `docker compose up -d` as usual. The new scheduler finds the indexes already there and its startup tasks complete immediately.

## Version Checking

Check your current version:

```bash
# View the VERSION file
cat on-prem/VERSION

# Or check the header in your compose file
head -5 on-prem/docker-compose.yml
```

Check running container versions:

```bash
docker compose ps --format "table {{.Name}}\t{{.Image}}"
```

## Upgrading from 2026-11-10 to 2026-12-16

This release changes the Compose files, so upgrade as in [Updates with Compose File Changes](#updates-with-compose-file-changes). Before `docker compose up -d`:

1. Set `CREDENTIALS_ENCRYPTION_KEYS`, as in [Credential Encryption Key](#credential-encryption-key).
2. Run the check in [Index Builds Before an Upgrade](#index-builds-before-an-upgrade). If it names `runs_circle_workspace`, build it first, as that section says.
3. If `.env` sets `V1_RATE_LIMIT_ENFORCED=true`, or you rely on the attachment, share link, context link or affected specs limits of `2026-11-10-003`, read [/v1 Rate Limits](./configuration.md#v1-rate-limits): by default this release only logs requests over its limits, and `V1_RATE_LIMIT_MODE=enforce` replaces `V1_RATE_LIMIT_ENFORCED`.

After `docker compose up -d`, [check the scheduler's startup](#check-the-schedulers-startup), and decide within 24 hours whether to keep `2026-12-16`: see [Rollback](#rollback).

Upgrade from `2026-11-10-003`. An older install upgrades to it first: this release's migrations need the key hashes `2026-11-10-003` stores.

### What the scheduler builds and runs

At start, the scheduler builds the new MongoDB indexes, then runs the migrations marked "At start". Only `runs_circle_workspace` reads a large collection: it holds only CircleCI runs, but building it reads every document in `runs`, which took about 45 minutes on 11 million runs. Until it exists, CircleCI re-runs aren't linked to the workflow they repeat, and the migrations wait. The other indexes are on collections that are new or small; `migrate.js index-plan` lists them all.

| Migration | When | What it does |
|---|---|---|
| `20261111-backfill-invite-token-hashes` | At start | Stores a hash of each invite token |
| `20261111-backfill-jira-link-token-hashes` | At start | Stores a hash of each Jira link token. Only an install that connected Jira has them |
| `20261116-replace-oidc-trust-policy-unique-index` | At start | Replaces the unique index on OIDC trust policies |
| `20261118-revoke-assistant-api-keys` | At start | Revokes the API keys of the assistant in Currents' hosted dashboard, and turns that assistant off. On-prem installs never had it, so nothing changes on them |
| `20261120-backfill-api-key-hashes-again` | At start | Stores the hash of an organization API key created without one |
| `20261120-unset-scim-plaintext-secrets` | At start | Removes the SCIM secret's plain text where its hash is stored |
| `20261123-backfill-record-key-hashes-again` | At start | Stores the hash of a record key created without one |
| `20261208-archive-deleted-org-sticky-orgs` | At start | Archives the SSO settings of deleted organizations and deletes their domain verifications |
| `20261209-add-slack-destination-id-index` | At start | Builds the `slackProjectSettings` index for Slack delivery errors, if it's missing |
| `20261118-hash-invite-tokens` | A day later | Replaces each invite token with its hash |
| `20261123-move-record-key-hashes-into-record-key` | A day later | Replaces each record key with its hash |
| `20261124-move-api-key-hashes-to-key` | A day later | Replaces each organization API key with its hash |
| `20261125-hash-jira-link-tokens` | A day later | Replaces each Jira link token with its hash |
| `20261125-unset-notification-hook-credentials` | A day later | Removes the hook credentials copied into delivered notifications |
| `20261126-move-api-key-hashes-to-key-again` | A day later | Replaces each API key created during the upgrade with its hash |
| `20261126-unset-jira-web-trigger-urls` | A day later | Removes the stored Jira web trigger URLs |
| `20261209-backfill-action-history-to-audit-logs` | A day later | Copies the history of each Action into the audit log |
| `20261209-encrypt-stored-credentials` | A day after the first start with a key | Encrypts the credentials stored as plain text |

Of the migrations a day later, `20261125-unset-notification-hook-credentials` takes the longest, because it reads every document in `notifications`: about 80 seconds for 5 million notifications on a test install, and longer on slower disks. The others took a few seconds at most.

In ClickHouse, `097` creates `test_attempt_steps`, `098` and `103` add columns to `run_metric_v2`, and `102` creates `accessibility_results`. `099` to `101` are recorded as `skipped`.

### Check the scheduler's startup

The scheduler runs its startup tasks once: the new indexes, the migrations marked "At start", the ClickHouse migrations, and the schedule of the later ones. If MongoDB or ClickHouse can't be reached while it runs them, it logs the error and keeps running without the rest, and nothing runs them until the scheduler restarts. After the upgrade, look for its startup lines. Docker keeps the log of the container's earlier starts, so read the lines after the last `Running startup tasks...`:

```bash
docker compose logs scheduler \
  | grep -E 'Running startup tasks|lock held by another runner|Startup tasks complete' | tail -3
```

The tasks finished when `Startup tasks complete` follows the last `Running startup tasks...` with no `lock held by another runner` between them. Otherwise, look at the rest of the log:

- **No error:** the tasks are still running. Index builds and migrations can take several minutes, so wait and check again.
- **An error, such as `ECONNREFUSED`:** fix the cause, wait 10 minutes for the migration lock to expire, then run `docker compose restart scheduler`.
- **`migrations: lock held by another runner, skipping this run`:** the scheduler skipped the MongoDB index builds and migrations, even if it also logged `Startup tasks complete`. A scheduler restarted while the tasks ran leaves the lock held. Wait 10 minutes and restart it again.

Then check the migrations with `migrate.js status`, as in [Migrations a day after the upgrade](#migrations-a-day-after-the-upgrade).

### Migrations a day after the upgrade

The migrations marked "A day later" replace or remove values that `2026-11-10-003` reads, so the scheduler runs them 24 hours after it first starts on `2026-12-16`. The credential encryption counts from its first start with `CREDENTIALS_ENCRYPTION_KEYS` set. Until then, `migrate.js status` lists them as `scheduled`, each with the time it is due. Without `CREDENTIALS_ENCRYPTION_KEYS`, `20261209-encrypt-stored-credentials` is listed under `pending` with `canRun: false` instead:

```bash
docker compose run --rm scheduler \
  node /app/packages/mongo/dist/scripts/migrate.js status
```

Organization API keys, record keys and invite links work before and after. A migration still `scheduled` with a `lastError` failed: the scheduler log names the error, and the scheduler tries it again every 10 minutes.

Compose replaces every container at once, so the wait only keeps a rollback to `2026-11-10-003` possible for the keys and invite links created before the upgrade: once they've run, rolling back leaves every organization API key, record key and invite link refused. See [Rollback](#rollback) for what a rollback breaks before then. To run them now:

```bash
docker compose run --rm scheduler \
  node /app/packages/mongo/dist/scripts/migrate.js up
```

## Upgrading from 2026-10-14 to 2026-11-10

This release changes the Compose files, so upgrade as in [Updates with Compose File Changes](#updates-with-compose-file-changes). If you use AI explanations or chat, turn on the new `ai-queue-worker` service in the same upgrade: see [AI explanations and chat](#ai-explanations-and-chat).

If you set `API_SECRET` by hand, check it before upgrading: the API refuses to start unless it has at least 32 characters. Set it with `openssl rand -hex 32` if it's shorter. `./scripts/check-env.sh` reports a short value.

`2026-11-10` builds six MongoDB indexes and runs five migrations when the scheduler starts. None of the indexes is on `instances`, `runs` or `testRecord`, and the migrations read only keys and secrets, so there is nothing to build ahead of the upgrade. On a test install with 3.1 million `instances` (41 GB), 310,000 runs and 124,000 orchestration sessions, the scheduler logged `Startup tasks complete` 18 seconds after `docker compose up -d`.

Run the check in [Index Builds Before an Upgrade](#index-builds-before-an-upgrade) before `docker compose up -d`. On the test install it exited `0` with an estimate of 25 seconds, and the builds took 1 second.

Of this release's indexes, only the one on `orchestrationSession` grows with your history, and only if you use orchestration. At the check's default rate the collection would need about 18 GB to pass the 10-minute limit. If the check exits `2` and names `orchestrationSession`, build it first as in [Building the Indexes First](#building-the-indexes-first).

### What the scheduler builds and runs

| Index | Collection |
|---|---|
| `orchestrationSession` `{ runId: 1 }` | Grows with orchestrated runs. 0.79 GB took about 1 second in testing. |
| `oauthRefreshToken` `{ rotationReplayExpiresAt: 1 }` | Small: refresh tokens of MCP clients. |
| `orgStorageDaily` `{ date: 1, orgId: 1, bytes: 1 }` | Empty on-prem. |
| `scimPendingUsers` `{ orgId: 1, email: 1 }` (unique) | Written only by SCIM provisioning. |
| `customerRequests`, two indexes | Empty on-prem. |

| Migration | What it does | Time in testing |
|---|---|---|
| `20261028-drop-superseded-instances-indexes` | Drops two `instances` indexes that newer ones replace, once the replacements exist. `2026-10-14` already dropped them, so it finds nothing. | 3 ms |
| `20261103-redact-audit-log-secrets` | Masks credentials in stored audit log records. On-prem doesn't store audit records in MongoDB, so it usually finds none. | 553 ms for 10,000 records |
| `20261109-backfill-api-key-hashes` | Stores a hash and the last 4 characters of each organization API key. | 202 ms for 3,000 keys |
| `20261110-backfill-record-key-hashes` | Stores a hash and the last 4 characters of each record key. | 25 ms for 400 keys |
| `20261110-backfill-scim-secret-hashes` | Stores a hash and the last 4 characters of the SCIM secret. | 2 ms |

The two key migrations leave a key without a hash when another document holds the same value, and log a warning with the documents' ids:

- `left N organization API key(s) in M group(s) without a hash`: API keys that share a value already fail to authenticate. Delete the extra copies.
- `left N record key(s) without a hash`: a record key shared by two organizations. Have all but one of them rotate their record key; deleting a copy breaks that organization's CI.

Still on `2026-07-26`? The scheduler also builds the `2026-10-14` indexes on `instances`, `runs` and `testRecord`: estimate and build them first as in [Upgrading from 2026-07-26 to 2026-10-14](#upgrading-from-2026-07-26-to-2026-10-14). `2026-11-10` builds the replacement `instances` indexes before it drops the old ones, so reading a run's spec files keeps an index throughout.

### AI explanations and chat

`webhooks` doesn't run AI tasks in `2026-11-10`. The new `ai-queue-worker` service runs them, and it is in the `ai` Compose profile, which is off by default. If you set `AI_QUEUE_WORKER_ENABLED=true` to use AI, AI stops at this upgrade until you turn the worker on. Before `docker compose up -d`, add to `.env`:

```bash
COMPOSE_PROFILES=ai
```

- Keep `AI_QUEUE_WORKER_ENABLED=true` and your `LLM_*` settings. The worker reads them from the same `.env`.
- With TLS, set `COMPOSE_PROFILES=tls,ai` and run `docker compose up -d` without `--profile tls`. A `--profile` flag replaces `COMPOSE_PROFILES`, so `--profile tls` starts Traefik but not the worker.
- Pull or mirror the `ai-queue-worker` image with the others, and add its repository to your ECR policy. See [Container Image Access](./container-images.md).

The settings are in [AI Explanations and Chat](./configuration.md#ai-explanations-and-chat-optional). If you don't use AI, nothing changes.

## Upgrading from 2026-07-26 to 2026-10-14

Upgrade to `2026-10-14-002` or later. On `2026-10-14-001`, users who signed in before the upgrade can't sign in again: SAML SSO returns them to the sign-in page with `account_not_linked`, and the root admin's password sign-in answers `INVALID_EMAIL_OR_PASSWORD`. `2026-10-14-002` signs them in with no change to the database.

`2026-10-14` adds MongoDB indexes to collections that grow with your history: `instances`, `runs` and `testRecord`. The scheduler builds any that are missing when it starts, before it runs the migrations:

- **On `instances`, it first drops the two indexes `2026-07-26` uses to read a run's spec files**, then builds their replacements. Until the first build finishes, reading a run's spec files has no index.
- **Each build reads the whole collection**, and loads MongoDB while it runs.

On a large database the builds can take hours and keep MongoDB's CPU busy, so build the indexes yourself before you upgrade, in a maintenance window, as below.

### Estimate the upgrade time

Open `mongosh` on the bundled MongoDB, with the credentials the `mongodb` container already has:

```bash
cd on-prem
docker compose exec mongodb sh -c \
  'mongosh -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin currents'
```

Replace `currents` if you changed `MONGODB_DATABASE`. With your own MongoDB, connect `mongosh` with the `MONGODB_URI` from your `.env`. Then run:

```js
const gb = (c) => db.getCollection(c).stats().size / 1e9;
const runs = db.runs.estimatedDocumentCount();
const indexGB = 2 * gb('instances') + gb('runs') + gb('testRecord') + gb('instanceStats');
print(`runs: ${runs}`);
print(`data the index builds read: ${indexGB.toFixed(1)} GB`);
print(`index builds: ${Math.ceil(indexGB / 60)} to ${Math.ceil(indexGB * 0.6)} minutes`);
print(`migrations: about ${Math.ceil(runs / 100000)} minutes`);
```

How the numbers are worked out:

- **Index builds** take time in proportion to the data they read. Each build reads its whole collection, and `instances` is read twice. The range is:
  - **Low end, about 1 second per GB:** measured on a Compose install with 100,000 runs, 500,000 `instances` (6.6 GB) and 600,000 `testRecord` documents (5.9 GB), on a fast local disk with nothing else running. All the builds took 13 seconds.
  - **High end, about 0.6 minutes per GB:** measured on a large production database, with the API reading while the indexes built.

  Use the high end to plan unless your MongoDB has fast disks, enough memory to hold the data, and no other load during the window.
- **Migrations** took about a minute per 100,000 runs in testing: about 30 seconds for the run status backfill, 10 to 25 seconds for the ClickHouse run backfill, and 10 seconds to create the ClickHouse tables.

If the index builds come to more than a few minutes, build the indexes before you upgrade.

### Build the indexes before you upgrade

With the indexes already built, the upgrade only drops the two old `instances` indexes, and run reads keep an index throughout. `2026-07-26` runs normally while they build: they are extra indexes it doesn't use.

1. Start at the beginning of the upgrade window, and allow the time the estimate gives.
2. In the same `mongosh` session, run:

   ```js
   db.runCommand({
     createIndexes: 'instances',
     indexes: [{ key: { runId: 1, createdAt: 1, _id: -1 }, name: 'runId_1_createdAt_1__id_-1' }],
   });
   db.runCommand({
     createIndexes: 'instances',
     indexes: [{ key: { createdAt: 1 }, name: 'createdAt_1' }],
   });
   const prRuns = { 'meta.pr.id': { $type: 'string' }, deletedAt: null };
   db.runCommand({
     createIndexes: 'runs',
     indexes: [
       { key: { orgId: 1, projectId: 1, status: 1, _id: -1 }, name: 'runs_status_recent_by_project' },
       { key: { orgId: 1, projectId: 1, _id: -1, 'meta.pr.id': 1 }, name: 'runs_pr_list_recent_by_project', partialFilterExpression: prRuns },
       {
         key: { orgId: 1, projectId: 1, _id: -1, 'meta.pr.id': 1, status: 1, completionState: 1, 'meta.pr.title': 1, 'meta.pr.source': 1 },
         name: 'runs_pr_list_search_recent_by_project',
         partialFilterExpression: prRuns,
       },
       { key: { orgId: 1, projectId: 1, 'meta.pr.source': 1, _id: -1 }, name: 'runs_pr_source_recent_by_project', partialFilterExpression: prRuns },
     ],
   });
   db.runCommand({
     createIndexes: 'testRecord',
     indexes: [
       { key: { runId: 1 }, name: 'runId_1' },
       { key: { recordId: 1, _t: 1 }, name: 'recordId_1__t_1' },
     ],
   });
   db.runCommand({
     createIndexes: 'instanceStats',
     indexes: [{ key: { 'props.projectId': 1, 'props.spec': 1, date: -1 }, name: 'props.projectId_1_props.spec_1_date_-1' }],
   });
   ```

   Each command returns when its build is done, with `ok: 1`. To follow a build in progress from a second session, run `db.currentOp({ 'command.createIndexes': { $exists: true } })`.
3. Upgrade straight after the last build. `2026-10-14` has both compose file changes and new environment variables, so:

   ```bash
   cd on-prem
   git fetch --tags
   git checkout on-prem/<version>

   # Lists the variables your .env is missing. Add them: the CHANGELOG's
   # 2026-10-14-001 New Environment Variables says what each one does
   ./scripts/check-env.sh

   # Set DC_CURRENTS_IMAGE_TAG in your .env to the version in the VERSION file
   cat VERSION

   # Only if setup built a custom configuration; the full, database and cache
   # files are updated by the checkout. Pass the services in your compose file's
   # name as separate words: for docker-compose.redis-mongodb.yml, run
   # ./scripts/generate-compose.sh redis mongodb
   ./scripts/generate-compose.sh <services>

   docker compose pull
   docker compose up -d
   ```

   Without the new variables, context sharing and logo editing are off, session file uploads answer `503`, and remote MCP sign-in stays off. Without the regenerated compose file, the services don't receive them.

**Don't restart the `2026-07-26` scheduler between the builds and the upgrade.** When it starts, it drops the two `instances` indexes above and rebuilds its own, so run reads lose their index again. Before upgrading, check that `db.instances.getIndexes()` lists `runId_1_createdAt_1__id_-1` and `createdAt_1`; if it doesn't, run the two `instances` commands again.

The scheduler builds the remaining new indexes itself, on `usage`, `runTimeouts`, `apiKeys`, `notifications` and `user`. Those collections stay small, and their builds take seconds.

### While the scheduler starts

The dashboard, API and run recording keep running while the scheduler builds indexes and migrates, but more slowly. Until the migrations finish, filtering runs by status can leave out runs recorded before the upgrade. Wait for `Startup tasks complete` in its log, as in [Database migration issues](#database-migration-issues).

If you use SAML SSO, also update your IdP: the ACS URL moves, and the assertion must be signed. See the `2026-10-14-001` entry in the [CHANGELOG](https://github.com/currents-dev/docker/blob/main/on-prem/CHANGELOG.md) and [Enable SAML SSO](./sso-saml.md).

## Rollback

If you need to rollback to a previous version:

```bash
cd on-prem

# Stop services
docker compose down

# Check out the previous release
git checkout on-prem/<previous-version>

# Regenerate compose file if needed
./scripts/generate-compose.sh <your-profile>

# Start services
docker compose up -d
```

Rolling back from `2026-12-16` to `2026-11-10` at once breaks what `2026-12-16` stored in a form `2026-11-10-003` can't use: the organization API keys, record keys and invite links created on it, which are stored as hashes, and with `CREDENTIALS_ENCRYPTION_KEYS` set, the Slack webhook URLs and webhook headers saved on it, which are encrypted and which `2026-11-10-003` sends as stored. After the migrations a day later have run, `2026-11-10-003` refuses every organization API key, record key and invite link, and with the key set, every Slack notification and webhook with headers fails. See [Migrations a day after the upgrade](#migrations-a-day-after-the-upgrade).

If you upgrade to `2026-12-16` again after rolling back, the migrations a day later that are already due run as the scheduler starts.

Rolling back from `2026-11-10` to `2026-10-14` builds and drops nothing: the `2026-10-14` scheduler keeps the new indexes, and the stored hashes are fields it doesn't read.

Rolling back from `2026-10-14` to `2026-07-26` rebuilds indexes. When the `2026-07-26` scheduler starts, it drops the two `instances` indexes `2026-10-14` builds and rebuilds its own, which takes as long as the `instances` builds in the [estimate](#estimate-the-upgrade-time). Reading a run's spec files has no index until the first one finishes, so roll back in a maintenance window too.

## Troubleshooting

### Services won't start after upgrade

1. Check logs for errors: `docker compose logs --tail=50`
2. Verify all required environment variables are set: `./scripts/check-env.sh`
3. Ensure compose file was regenerated if templates changed

### Connection errors in logs

If you see connection errors in service logs (e.g., "connection refused", "ECONNREFUSED", database connection failures), this is often due to timing issues with dependencies starting. Try restarting the service that's logging the error:

```bash
# Restart the specific service
docker compose restart <service-name>

# Or restart all services
docker compose restart
```

For example, if the `api` service shows MongoDB connection errors, restart it:
```bash
docker compose restart api
```

The service will retry connecting to its dependencies once they're fully ready.

### Database migration issues

Some upgrades may require database migrations. The scheduler service runs migrations automatically on startup and logs `Startup tasks complete` when they finish. Check scheduler logs:

```bash
docker compose logs scheduler | grep -E 'Running startup tasks|Startup tasks complete|"level":50'
```

The last `Running startup tasks...` line should be followed by `Startup tasks complete`. `docker compose restart` keeps the logs of earlier starts, so a `Startup tasks complete` line before it doesn't count.

A long gap with no error between those two lines is usually an index build on a large collection, not a stuck service. See [Index Builds Before an Upgrade](#index-builds-before-an-upgrade) for how to find out what the build costs before you upgrade.

If a migration fails, for example with a ClickHouse `Timeout error.` on a busy host, the scheduler logs the error (`"level":50`) and keeps running, but the remaining migrations don't run until it starts again. Restart it:

```bash
docker compose restart scheduler
```

Finished migrations are skipped, and an interrupted backfill skips the records it already updated, so a restart is safe to repeat.

### Missing environment variables

If services fail with missing configuration errors:

```bash
# Check what variables are missing
./scripts/check-env.sh

# Compare your .env with .env.example for new required variables
# See: https://github.com/currents-dev/docker/blob/main/on-prem/.env.example
diff <(grep -v '^#' .env | grep '=' | cut -d'=' -f1 | sort) \
     <(grep -v '^#' .env.example | grep '=' | cut -d'=' -f1 | sort)
```
