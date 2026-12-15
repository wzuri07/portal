#!/bin/sh
# Docker crea la carpeta montada (./data) como root la primera vez:
# se le da al usuario "portal" y el servidor corre sin privilegios.
set -e
if [ "$(id -u)" = "0" ]; then
  mkdir -p /data
  if [ "$(stat -c %u /data)" != "$(id -u portal)" ]; then
    chown -R portal:portal /data
  fi
  exec setpriv --reuid=portal --regid=portal --init-groups "$@"
fi
exec "$@"
