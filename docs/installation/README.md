# Pemasangan

## Windows

1. Di GitHub, buka tab **Actions**, pilih larian terkini yang berjaya dan muat turun `installer` (perlu log masuk ke GitHub). Ekstrak ZIP itu.
2. Buka `RestoreAI-Studio-<versi>-Setup.exe`. Pemasang tidak ditandatangani, jadi SmartScreen mungkin memaparkan amaran: pilih *More info → Run anyway*.
3. Pilih folder. Hak pentadbir tidak diperlukan. Untuk HDD yang lebih besar, pilih contohnya `D:\RestoreAI Studio`.

Python dan FFmpeg sudah disertakan. Keperluan: Windows 10 (1809) atau 11 64-bit, RAM 8 GB (16 GB dicadangkan) dan 10 GB ruang kosong.

**Kemas kini:** jalankan pemasang baharu; aplikasi yang terbuka ditutup dan projek kekal. Jangan kemas kini semasa kerja sedang berjalan: kerja itu terhenti dan perlu disambung.

**Nyahpasang:** Windows *Settings → Apps*. Projek, hasil dan model kekal dalam `%LOCALAPPDATA%\RestoreAI`; padam folder itu sendiri jika tidak diperlukan.

**Tanpa pemasang:** muat turun `RestoreAI-Studio-Windows`, ekstrak keseluruhannya dan buka `restoreai_studio.exe`.

## Android

1. Muat turun `RestoreAI-Studio-Android` daripada larian yang sama dan ekstrak.
2. Salin `RestoreAI-Studio-<versi>-arm64-v8a.apk` ke telefon (`armeabi-v7a` untuk telefon 32-bit lama, `x86_64` untuk emulator) dan buka. Android akan meminta kebenaran untuk memasang daripada sumber ini.

Keperluan: Android 10 atau lebih baharu. Pembesaran dan bunyi memerlukan kira-kira 250 MB RAM kosong, pembaikan 700 MB dan pewarnaan 1.3 GB.

**Penting:** sehingga anda membuat [kunci sendiri](../release/README.md), setiap binaan mempunyai kunci berbeza. Versi baharu tidak boleh dipasang di atas yang lama, dan menyahpasang **memadam projek serta salinan media dalam aplikasi**. Eksport dahulu apa yang anda perlukan.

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
| `scripts\windows\build_installer.ps1` | Bina pemasang |
| `scripts\android\build_android.ps1` | Bina APK dan AAB |
| `scripts\android\create_key.ps1` | Buat kunci tandatangan Android anda |
| `scripts\windows\run_restoreai.ps1` | Buka aplikasi |
| `scripts\windows\clean_temp.ps1` | Padam fail sementara yang tidak diperlukan |
| `scripts\android\check_android_environment.ps1` | Semak alat Android |

Jalankan dengan `powershell -ExecutionPolicy Bypass -File <skrip>`.

Ujian: `python -m pytest tests`; `flutter test` dalam `apps/windows` dan `apps/android`; `dart test` dalam `packages/shared_core`; `apps/android/android/gradlew -p android_engine test` untuk enjin Android tanpa telefon (selepas `flutter build apk` sekali). `PYTHON=<python> bash tests/bridge_pc.sh apps/android/android/gradlew -p android_engine test` menguji juga sambungan telefon ke enjin Windows sebenar.

`python tests/acceptance.py reports/acceptance --long 10` mengukur hasil dengan media sebenar, lihat [laporan ujian](../testing/README.md). `tests\installer_smoke.ps1` memasang, mengemas kini dan menyahpasang pemasang; jalankannya hanya pada PC ujian.
