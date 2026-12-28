# ThinkU

AI agent untuk Mac dengan model lokal lewat Ollama.

## Membangun

```bash
./scripts/build-app.sh && open build/ThinkU.app
```

Skrip ini memasukkan Ollama (dari `../toolchains/ollama`, atau `THINKU_OLLAMA_DIR`) dan `claude`
yang terpasang (atau `THINKU_CLAUDE_PATH`) ke dalam `ThinkU.app`. Model tetap di luar app
(`../toolchains/ollama/models`), folder lain bisa dipilih di Setelan → Server.

Server Ollama dijalankan oleh aplikasi. `scripts/start-ollama.sh` tidak diperlukan lagi.

**Jangan bagikan app hasil build:** isinya memuat Claude Code, yang berlisensi tertutup.

## Susunan

- `core/` — inti agent (Rust): `cargo test --manifest-path core/Cargo.toml`
- `app/` — antarmuka (SwiftUI): `swift test --package-path app`
- `docs/superpowers/` — desain dan rencana

Data chat, skill, dan setelan: `~/Library/Application Support/ThinkU/`.

Perintah terminal yang Anda izinkan berjalan tanpa sandbox, dengan akses penuh akun Anda.
