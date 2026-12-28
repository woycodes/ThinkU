# ThinkU: desain versi pertama

Tanggal: 28 Desember 2026. Status: disetujui 28 Desember 2026.

## Tujuan

Aplikasi Mac berupa AI agent dengan model yang berjalan lewat Ollama. Tampilannya mirip aplikasi Claude, model dipilih langsung dari menu, dan skill dipasang dari file `.md`.

Selesai berarti: Anda membuka ThinkU, memilih model, memilih folder kerja, meminta "perbaiki bug di file ini", lalu agent membaca file, mengusulkan perubahan, dan menerapkannya setelah Anda izinkan.

## Pendekatan

| Pendekatan | Untung | Rugi |
|---|---|---|
| **A. Agent Rust buatan sendiri (dipilih)** | Kode milik sendiri, instruksi bisa disesuaikan untuk model kecil | Kemampuan dibangun dari dasar |
| B. GUI di atas `claude` CLI | Cepat, fitur lengkap | Bergantung pada program tertutup, berat untuk model kecil |

Alasan memilih A: pilihan Anda, dan sesuai permintaan agent yang ditulis dengan Rust.

Claude Code hanya menjadi acuan perilaku. Tidak ada kodenya yang disalin. Ollama dipakai lewat HTTP API lokalnya, tanpa menyalin kodenya.

## Susunan

```
ThinkU.app
├── Shell Swift (SwiftUI)     tampilan, menu, dialog izin
│        ↕ JSON per baris lewat stdin/stdout
└── thinku-core (Rust)       loop agent, tool, skill, riwayat chat
         ↕ HTTP (localhost:11434)
      Ollama                  dipasang terpisah, menjalankan model
```

Inti Rust berjalan sebagai proses anak, sehingga tidak perlu jembatan FFI, bisa diuji tanpa GUI, dan jika inti berhenti mendadak aplikasinya tetap hidup lalu menjalankannya lagi.

## Tampilan

```
┌────────────┬──────────────────────────────────────┐
│ + Chat baru│  Perbaiki parser          [folder ▾] │
│            │                                      │
│ Hari ini   │  Anda: perbaiki bug di parser.rs     │
│  · Parser  │                                      │
│  · Ide app │  ▸ Membaca parser.rs                 │
│            │  ▸ Ubah parser.rs   [Tolak] [Izinkan]│
│ Kemarin    │                                      │
│  · Resep   │ ┌──────────────────────────────────┐ │
│            │ │ Tulis pesan…                     │ │
│ ⚙ Skill &  │ │ [+]              [qwen3 ▾]  [↑]  │ │
│   Setelan  │ └──────────────────────────────────┘ │
└────────────┴──────────────────────────────────────┘
```

Mengikuti tata letak aplikasi Claude, mode terang dan gelap, dengan nama, ikon, dan warna sendiri.

## Fitur versi pertama

**Chat**
- Jawaban muncul bertahap, bisa dihentikan.
- Markdown dan blok kode dengan tombol salin.
- Proses berpikir model bisa dibuka-tutup jika model mendukungnya.
- Riwayat chat tersimpan, bisa diganti nama dan dihapus.

**Menu model**
- Berisi model yang ada di Ollama, dengan ukurannya.
- Model bisa diganti di tengah percakapan.
- Model tanpa dukungan tool diberi tanda "hanya chat".
- "Tambah model": ketik nama model, tampil progres unduhan.
- Jika Ollama belum berjalan, tampil penjelasan cara menyalakannya.

**Agent**
- Tool: `read_file`, `list_dir`, `search`, `write_file`, `edit_file`, `run_command`.
- Setiap chat punya satu folder kerja. Tanpa folder, hanya chat biasa.
- Membaca di dalam folder kerja tidak perlu izin. Menulis, menjalankan perintah, dan membaca di luar folder selalu meminta izin.
- `run_command` tidak dikurung sandbox. Perintah yang Anda izinkan punya akses penuh sebagai pengguna Anda, jadi dialog izin menampilkan perintahnya secara utuh.
- Batas 25 langkah tool per pesan agar model tidak berputar tanpa henti.
- Panjang konteks diatur per model, bawaan 32k, karena bawaan Ollama terlalu kecil untuk kerja agent.

**Skill**
- Format sama dengan Claude: `SKILL.md` dengan `name` dan `description` di bagian atas. Satu file `.md` atau satu folder berisi `SKILL.md`.
- Dipasang lewat Setelan: pilih atau seret file/folder. Bisa dinyalakan, dimatikan, dan dihapus.
- Model hanya menerima nama dan deskripsi. Isi lengkap dimuat saat model memanggil tool `use_skill`.
- Bisa juga dipanggil manual dengan mengetik `/nama-skill`.

**Penyimpanan**
- Chat (JSON), skill, dan setelan: `~/Library/Application Support/ThinkU/`.
- Model Ollama: `Codes External/toolchains/ollama/models` di SSD (lewat `OLLAMA_MODELS`).

## Tidak termasuk versi pertama

Model cloud (Claude API dan lainnya), MCP, subagent, pencarian web, lampiran gambar/dokumen, Projects, Artifacts, Windows/Linux, serta distribusi ke orang lain (tanda tangan dan notarisasi).

## Tahap berikutnya (setelah versi pertama selesai)

MCP, subagent, pencarian web, lampiran gambar/dokumen, dan Artifacts. Masing-masing mendapat desain singkat sendiri. Versi pertama disusun agar tool baru dan jenis isi pesan baru bisa ditambahkan tanpa membongkar loop agent.

## Penanganan kesalahan

- Ollama mati, model hilang, atau memori kurang: pesan jelas di chat dengan tombol coba lagi.
- Model memanggil tool dengan argumen salah: kesalahannya dikembalikan ke model agar bisa memperbaiki.
- Inti Rust berhenti: dijalankan ulang, chat yang tersimpan tetap ada.

## Pengujian

- Inti Rust: `cargo test` dengan server Ollama tiruan, mencakup loop agent, aturan izin, `edit_file`, dan pembacaan skill.
- Shell Swift: build, lalu dicoba langsung.
- Uji ujung ke ujung dengan satu model kecil sungguhan.

## Syarat

- macOS di Apple Silicon (M1 Pro, RAM 32 GB).
- Rust dari SSD (`toolchains/rust/env.sh`), Swift dari Xcode.
- Ollama belum terpasang. Pemasangan dan unduhan model akan diminta izinnya dulu.

## Diserahkan ke pembangun

Versi crate dan library, bentuk pesan JSON antara Swift dan Rust, cara merender Markdown, cara membungkus `.app` (SwiftPM dan skrip), serta warna dan ikon.
