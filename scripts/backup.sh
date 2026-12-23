#!/usr/bin/env bash
# Dumps the PostgreSQL container and uploads it to S3 with a timestamped name.
# AWS access comes from the EC2 instance profile, so no keys are stored here.
set -euo pipefail

# cron runs with a minimal PATH; the AWS CLI is installed under /snap/bin
export PATH="$PATH:/usr/local/bin:/snap/bin"

cd "$(dirname "$0")/.."

DB=finpulze-db
BUCKET=$(grep '^BACKUP_BUCKET=' .env | cut -d= -f2-)
: "${BUCKET:?BACKUP_BUCKET is not set in .env}"

FILE="backup_$(date -u +%Y-%m-%d_%H%M).sql"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Credentials are read inside the container, so they never appear on this command line.
# If pg_dump fails, "set -e" stops here and nothing is uploaded.
docker exec "$DB" sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' > "$TMP/$FILE"

# pg_dump writes this line last, so its absence means the dump is incomplete
if ! grep -q 'PostgreSQL database dump complete' "$TMP/$FILE"; then
  echo "ERROR: the dump is incomplete; nothing was uploaded." >&2
  exit 1
fi

aws s3 cp "$TMP/$FILE" "s3://$BUCKET/backups/$FILE" --only-show-errors
echo "$(date -u +%FT%TZ) uploaded s3://$BUCKET/backups/$FILE"
