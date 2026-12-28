# ThinkU

AI agent untuk Mac dengan model lokal lewat Ollama.

## Menjalankan

```bash
./scripts/start-ollama.sh
```

```bash
./scripts/build-app.sh && open build/ThinkU.app
```

Ollama diharapkan ada di `../toolchains/ollama/ollama` (unduhan resmi macOS dari
https://github.com/ollama/ollama/releases) atau di `PATH`. Model disimpan di
`../toolchains/ollama/models`.

## Susunan

- `core/` — inti agent (Rust): `cargo test --manifest-path core/Cargo.toml`
- `app/` — antarmuka (SwiftUI): `swift test --package-path app`
- `docs/superpowers/` — desain dan rencana

Data chat, skill, dan setelan: `~/Library/Application Support/ThinkU/`.

Perintah terminal yang Anda izinkan berjalan tanpa sandbox, dengan akses penuh akun Anda.
