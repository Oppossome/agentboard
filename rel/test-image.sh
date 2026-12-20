#!/bin/sh
# Starts an image with an empty database of its own and looks whether it answers.
# Usage: rel/test-image.sh IMAGE
set -eu
name="agentboard-test-$$"
trap 'docker rm --force --volumes "$name" "$name-db" >/dev/null 2>&1; docker network rm "$name" >/dev/null 2>&1' EXIT

docker network create "$name" >/dev/null
docker run --detach --name "$name-db" --network "$name" --env POSTGRES_PASSWORD=postgres \
  pgvector/pgvector:0.8.7-pg18 >/dev/null
for _ in $(seq 60); do
  docker exec "$name-db" pg_isready --host=127.0.0.1 --username=postgres >/dev/null 2>&1 && break
  sleep 1
done

docker run --detach --name "$name" --network "$name" \
  --env DATABASE_URL="ecto://postgres:postgres@$name-db/postgres" \
  --env SECRET_KEY_BASE="$(head -c 48 /dev/urandom | base64 -w 0)" \
  --env AGENTBOARD_URL=http://localhost:4000 \
  --env AGENTBOARD_MEANING=off \
  "$1" >/dev/null

page() { docker exec "$name" /app/bin/agentboard rpc \
  "IO.puts(Req.get!(\"http://localhost:4000$1\", retry: false).status)" 2>/dev/null; }

for _ in $(seq 60); do
  if [ "$(page /login)" = 200 ]; then
    styles=$(docker exec "$name" sh -c 'ls /app/lib/agentboard_web-*/priv/static/assets/css/app-*.css | head -1')
    [ "$(page "/assets/css/$(basename "$styles")")" = 200 ] || break
    docker logs "$name" 2>&1 | grep -q "Open this link to become the owner" || break
    echo "It works."
    exit 0
  fi
  sleep 1
done

docker logs "$name"
echo "It doesn't work."
exit 1
