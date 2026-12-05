#!/usr/bin/env bash
# يشغّل قاعدة البيانات المحلية وبوابة التطوير إن لم تكونا تعملان (آمن للتكرار، لا يمسح بيانات).
cd "$(dirname "$0")"
LOG=${GW_LOG:-/tmp/gw.log}
./db.sh start >/dev/null 2>&1
for i in $(seq 1 20); do pg_isready -q -h 127.0.0.1 -p 54329 && break; sleep 0.5; done
if ! curl -s -m 2 -o /dev/null http://127.0.0.1:8787/; then
  (setsid nohup node gateway.mjs > "$LOG" 2>&1 &)
  for i in $(seq 1 20); do sleep 0.5; curl -s -m 1 -o /dev/null http://127.0.0.1:8787/ && break; done
fi
pg_isready -h 127.0.0.1 -p 54329
curl -s -m 2 -o /dev/null -w "gateway:%{http_code}\n" http://127.0.0.1:8787/
