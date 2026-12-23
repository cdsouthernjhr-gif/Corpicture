# RestoreAI Studio

Aplikasi Windows untuk memulihkan media lama dengan AI. Semua pemprosesan berlaku pada PC anda; tiada foto dihantar ke mana-mana. Internet hanya digunakan apabila anda memilih untuk memuat turun model. Direka untuk RAM 16 GB, grafik Intel dan HDD.

## Status

| Fungsi | Status |
|---|---|
| Besarkan foto 2x, 3x, 4x (AI sebenar) | Berfungsi |
| Baiki calar, koyak dan lubang dengan berus (LaMa) | Berfungsi selepas model 93 MB dimuat turun |
| Bersihkan bunyi, kabur ringan dan blok JPEG | Berfungsi |
| Warnakan foto hitam putih (DDColor) | Berfungsi selepas model 135 MB dimuat turun; warna ialah anggaran |
| Video: kurangkan bunyi, kelipan, goyangan dan warna pudar; tajamkan; tukar saiz | Berfungsi, laju |
| Video: bina semula butiran dan warnakan dengan AI | Berfungsi, sangat perlahan; gunakan pada babak terpilih |
| Editor babak dan editor bingkai | Berfungsi |
| Projek, baris gilir, batal, sambung semula | Berfungsi |
| Pemeriksaan perkakasan, CPU/Intel GPU automatik | Berfungsi; Intel GPU belum diuji pada perkakasan sebenar |
| Pemulihan wajah (GFPGAN) | Berfungsi selepas model 340 MB dimuat turun; wajah yang sangat kabur boleh menjadi orang lain |
| Tukar warna kawasan dengan berus | Berfungsi |
| Audio | Phase 4 |
| Cloud pilihan | Phase 5 |
| Pemasang Windows | Phase 7 |

## Guna aplikasi

1. Muat turun `RestoreAI-Studio-Windows` daripada larian CI terkini di tab **Actions**. Anda perlu log masuk ke GitHub.
2. Ekstrak keseluruhan ZIP ke folder biasa, contohnya `D:\RestoreAI`.
3. Buka `restoreai_studio.exe`.

Python sudah disertakan. Aplikasi ini belum ditandatangani secara digital, jadi Windows mungkin memaparkan amaran SmartScreen.

Data aplikasi, termasuk hasil, disimpan dalam `%LOCALAPPDATA%\RestoreAI`. Folder hasil dan folder sementara boleh ditukar dalam Settings. Foto asal hanya dibaca dan tidak pernah diubah.

## Pembangunan

| Skrip | Tujuan |
|---|---|
| `scripts\hardware_report.ps1` | Laporan perkakasan; tidak memasang apa-apa |
| `scripts\verify_environment.ps1` | Uji AI pada CPU dan Intel GPU |
| `scripts\setup_windows.ps1` | Semak PC dan pasang pakej Python |
| `scripts\build_windows.ps1` | Bina `dist\RestoreAI` |
| `scripts\run_restoreai.ps1` | Buka aplikasi |
| `scripts\clean_temp.ps1` | Padam fail sementara yang tidak diperlukan |

Jalankan skrip dengan `powershell -ExecutionPolicy Bypass -File <skrip>`.

Ujian: `python -m pytest tests` untuk backend, dan `flutter test` dalam folder `app` untuk antara muka.

Lihat juga [laporan Phase 0](docs/PHASE0_REPORT.md), [nota Phase 1](docs/PHASE1.md), [nota Phase 2](docs/PHASE2.md) dan [nota Phase 3](docs/PHASE3.md).
