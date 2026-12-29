#!/bin/zsh
# Builds build/ThinkU.app.
set -e
root="${0:A:h:h}"
cd "$root"
[[ -f ../toolchains/rust/env.sh ]] && . ../toolchains/rust/env.sh

cargo build --release --manifest-path core/Cargo.toml
swift build -c release --package-path app
bin="$(swift build -c release --package-path app --show-bin-path)"

# Put together next to the old app and swapped in at the end, since that one may be running.
new="$root/build/new/ThinkU.app"
out="$new/Contents"
rm -rf "$root/build/new" "$root/build/icon.iconset"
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

# Ollama and ocd (opencode in Rust), both MIT, travel inside the app.
tools="${root:h}/toolchains/ollama"
ollama_src="${THINKU_OLLAMA_DIR:-$tools}"
ocd_src="${THINKU_OCD_DIR:-${root:h}/toolchains/ocd-src}"
[[ -x "$ollama_src/ollama" ]] || { echo "Ollama tidak ada di $ollama_src"; exit 1; }
[[ -x "$ocd_src/target/release/ocd" ]] || { echo "ocd belum dibangun: cargo build --release --locked -p ocd di $ocd_src"; exit 1; }
mkdir -p "$out/Resources/ollama" "$out/Resources/ocd"
for item in "$ollama_src"/*; do
  [[ "${item:t}" == models ]] || cp -cR "$item" "$out/Resources/ollama/" 2>/dev/null || cp -R "$item" "$out/Resources/ollama/"
done
cp assets/OLLAMA_LICENSE "$out/Resources/ollama/LICENSE"
cp "$ocd_src/target/release/ocd" "$out/Resources/ocd/ocd"
cp "$ocd_src/LICENSE" "$out/Resources/ocd/LICENSE"
# ripgrep (MIT) does the file searches; ocd would otherwise download its own.
rg_dir="${THINKU_RG_DIR:-${root:h}/toolchains/rg}"
[[ -x "$rg_dir/bin/rg" ]] || { echo "ripgrep belum dibangun: cargo install ripgrep --version 16.0.0 --locked --root $rg_dir"; exit 1; }
mkdir -p "$out/Resources/rg"
cp "$rg_dir/bin/rg" "$out/Resources/rg/rg"
cp "$rg_dir/LICENSE-MIT" "$out/Resources/rg/LICENSE"
# Models stay outside the app, so rebuilding never deletes them.
models="${THINKU_MODELS_DIR:-$([[ -d "$tools/models" ]] && echo "$tools/models" || echo "$HOME/.ollama/models")}"
printf '{"models_dir":"%s"}\n' "$models" > "$out/Resources/defaults.json"

codesign --force --sign - "$out/MacOS/thinku-core"
codesign --force --sign - "$out/Resources/ocd/ocd"
codesign --force --sign - "$out/Resources/rg/rg"
codesign --force --sign - "$new"
rm -rf "$root/build/ThinkU.app"
mv "$new" "$root/build/ThinkU.app"
rmdir "$root/build/new"
echo "Selesai: $root/build/ThinkU.app"
