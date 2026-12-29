# ThinkU: browser model Hugging Face dan Setting baru

## Browser model (Setting → Model → Jelajahi Hugging Face)
- `core/src/hub.rs` memakai API publik Hugging Face tanpa akun: pencarian dengan `apps=ollama`, urutan tren,
  unduhan, atau suka, filter gambar, dan halaman berikutnya lewat `cursor`. Model yang bukan untuk chat dibuang.
- "Muat di Mac ini" membatasi jumlah parameter dari RAM: `(75% RAM − 1,5 GB) / 0,6 GB` per miliar parameter.
  Itu perkiraan; konteks panjang memakai RAM tambahan. Filter diabaikan kalau yang dicari `pemilik/nama` atau alamat.
- Daftar ukuran dari `/api/models/{id}?blobs=true`, ditambah manifest `latest` yang juga dipakai Ollama. Manifest
  itu memberi ukuran bagian gambar, dan alasan kalau model tidak bisa diunduh: berkas terpecah (belum didukung
  Ollama) atau butuh izin pemilik (ThinkU belum punya login Hugging Face).
- Setiap baris hasil pencarian menampilkan ukuran yang disarankan dan rentang terkecil–terbesar, diambil saat baris
  terlihat (paling banyak enam sekaligus). `gguf.totalFileSize` dari API tidak dipakai: isinya hanya file pertama.
- Label ukuran diambil dari nama file. Kalau tidak dikenali atau ganda, nama file lengkap dipakai.
- Unduhan lewat Ollama dengan nama `hf.co/{id}:{label}`. Beberapa bisa berjalan bersamaan, bisa dibatalkan, dan
  dilanjutkan dari bagian terakhir. Progres dijumlahkan dari semua bagian.

## Setting
Bilah samping (Server, Model, Skill, MCP) dengan ringkasan status, kartu dengan komponen bersama di
`SettingsComponents.swift`, dan bilah "Terapkan" yang muncul hanya kalau setelan server berubah. Pintasan ⌘,.
Lembar "Tambah model" lama dihapus; menu model di kotak pesan membuka browser ini.
