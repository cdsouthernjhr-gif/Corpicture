# Phase 1: Asas aplikasi

> Dokumen sejarah daripada pelan V2.0. Pelan semasa: [ROADMAP](../architecture/ROADMAP.md).

## Bagaimana ia berfungsi

| Bahagian | Fail | Tugas |
|---|---|---|
| Aplikasi | `app/lib` | Antara muka; memulakan backend dan memaparkan keadaannya |
| Server | `backend/restoreai/server.py`, `api.py` | API pada 127.0.0.1 sahaja |
| Baris gilir | `jobs.py` | Satu kerja pada satu masa; batal, sambung semula, GPU ke CPU |
| Pekerja AI | `worker.py`, `upscale.py` | Proses berasingan; imej diproses dalam tile |
| Storan sementara | `storage.py` | Satu folder setiap kerja, had saiz, semakan ruang kosong |
| Pangkalan data | `db.py` | SQLite, 12 jadual |
| Perkakasan | `hardware.py`, `inference_probe.py` | Laporan PC dan ujian provider |

## Keputusan reka bentuk

- **Keselamatan API:** token rawak baharu setiap kali aplikasi dibuka. Laman web dan program lain tidak boleh menggunakan API tanpa token itu.
- **Aplikasi ditutup atau ranap:** backend dan pekerja AI berhenti sendiri dalam beberapa saat (mereka memantau ID proses induk). Kerja ditanda `interrupted` dan boleh disambung dari tile terakhir yang disimpan (setiap 5 saat).
- **GPU gagal:** kerja diteruskan pada CPU dan sebabnya dipaparkan.
- **Hasil tidak pernah menimpa fail:** nama baharu dipilih jika nama itu sudah ada.
- **RAM:** kerja ditolak dengan penjelasan jika anggarannya melebihi had atau RAM yang kosong. Pekerja juga berhenti jika had dilampaui.

## Had semasa

- Intel GPU belum diuji pada PC sebenar.
- Penggunaan GPU belum dipaparkan.
- Hasil disimpan sebagai PNG sahaja. Metadata (EXIF) dan ketelusan tidak disalin.
- Seret dan lepas fail belum ada.
- Jadual babak, bingkai dan cloud sudah wujud tetapi belum digunakan.
- Model dipasang dari dalam aplikasi, jadi `download_models.ps1` tidak diperlukan.
