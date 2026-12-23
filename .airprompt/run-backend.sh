#!/usr/bin/env bash
# Production demo: one Node process, no TypeScript watch server or npm parent.
set -euo pipefail
cd "$(dirname "$0")/../backend"
entry=dist/backend/src/server.js
if [[ ! -f "$entry" ]] || find src ../shared/src tsconfig.json package-lock.json -newer "$entry" -print -quit | grep -q .; then
  npm run build
fi
exec node "$entry"
