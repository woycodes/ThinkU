# ThinkU

AI agent untuk Mac dengan model lokal lewat Ollama. Mesin agentnya [ocd](https://github.com/sphinxid/ocd),
tulis ulang opencode dalam Rust (MIT).

## Membangun

ocd dibangun sekali dari sumbernya di `../toolchains/ocd-src`:

```bash
git clone https://github.com/sphinxid/ocd ../toolchains/ocd-src && git -C ../toolchains/ocd-src checkout 497da60
```

```bash
cargo build --release --locked -p ocd --manifest-path ../toolchains/ocd-src/Cargo.toml
```

Juga sekali, ripgrep untuk pencarian file (versi yang diminta ocd):

```bash
cargo install ripgrep --version 16.0.0 --locked --root ../toolchains/rg && cp "$CARGO_HOME"/registry/src/*/ripgrep-16.0.0/LICENSE-MIT ../toolchains/rg/
```

Lalu app-nya:

```bash
./scripts/build-app.sh && open build/ThinkU.app
```

Skrip ini memasukkan Ollama (dari `../toolchains/ollama`, atau `THINKU_OLLAMA_DIR`), ocd, dan ripgrep ke
dalam `ThinkU.app`. Model tetap di luar app (`../toolchains/ollama/models`), folder lain bisa dipilih di
Setting → Server.

Model baru dicari dan diunduh dari Hugging Face di Setting → Model → Jelajahi Hugging Face.

Folder model dipindahkan dari Setting → Model → Terpasang → Pindahkan…

## Susunan

- `core/` — inti (Rust): `cargo test --manifest-path core/Cargo.toml` (memakai ocd dan ripgrep yang sudah dibangun)
- `app/` — antarmuka (SwiftUI): `swift test --package-path app`
- `docs/superpowers/` — desain dan rencana

Data chat, skill, dan setelan: `~/Library/Application Support/ThinkU/`. Data ocd ada di subfolder `ocd/`,
terpisah dari opencode yang mungkin Anda pasang sendiri.

## Keamanan

Menulis file, menjalankan perintah, mengakses internet, dan membaca di luar folder kerja selalu minta izin.
Pencarian web mengirim kata kunci ke Exa, dan setiap alat MCP minta izin tiap kali dipakai. Subagent terikat izin
yang sama. Pencarian isi file juga minta izin kalau folder kerja memuat file `.env` atau symlink ke luar folder.
Server MCP lokal dan perintah yang Anda izinkan berjalan tanpa sandbox, dengan akses penuh akun Anda. ocd adalah proyek pihak
ketiga yang masih muda; perbarui dengan sengaja, bukan otomatis.
