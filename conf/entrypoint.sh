#!/bin/sh
set -e
mkdir -p /data/logs
[ -f /data/logs/access.log ] || : > /data/logs/access.log
chmod 666 /data/logs/access.log
exec su-exec nginx:nginx "$@"
