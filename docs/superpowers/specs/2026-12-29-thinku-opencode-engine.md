# ThinkU: ocd (opencode versi Rust) sebagai satu-satunya mesin agent

Diminta 29 Desember 2026. Pilihan pengguna: `sphinxid/ocd`, opencode saja.

## Yang berubah
- Mesin agent ThinkU (`agent.rs`, `tools.rs`) dan Claude Code (`claude.rs`) dilepas, pemilih mesin hilang.
- Inti menjalankan `ocd serve` (dibundel di `Resources/ocd/ocd`) di 127.0.0.1 dengan port dan kata sandi acak,
  lalu memakai HTTP API-nya: sesi, prompt, `/api/event` (SSE), balasan izin, interrupt.
- ocd memakai Ollama yang dijalankan app. Riwayat tetap disimpan ThinkU; satu chat = satu sesi ocd.
- Panjang konteks per model dihapus: endpoint yang dipakai ocd tidak bisa menyetelnya, jadi hanya
  "Panjang konteks" di Setting → Server yang berlaku.

## Isolasi dan izin
- Folder data ocd ada di dalam data ThinkU (`XDG_*`, `HOME` terpisah). Data opencode pengguna tidak disentuh.
- Konfigurasi proyek di folder kerja diabaikan, tanpa auto-update, tanpa unduhan daftar model, tanpa plugin.
- Aturan tiap sesi: tolak semua, lalu daftar yang boleh. Bawaan ocd mengizinkan semua, jadi ini wajib.
  Menulis, mengubah, menjalankan perintah, internet, dan akses di luar folder kerja selalu lewat dialog izin.
  Jawaban selalu `once` atau `reject` (dengan pesan, agar model lanjut), tidak pernah `always`.
- ocd memeriksa path dari teksnya saja: symlink yang keluar dari folder kerja didaftar saat giliran mulai
  dan minta izin saat dibaca.
- ripgrep 16.0.0 dibawa di dalam app. Tanpanya `grep` dan `glob` dimatikan supaya ocd tidak mengunduhnya sendiri.
- Izin `grep` dan `glob` dinilai dari pola, bukan file, jadi berlaku untuk seluruh folder: `grep` minta izin
  kalau ada file `.env` (selain `.env.example`), keduanya minta izin kalau ada symlink ke luar atau isi folder
  lebih dari 200.000 file.
- Tanpa folder kerja: tidak ada tool file maupun perintah.
- Skill ditulis ulang ke config ocd hanya berisi nama, deskripsi, dan isi (tanpa frontmatter lain).
- Stop dan keluar mematikan seluruh proses turunan.

## Perbaikan dari review yang ikut dikerjakan
Server Ollama yatim setelah inti mati atau restart yang antre, status "Berjalan" palsu, footer statistik
menimpa jawaban lama, chat latar merebut tampilan.

## Batasan
ocd adalah tulis ulang pihak ketiga yang masih muda (dibuat Oktober 2026). Ia menjalankan perintah di Mac
ini setelah diizinkan, tanpa sandbox.
