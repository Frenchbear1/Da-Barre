#!/usr/bin/env bash
# Builds DaBarre.exe (single file, resources embedded) from the web app at the repo root.
# Needs Node.js + `npm i -g @neutralinojs/neu`. First time only: `cd desktop && neu update && cd ..`
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
# stamp the version everywhere it shows up
node -e "const fs=require('fs');const p='$ROOT/desktop/neutralino.config.json';const c=JSON.parse(fs.readFileSync(p,'utf8'));c.version='$VERSION';fs.writeFileSync(p,JSON.stringify(c,null,2)+'\\n');"
sed -i "s/^export const VERSION = '.*';/export const VERSION = '$VERSION';/" "$ROOT/js/core.js"
cd "$ROOT/desktop"
rm -rf resources dist && mkdir resources
cp -r "$ROOT/index.html" "$ROOT/css" "$ROOT/js" "$ROOT/icons" resources/
cp neutralino.js resources/js/neutralino.js
# iPhone-over-USB tools (from the release workflow), extracted next to the app on first use
if [ -d usbtools ] && ls usbtools/*.exe >/dev/null 2>&1; then mkdir -p resources/usbtools && cp usbtools/* resources/usbtools/; echo "Bundled iPhone USB tools"; fi
node -e "
const fs=require('fs');const p='resources/index.html';let s=fs.readFileSync(p,'utf8');
s=s.replace('<!--DESKTOP-->','<script>window.PULSE_DESKTOP=true</script>\n<script src=\"js/neutralino.js\"></script>');
s=s.replace('<link rel=\"manifest\" href=\"manifest.webmanifest\">\n','');fs.writeFileSync(p,s);"
neu build --release --embed-resources
cp dist/DaBarre/DaBarre-win_x64.exe dist/DaBarre.exe
echo "Built desktop/dist/DaBarre.exe ($VERSION)"
# Windows installer (needs NSIS: apt install nsis / choco install nsis)
if command -v makensis >/dev/null; then
  (cd "$ROOT/installer" && makensis -V2 -DVERSION="$VERSION" pulse.nsi) && echo "Built desktop/dist/DaBarre-Setup.exe ($VERSION)"
fi
