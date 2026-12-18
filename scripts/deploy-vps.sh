#!/usr/bin/env bash
# Deploy only the CI-tested application image; never recreate PostgreSQL.
# Install root-owned in /usr/local/sbin/deploy-wordsup (0755).
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[[ $# -eq 0 ]] || { echo "Unexpected arguments"; exit 1; }
exec 9>/run/lock/wordsup-deploy.lock
flock -n 9 || { echo "Another WordsUp deployment is running"; exit 1; }

cd /opt/FlashCards2.0
[[ -s .env && -r compose.yaml && -r /etc/wordsup/compose-deploy.yaml ]] || {
  echo "Missing deployment configuration"; exit 1;
}
export WORDSUP_IMAGE=words-up:production
compose=(docker compose --env-file .env -f compose.yaml -f /etc/wordsup/compose-deploy.yaml --profile app)
health() {
  local attempt
  for ((attempt=1; attempt<=36; attempt++)); do
    if curl --fail --silent --max-time 3 http://127.0.0.1:8080/api/sets/public |
      python3 -c 'import json,sys; assert isinstance(json.load(sys.stdin), list)' 2>/dev/null; then
      return 0
    fi
    sleep 5
  done
  return 1
}
old_container=$("${compose[@]}" ps -q app)
[[ -n "$old_container" ]] || { echo "Expected the existing app to be running"; exit 1; }
old_image=$(docker inspect -f '{{.Image}}' "$old_container")
[[ "$(docker inspect -f '{{.State.Running}}' "$old_container")" == true ]] || {
  echo "Existing app is not running"; exit 1;
}
health || { echo "Existing app failed its health check; refusing deployment"; exit 1; }
case "$(docker inspect -f '{{.State.Running}}' flashcards-postgres)" in
  true) ;;
  *) echo "PostgreSQL is not running"; exit 1 ;;
esac
docker tag "$old_image" words-up:rollback

# Load the artifact before taking the site briefly offline.
docker load
new_image=$(docker image inspect -f '{{.Id}}' words-up:ci)

backup_tmp=
stopping=0
replaced=0
recover() {
  local status=$?
  trap - EXIT INT TERM HUP
  if [[ -n "$backup_tmp" ]]; then rm -f -- "$backup_tmp" || true; fi
  if (( status != 0 && stopping )); then
    echo "Deployment failed; attempting application rollback (database is not rolled back)"
    if (( replaced )); then
      if docker tag "$old_image" words-up:production &&
        "${compose[@]}" up -d --no-deps --no-build --pull never --force-recreate app &&
        health; then
        echo "Previous app image is responding"
      else
        echo "Rollback failed; inspect app and Flyway logs and the pre-deployment backup"
      fi
    else
      if "${compose[@]}" start app && health; then
        echo "Previous app restarted"
      else
        echo "Previous app did not restart; check the VPS"
      fi
    fi
  fi
  exit "$status"
}
trap recover EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Stop the app before the pre-migration snapshot, leaving PostgreSQL online.
stopping=1
"${compose[@]}" stop -t 30 app
install -d -m 0700 /var/backups/wordsup
backup_tmp=$(mktemp /var/backups/wordsup/.pre-deploy-XXXXXX)
"${compose[@]}" exec -T postgres sh -c 'exec pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$backup_tmp"
[[ -s "$backup_tmp" ]]
"${compose[@]}" exec -T postgres pg_restore --list < "$backup_tmp" >/dev/null
backup="/var/backups/wordsup/wordsup-$(date -u +%Y%m%dT%H%M%SZ).dump"
mv -- "$backup_tmp" "$backup"
backup_tmp=
echo "Pre-deployment PostgreSQL backup saved: $backup"

replaced=1
docker tag "$new_image" words-up:production
"${compose[@]}" up -d --no-deps --no-build --pull never --force-recreate app
health || { echo "Updated app did not return valid public collections"; exit 1; }
sleep 5
health || { echo "Updated app failed its second health check"; exit 1; }
current=$("${compose[@]}" ps -q app)
[[ "$(docker inspect -f '{{.Image}} {{.State.Running}} {{.RestartCount}}' "$current")" == "$new_image true 0" ]] || {
  echo "Unexpected image or container restart"; exit 1;
}
trap - EXIT INT TERM HUP
echo "WordsUp deployment completed successfully"
