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

# Ollama (MIT) and the installed Claude Code CLI travel inside the app.
# The result is for personal use: Claude Code is proprietary and must not be passed on.
tools="${root:h}/toolchains/ollama"
ollama_src="${THINKU_OLLAMA_DIR:-$tools}"
claude_src="${THINKU_CLAUDE_PATH:-$(command -v claude || echo "$HOME/.local/bin/claude")}"
[[ -x "$ollama_src/ollama" ]] || { echo "Ollama tidak ada di $ollama_src"; exit 1; }
[[ -x "$claude_src" ]] || { echo "claude tidak ditemukan; pasang Claude Code dulu"; exit 1; }
mkdir -p "$out/Resources/ollama" "$out/Resources/claude"
for item in "$ollama_src"/*; do
  [[ "${item:t}" == models ]] || cp -cR "$item" "$out/Resources/ollama/" 2>/dev/null || cp -R "$item" "$out/Resources/ollama/"
done
cp assets/OLLAMA_LICENSE "$out/Resources/ollama/LICENSE"
cp -L "$claude_src" "$out/Resources/claude/claude"
# Models stay outside the app, so rebuilding never deletes them.
models="${THINKU_MODELS_DIR:-$([[ -d "$tools/models" ]] && echo "$tools/models" || echo "$HOME/.ollama/models")}"
printf '{"models_dir":"%s"}\n' "$models" > "$out/Resources/defaults.json"

codesign --force --sign - "$out/MacOS/thinku-core"
codesign --force --sign - "$root/build/ThinkU.app"
echo "Selesai: $root/build/ThinkU.app"
