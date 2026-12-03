#!/usr/bin/env bash
# Builds the Windows app (Electron): desktop/dist/DaBarre-Setup.exe (installer) and DaBarre.exe (portable).
# Run on Windows (or CI's windows runner) with Node.js: ./build.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
cd "$ROOT"
sed -i "s/^export const VERSION = '.*';/export const VERSION = '$VERSION';/" js/core.js
cd desktop
# (relative paths: Git Bash's /d/... paths mean something else to Windows node)
node -e "const fs=require('fs');const p='package.json';const c=JSON.parse(fs.readFileSync(p,'utf8'));c.version='$VERSION';fs.writeFileSync(p,JSON.stringify(c,null,2)+'\\n');"
rm -rf app dist bundled && mkdir -p app bundled
cp -r ../index.html ../css ../js ../icons app/
# iPhone-over-USB tools (from the release workflow), copied next to the app on first use
if [ -d usbtools ] && ls usbtools/*.exe >/dev/null 2>&1; then mkdir -p bundled/usbtools && cp usbtools/* bundled/usbtools/; echo "Bundled iPhone USB tools"; fi
node -e "
const fs=require('fs');const p='app/index.html';let s=fs.readFileSync(p,'utf8');
s=s.replace('<!--DESKTOP-->','<script>window.PULSE_DESKTOP=true</script>');
s=s.replace('<link rel=\"manifest\" href=\"manifest.webmanifest\">\n','');fs.writeFileSync(p,s);"
npm install --no-audit --no-fund
npx electron-builder --win nsis portable --x64 --publish never
ls -la dist
