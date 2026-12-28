#!/bin/zsh
# Builds build/ThinkU.app.
set -e
root="${0:A:h:h}"
cd "$root"
[[ -f ../toolchains/rust/env.sh ]] && . ../toolchains/rust/env.sh

cargo build --release --manifest-path core/Cargo.toml
swift build -c release --package-path app
bin="$(swift build -c release --package-path app --show-bin-path)"

out="$root/build/ThinkU.app/Contents"
rm -rf "$root/build/ThinkU.app" "$root/build/icon.iconset"
mkdir -p "$out/MacOS" "$out/Resources" "$root/build/icon.iconset"
cp "$bin/ThinkU" "$out/MacOS/ThinkU"
cp core/target/release/thinku-core "$out/MacOS/thinku-core"

swift scripts/make-icon.swift assets/icon-reference.png build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$out/Resources/ThinkU.icns"

cat > "$out/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ThinkU</string>
  <key>CFBundleIdentifier</key><string>local.thinku.app</string>
  <key>CFBundleExecutable</key><string>ThinkU</string>
  <key>CFBundleIconFile</key><string>ThinkU</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

codesign --force --sign - "$out/MacOS/thinku-core"
codesign --force --sign - "$root/build/ThinkU.app"
echo "Selesai: $root/build/ThinkU.app"
