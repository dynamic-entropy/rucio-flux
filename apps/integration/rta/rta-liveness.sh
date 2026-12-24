#!/bin/sh
# Exec probe for the supervisor heartbeat file.
# The supervisor rewrites this file on start and on every heartbeat,
# including while it drains. The default max age is 90s.

set -eu

file=${RTA_LIVENESS_FILE:-/var/run/rta/live}
max_age=${RTA_LIVENESS_MAX_AGE:-90}

if [ ! -f "$file" ] || [ ! -s "$file" ]; then
  echo "liveness file missing: $file" >&2
  exit 1
fi

# shellcheck disable=SC2034
read -r ts count < "$file"
case "$count" in
  ''|*[!0-9]*)
    echo "liveness counter missing in $file" >&2
    exit 1
    ;;
esac

now=$(date +%s)
mtime=$(stat -c %Y "$file")
age=$((now - mtime))
if [ "$age" -gt "$max_age" ]; then
  echo "liveness age ${age}s exceeds ${max_age}s ($file)" >&2
  exit 1
fi
exit 0
