# Backup and Restore

This guide covers backing up and restoring data for your Currents on-prem deployment.

## Overview

Currents stores data in several locations:

| Service | Default Path | Data Type |
|---------|--------------|-----------|
| MongoDB | `data/mongodb` | Primary application data (projects, runs, tests, users) |
| ClickHouse | `data/clickhouse` | Analytics and reporting data |
| Redis | `data/redis` | Cache and session data (optional to backup) |
| RustFS | `data/rustfs` | Artifacts, screenshots, videos (if using the provided rustfs) |
| SAML SSO | `data/sso` | IdP metadata XML + optional SP cert/key (only if SSO is enabled) |
| Credential encryption key | `.env` (`CREDENTIALS_ENCRYPTION_KEYS`) | Key that decrypts the integration credentials stored in MongoDB |

## Before You Begin

> **Important:** Always stop services before backing up to ensure data consistency.

```bash
cd on-prem
docker compose stop
```

## Backup Procedures

### Full Backup (All Data)

The simplest approach is to backup the entire `data/` directory:

```bash
# Stop services
docker compose stop

# Create timestamped backup
tar -czvf backup-$(date +%Y%m%d-%H%M%S).tar.gz data/

# Restart services
docker compose start
```

> **Important:** In addition to data backups, securely store:
> - Your `.env` file (contains credentials needed for restore) - use a password manager or secrets vault
> - Your `docker-compose.yml` (or keep it version controlled)

### MongoDB Backup

MongoDB contains your primary application data. For production environments, consider using `mongodump` for more reliable backups.

#### Option 1: File-based backup (services stopped)

```bash
docker compose stop
tar -czvf mongodb-backup-$(date +%Y%m%d).tar.gz data/mongodb/
docker compose start
```

#### Option 2: mongodump (services running)

```bash
# Source credentials from .env
source .env

# Run mongodump inside the container
docker compose exec mongodb mongodump \
  -u "$MONGODB_USERNAME" \
  -p "$MONGODB_PASSWORD" \
  --authenticationDatabase admin \
  --db "$MONGODB_DATABASE" \
  --archive=/data/db/backup.archive

# Copy backup out of container
docker compose cp mongodb:/data/db/backup.archive ./mongodb-backup-$(date +%Y%m%d).archive

# Clean up backup file in container
docker compose exec mongodb rm /data/db/backup.archive
```

### ClickHouse Backup

ClickHouse stores analytics data. For large datasets, use ClickHouse's native backup.

#### Option 1: File-based backup (services stopped)

```bash
docker compose stop
tar -czvf clickhouse-backup-$(date +%Y%m%d).tar.gz data/clickhouse/
docker compose start
```

#### Option 2: ClickHouse native backup (services running)

```bash
# Source credentials from .env
source .env

# Create backup using clickhouse-client
docker compose exec clickhouse clickhouse-client \
  --user currents \
  --password "$CLICKHOUSE_CURRENTS_PASSWORD" \
  --query "BACKUP DATABASE currents TO Disk('backups', 'backup-$(date +%Y%m%d)')"
```

> **Note:** Native backups require configuring a backup disk in ClickHouse. See [ClickHouse backup documentation](https://clickhouse.com/docs/en/operations/backup).

### RustFS / Object Storage Backup

If using local RustFS for object storage:

```bash
docker compose stop
tar -czvf rustfs-backup-$(date +%Y%m%d).tar.gz data/rustfs/
docker compose start
```

If using external S3-compatible storage, use your cloud provider's backup features or tools like `aws s3 sync` or `rclone`.

### Redis Backup (Optional)

Redis primarily stores cache data that can be regenerated. Backup is optional but can speed up recovery:

```bash
docker compose stop
tar -czvf redis-backup-$(date +%Y%m%d).tar.gz data/redis/
docker compose start
```

### SAML SSO Files (Optional)

If SAML SSO is enabled, `data/sso` holds your IdP metadata XML (and, if you sign AuthnRequests, the SP certificate/key PEMs). It is included in the full `data/` backup above; to back up just this folder:

```bash
tar -czvf sso-backup-$(date +%Y%m%d).tar.gz data/sso/
```

> **Important:** If you configured an SP private key (`sp-key.pem`), this folder contains a secret — store the archive securely. The IdP metadata itself can always be re-downloaded from your identity provider, so this backup is a convenience rather than a hard requirement.

### Credential Encryption Key

`CREDENTIALS_ENCRYPTION_KEYS` in `.env` decrypts the integration credentials stored in MongoDB. A MongoDB backup restored without it has unreadable credentials, and every integration has to be reconnected. Keep a copy of the key, or of `.env`, in a secret store apart from the database backups, so that one leak doesn't expose both:

```bash
grep '^CREDENTIALS_ENCRYPTION_KEYS=' .env
```

Keep every key that was in the list when a backup was taken, for as long as you keep that backup.

## Restore Procedures

### Prerequisites

Before restoring, ensure you have:
- Your backed up `.env` file (or recreate with the same credentials). `CREDENTIALS_ENCRYPTION_KEYS` must hold the keys the backup's credentials were encrypted with: see [Credential Encryption Key](#credential-encryption-key)
- Your `docker-compose.yml` file (or [clone the repository](https://github.com/currents-dev/docker), check out the `on-prem/<version>` tag you were running, and run setup)

### Full Restore

```bash
# Stop services
docker compose down

# Remove existing data (careful!)
rm -rf data/

# Extract backup
tar -xzvf backup-YYYYMMDD-HHMMSS.tar.gz

# Set permissions (Podman users - see quickstart troubleshooting)
# Example for rootful Podman:
# sudo chown -R 999:999 data/mongodb data/redis
# sudo chown -R 101:101 data/clickhouse

# Restart services
docker compose up -d
```

### MongoDB Restore

#### From file-based backup

```bash
docker compose down
rm -rf data/mongodb/
tar -xzvf mongodb-backup-YYYYMMDD.tar.gz
docker compose up -d
```

#### From mongodump archive

```bash
# Copy backup into container
docker compose cp ./mongodb-backup-YYYYMMDD.archive mongodb:/data/db/backup.archive

# Source credentials
source .env

# Restore using mongorestore
docker compose exec mongodb mongorestore \
  -u "$MONGODB_USERNAME" \
  -p "$MONGODB_PASSWORD" \
  --authenticationDatabase admin \
  --archive=/data/db/backup.archive \
  --drop

# Clean up
docker compose exec mongodb rm /data/db/backup.archive
```

### ClickHouse Restore

#### From file-based backup

```bash
docker compose down
rm -rf data/clickhouse/
tar -xzvf clickhouse-backup-YYYYMMDD.tar.gz
docker compose up -d
```

#### From native backup

```bash
# Source credentials from .env
source .env

# Restore backup using clickhouse-client
docker compose exec clickhouse clickhouse-client \
  --user currents \
  --password "$CLICKHOUSE_CURRENTS_PASSWORD" \
  --query "RESTORE DATABASE currents FROM Disk('backups', 'backup-YYYYMMDD')"
```

> **Note:** See [ClickHouse restore documentation](https://clickhouse.com/docs/en/operations/backup#restore) for advanced options such as restoring to a different database or renaming tables.

### RustFS Restore

```bash
docker compose down
rm -rf data/rustfs/
tar -xzvf rustfs-backup-YYYYMMDD.tar.gz
docker compose up -d
```

### SAML SSO Restore

```bash
docker compose down
rm -rf data/sso/
tar -xzvf sso-backup-YYYYMMDD.tar.gz
docker compose up -d
```

> **Podman users:** the API reads this folder as uid 1000 — after extracting, run `podman unshare chown -R 1000:1000 data/sso` (rootless) or `sudo chown -R 1000:1000 data/sso` (rootful). See the [quickstart troubleshooting](./quickstart.md#podman-permission-denied-errors) section.

