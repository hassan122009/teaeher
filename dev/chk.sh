#!/bin/bash
# فحص صياغة وحدات ES: dev/chk.sh js/views/a.js js/views/b.js
d=$(mktemp -d); rc=0
for f in "$@"; do cp "$f" "$d/c.mjs"; node --check "$d/c.mjs" 2>&1 | head -6 | sed "s|$d/c.mjs|$f|" ; [ ${PIPESTATUS[0]} -ne 0 ] && rc=1; done
rm -rf "$d"; [ $rc -eq 0 ] && echo "syntax ok"; exit $rc
