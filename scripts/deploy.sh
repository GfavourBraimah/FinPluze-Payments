#!/usr/bin/env bash
# Builds the app image and restarts the app container on the server.
# Run by GitHub Actions on every push; safe to run by hand too.
set -euo pipefail

cd "$(dirname "$0")/.."

NETWORK=finpulze-net
DB=finpulze-db
API=finpulze-api
IMAGE=finpulze-api

if [[ ! -f .env ]]; then
  echo "ERROR: $PWD/.env is missing. Create it from .env.example first." >&2
  exit 1
fi
if grep -q 'CHANGE_ME' .env; then
  echo "ERROR: .env still contains CHANGE_ME placeholders." >&2
  exit 1
fi

docker network inspect "$NETWORK" >/dev/null 2>&1 || docker network create "$NETWORK" >/dev/null

# The database is created once and left alone by later deploys.
# Its data lives in the finpulze-data volume. It only receives POSTGRES_* values.
if ! docker container inspect "$DB" >/dev/null 2>&1; then
  echo "Creating the PostgreSQL container..."
  docker run -d --name "$DB" \
    --network "$NETWORK" \
    --restart unless-stopped \
    --env-file <(grep '^POSTGRES_' .env) \
    -p 127.0.0.1:5432:5432 \
    -v finpulze-data:/var/lib/postgresql/data \
    postgres:16-alpine >/dev/null
else
  docker start "$DB" >/dev/null
fi

echo "Waiting for PostgreSQL..."
db_ready=false
for _ in {1..60}; do
  # -h forces TCP: during first-time setup PostgreSQL only listens on its local socket
  if docker exec "$DB" pg_isready -q -h 127.0.0.1; then
    db_ready=true
    break
  fi
  sleep 1
done
if [[ "$db_ready" != true ]]; then
  echo "ERROR: PostgreSQL is not ready, so the app was left alone. Its last logs:" >&2
  docker logs --tail 30 "$DB" >&2
  exit 1
fi

start_api() {
  docker run -d --name "$API" \
    --network "$NETWORK" \
    --restart unless-stopped \
    --env-file .env \
    -p 127.0.0.1:8000:8000 \
    "$1" >/dev/null
}

healthy() {
  for _ in {1..30}; do
    curl -fsS http://127.0.0.1:8000/health >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

# Build before stopping anything: a failed build leaves the current app running,
# and the site is only down for the few seconds of the container swap.
# The current image gets its own tag so Docker keeps it for a rollback.
has_previous=false
if docker image inspect "$IMAGE:latest" >/dev/null 2>&1; then
  docker tag "$IMAGE:latest" "$IMAGE:previous"
  has_previous=true
fi
docker build --pull -t "$IMAGE:latest" ./app

docker rm -f "$API" >/dev/null 2>&1 || true
if start_api "$IMAGE:latest" && healthy; then
  docker image prune -f >/dev/null
  echo "Deployed successfully."
  exit 0
fi

echo "ERROR: the new container is not healthy. Its last logs:" >&2
docker logs --tail 30 "$API" >&2 || true
if [[ "$has_previous" == true ]]; then
  echo "Rolling back to the previous image..." >&2
  docker rm -f "$API" >/dev/null 2>&1 || true
  docker tag "$IMAGE:previous" "$IMAGE:latest"
  start_api "$IMAGE:latest"
  healthy && echo "Rollback is healthy." >&2
fi
exit 1
