#!/usr/bin/env bash
# Builds the Windows app (Tauri): desktop/dist/DaBarre-Setup.exe (installer) and DaBarre.exe (portable, single file).
# Needs Rust (rustup) and Node.js; run on Windows (CI uses windows-latest): ./build.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
cd "$ROOT"
sed -i "s/^export const VERSION = '.*';/export const VERSION = '$VERSION';/" js/core.js
cd desktop
# (relative paths: Git Bash's /d/... paths mean something else to Windows programs)
node -e "const fs=require('fs');const p='src-tauri/tauri.conf.json';const c=JSON.parse(fs.readFileSync(p,'utf8'));c.version='$VERSION';fs.writeFileSync(p,JSON.stringify(c,null,2)+'\\n');"
sed -i "0,/^version = \".*\"/s//version = \"$VERSION\"/" src-tauri/Cargo.toml
rm -rf app dist && mkdir -p app dist bundled
cp -r ../index.html ../css ../js ../icons app/
# iPhone-over-USB tools (from the release workflow), built into the exe and copied out on first use
if [ -d usbtools ] && ls usbtools/*.exe >/dev/null 2>&1; then mkdir -p bundled/usbtools && cp usbtools/* bundled/usbtools/; echo "Bundled iPhone USB tools"; fi
node -e "
const fs=require('fs');const p='app/index.html';let s=fs.readFileSync(p,'utf8');
s=s.replace('<!--DESKTOP-->','<script>window.PULSE_DESKTOP=true</script>');
s=s.replace('<link rel=\"manifest\" href=\"manifest.webmanifest\">\n','');fs.writeFileSync(p,s);"
npx --yes @tauri-apps/cli@2 build
if [ -f "src-tauri/target/release/Da Barre.exe" ]; then cp "src-tauri/target/release/Da Barre.exe" dist/DaBarre.exe; else cp src-tauri/target/release/da-barre.exe dist/DaBarre.exe; fi
cp src-tauri/target/release/bundle/nsis/*-setup.exe dist/DaBarre-Setup.exe
ls -la dist
