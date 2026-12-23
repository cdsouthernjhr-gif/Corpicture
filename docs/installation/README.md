# Pemasangan

## Windows

1. Di GitHub, buka tab **Actions**, pilih larian terkini yang berjaya dan muat turun `RestoreAI-Studio-Windows`. Anda perlu log masuk ke GitHub.
2. Ekstrak keseluruhan ZIP ke folder biasa, contohnya `D:\RestoreAI`.
3. Buka `restoreai_studio.exe`. Aplikasi belum ditandatangani, jadi SmartScreen mungkin memaparkan amaran.

Python dan FFmpeg sudah disertakan. Keperluan: Windows 10 atau 11 64-bit, RAM 8 GB (16 GB dicadangkan) dan 10 GB ruang kosong.

## Android

1. Muat turun `RestoreAI-Studio-Android` daripada larian yang sama dan ekstrak.
2. Salin `app-arm64-v8a-release.apk` ke telefon (`armeabi-v7a` untuk telefon 32-bit lama, `x86_64` untuk emulator) dan buka. Android akan meminta kebenaran untuk memasang daripada sumber ini.

Keperluan: Android 10 atau lebih baharu. Pembesaran dan bunyi memerlukan kira-kira 250 MB RAM kosong, pembaikan 700 MB dan pewarnaan 1.3 GB. APK ini ditandatangani dengan kunci ujian. Versi dengan kunci lain perlu dinyahpasang dahulu, dan **itu memadam projek serta salinan media dalam aplikasi**. Eksport dahulu apa yang anda perlukan.

## Sambungan telefon dan PC

Tiada pemasangan tambahan. Hidupkan **Device Bridge** pada PC dan pasangkan telefon, lihat [panduan pengguna](../user_guide/README.md). Aplikasi menggunakan port 47653 (TCP dan UDP) dalam rangkaian anda sahaja. **Jangan buka port ini pada router.** Untuk guna dari luar rumah, gunakan VPN ke rangkaian rumah anda sendiri.

## Membina sendiri

| Skrip | Tujuan |
|---|---|
| `scripts\windows\check_dependencies.ps1` | Senaraikan apa yang ada dan tiada |
| `scripts\windows\system_diagnostics.ps1` | Laporan perkakasan |
| `scripts\windows\setup_environment.ps1` | Semak PC dan pasang pakej Python |
| `scripts\windows\verify_environment.ps1` | Uji AI pada CPU dan Intel GPU |
| `scripts\windows\build_windows.ps1` | Bina `dist\RestoreAI` |
| `scripts\windows\run_restoreai.ps1` | Buka aplikasi |
| `scripts\windows\clean_temp.ps1` | Padam fail sementara yang tidak diperlukan |
| `scripts\android\check_android_environment.ps1` | Semak alat Android |

Jalankan dengan `powershell -ExecutionPolicy Bypass -File <skrip>`.

Ujian: `python -m pytest tests`; `flutter test` dalam `apps/windows` dan `apps/android`; `dart test` dalam `packages/shared_core`; `apps/android/android/gradlew -p android_engine test` untuk enjin Android tanpa telefon (selepas `flutter build apk` sekali). `PYTHON=<python> bash tests/bridge_pc.sh apps/android/android/gradlew -p android_engine test` menguji juga sambungan telefon ke enjin Windows sebenar.
