# Pindah folder model

Setting → Model → Terpasang → **Pindahkan…** memindahkan `blobs/`, `manifests/`, `manifests-v2/` (symlink), dan `metadata/` ke folder pilihan pengguna.
File lain di folder lama tidak disentuh.

- Ollama milik ThinkU dihentikan dulu, lalu dijalankan lagi setelahnya.
- Di disk yang sama file di-hard link (instan); antar disk disalin, setelah ruang kosong diperiksa.
- Setelan baru disimpan hanya setelah semua file ada, baru yang lama dihapus. Batal, gagal, atau ThinkU ditutup:
  folder lama utuh dan salinan yang dibuat dihapus. Kalau ThinkU mati paksa, sisa salinan dipakai atau ditimpa saat diulang.
- Folder tujuan yang sudah berisi model digabung; daftar model (manifest) yang berbeda dibiarkan di kedua tempat.
- Ditolak kalau ada unduhan atau chat berjalan, ada Ollama lain di port itu, atau folder tujuan berada di dalam
  (atau membungkus) folder lama.
- Isi salinan diperiksa lewat ukurannya, bukan SHA-256 (di disk lambat itu menggandakan waktu).
