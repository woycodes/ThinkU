# ThinkU: UI baru, monitoring, setelan server, dan paket satu kesatuan

> Mesin agent di dokumen ini sudah digantikan: lihat `2026-12-29-thinku-opencode-engine.md`.

Disetujui 29 Desember 2026 (UI), dengan tambahan: setelan server Ollama, serta Ollama dan claude CLI disertakan di dalam app.

## UI
- SF Pro untuk semua teks (font sistem); kode tetap SF Mono.
- Prompt bar (acuan reactbits.dev/micro/prompt-bar), dibuat ulang di SwiftUI: `+`, pemilih model, mesin, tombol Berpikir, daftar skill saat mengetik `/`, daftar file folder kerja saat mengetik `@`. Tanpa mikrofon dan lampiran.
- Riwayat bergaya branched menu: grup tanggal bisa dilipat, garis cabang menelusuri ke chat terpilih.
- Thought line: satu baris per giliran dengan jam berjalan (memuat model, memproses prompt, berpikir, menunggu izin, tool, menulis), terlipat setelah selesai.
- Cincin kuning: pemakaian RAM Mac. Klik: RAM model, konteks terpakai, token masuk/keluar, kecepatan.

## Server Ollama
Disertakan di `ThinkU.app/Contents/Resources/ollama` dan dijalankan oleh inti. Jika port sudah dipakai Ollama lain, itu yang dipakai ("eksternal"). Setelan: port, buka ke jaringan lokal, folder model, panjang konteks bawaan, keep-alive, permintaan paralel, model termuat maksimum, flash attention, tipe KV cache, jalankan otomatis; status, restart, stop, log, unduh dan hapus model. Folder model bawaan tetap di SSD.

## Claude Code
Biner `claude` yang terpasang disalin ke dalam app saat build. Menjadi mesin kedua yang bisa dipilih di samping mesin ThinkU.
- Memakai model Ollama yang sama. Tidak login ke akun Anthropic.
- Konfigurasi terpisah (`CLAUDE_CONFIG_DIR` di data ThinkU), tidak membaca setelan atau hook Claude Code pengguna.
- Izin lewat `--permission-prompt-tool stdio` ke dialog ThinkU. Tidak pernah memakai mode bypass.
- Tanpa folder kerja: tanpa tool.
- Mengganti mesin di tengah chat: mesin baru tidak melihat riwayat mesin lama.

## Batasan
Claude Code tidak bisa ditulis ulang: kode sumbernya tidak tersedia dan lisensinya tertutup. App yang memuat binernya untuk pemakaian pribadi, jangan dibagikan. Ollama (MIT) disertakan sebagai biner resmi beserta lisensinya.

## Protokol tambahan
Perintah: `send`/`retry` + `think`, `engine`; `get_server`, `set_server{settings}`, `restart_server`, `stop_server`, `delete_model{name}`, `memory`.
Event: `phase{chat_id,phase}`, `stats{chat_id,stats}`, `server{status,version,log,settings}`, `memory{models}`.
`Message` menyimpan `stats` dan `thinking_ms`; `Chat` menyimpan `claude_session`.

## Urutan
1. Metrik, fase, mode berpikir (inti). 2. Kelola server (inti). 3. Mesin Claude (inti). 4. State Swift. 5. UI. 6. Paket. 7. Uji dan review.
