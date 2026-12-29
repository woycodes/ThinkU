# ThinkU: effort, panel kode, lampiran, MCP, subagent, pencarian web

## Effort
Low, Medium, High, Extra, Max mengatur tiga hal: `reasoning_effort` ke Ollama (Extra dikirim sebagai `high`),
instruksi di prompt sistem, dan batas langkah (10/25/50/100/200). Kebanyakan model lokal tidak punya tingkat
berpikir sendiri, jadi instruksi yang paling berperan. Terukur sekali di qwen3:4b untuk satu soal hitungan:
Low 638 token, Max lebih dari 1.500 (terpotong batas ukur).

## Tampilan
- Riwayat: cabang = folder kerja, ranting = judul chat, terbaru di atas. Chat tanpa folder ada di "Tanpa folder".
- Tombol salin di bawah prompt dan jawaban. Proses berpikir bisa dilipat per jawaban, atau disembunyikan
  seluruhnya di menu effort; saat bekerja tetap ada satu baris status.
- Panel kanan (⇧⌘\): Artifacts, Perubahan (diff dari edit AI), dan File (isi folder kerja).

## Artifacts
Blok kode HTML/SVG, serta markdown dan kode ≥15 baris, tampil sebagai kartu yang dibuka di panel. Pratinjau
memakai WKWebView tanpa penyimpanan dan dengan aturan yang memblokir semua akses jaringan; bila aturan gagal
dimuat, tidak ada yang ditampilkan. Tautan dibuka di browser.

## Lampiran
App mengubah gambar menjadi PNG/JPEG maksimum 1568 px dan dokumen (PDF, docx, doc, rtf, odt, teks) menjadi teks.
Inti menyimpannya di `attachments/<chat>/` dan menghapusnya bersama chat. Gambar hanya bisa dikirim ke model
yang mendukungnya. Dokumen dipotong pada sekitar 2 karakter per token konteks.

## MCP
Format `mcpServers` yang umum, perintah lokal atau alamat http(s) dengan header; belum ada login OAuth.
Disimpan di `settings.json` dan config ocd (keduanya 0600), bukan di environment, karena environment diwarisi
setiap perintah yang dijalankan agent. Semua alat MCP minta izin tiap kali. ocd mendapat PATH dari login shell
supaya `npx` dan sejenisnya ditemukan.

## Subagent
Selalu berjalan di latar dan melapor ke agent utama; giliran baru selesai setelah semua laporan diproses.
Izinnya salinan izin agent utama, dan permintaannya muncul di kartu yang sama. Kedalaman satu tingkat.
Saat Stop, sesi ocd dihapus: subagent yang hanya diinterupsi tetap melapor dan membangunkan agent utama.
Pesan berikutnya memulai sesi baru dari riwayat ThinkU.

## Pencarian web
Penyedianya Exa (tanpa kunci). Kata kunci ditampilkan dan dimintakan izin sebelum dikirim.
