# RestoreAI Studio

Aplikasi Windows untuk memulihkan media lama dengan AI. Semua pemprosesan berlaku pada PC anda; tiada foto dihantar ke mana-mana. Direka untuk RAM 16 GB, grafik Intel dan HDD.

## Status

| Fungsi | Status |
|---|---|
| Besarkan foto 2x, 3x, 4x (AI sebenar) | Berfungsi |
| Projek, baris gilir, batal, sambung semula | Berfungsi |
| Pemeriksaan perkakasan, CPU/Intel GPU automatik | Berfungsi; Intel GPU belum diuji pada perkakasan sebenar |
| Pemulihan, pewarnaan dan wajah | Phase 2 |
| Video, babak, bingkai | Phase 3 |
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

Lihat juga [laporan Phase 0](docs/PHASE0_REPORT.md) dan [nota Phase 1](docs/PHASE1.md).
