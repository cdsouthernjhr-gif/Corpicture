# Pelan dan status

`VERIFIED` hanya digunakan apabila ujian sebenar telah lulus. Ruangan terakhir menyatakan **di mana**. Tiada apa-apa yang telah disahkan pada PC atau telefon anda.

| Phase | Kandungan | Status |
|---|---|---|
| 0 | Audit | IMPLEMENTED; audit PC sebenar menunggu laporan anda |
| 1 | Asas dan aplikasi Android | VERIFIED dalam CI Windows dan emulator Android 14 |
| 2 | Enjin AI Windows | VERIFIED dalam CI Windows |
| 3 | Foto Windows | VERIFIED dalam CI Windows |
| 4 | Video Windows | VERIFIED dalam CI Windows |
| 5 | Audio Windows | VERIFIED dalam CI Windows; main balik hanya TESTED pada Linux |
| 6 | AI pada Android | VERIFIED dalam emulator Android 14; telefon sebenar belum diuji |
| 7 | Device Bridge | VERIFIED antara emulator Android 14 dan enjin Windows yang berjalan pada Linux; Wi-Fi dan PC sebenar belum diuji |
| 8 | Smart Processing Router | VERIFIED dalam emulator Android 14 |
| 9 | Cloud Adapter | TESTED dengan pelayan sebenar dalam proses dan kontena, dari Linux dan emulator Android 14. Belum pernah dengan pelayan di internet |
| 10 | Ujian dan keluaran | Pemasang VERIFIED dalam CI Windows; APK dan AAB bertandatangan VERIFIED dalam CI dengan kunci sementara. Keluaran pertama menunggu kunci Android anda dan ujian pada PC serta telefon anda. [Laporan](../testing/README.md) |

## Modul

| Modul | Status | Diuji di mana |
|---|---|---|
| Projek, import, eksport, sandaran | VERIFIED | Windows CI, emulator Android 14 |
| Pengurus model: muat turun, jeda, sambung, semak, padam | VERIFIED | Windows CI, dengan muat turun sebenar LaMa dan DDColor |
| Pembesaran foto dan saiz sasaran | VERIFIED | Windows CI |
| Pembaikan calar (LaMa), warna (DDColor) | VERIFIED | Windows CI |
| Wajah (GFPGAN) | TESTED | Linux sahaja, dengan model sebenar |
| Editor foto | VERIFIED | Windows CI; dipandu dengan tetikus pada Linux |
| Video: penapis, babak, bingkai, eksport H.264/H.265 | VERIFIED | Windows CI |
| Audio: bunyi latar, dengung, desis, klik, kelantangan, eksport | VERIFIED | Windows CI |
| Audio: main balik dan pertukaran A/B | TESTED | Linux dengan peranti bunyi maya. Belum pernah pada Windows, kerana mesin CI tiada peranti bunyi |
| Bunyi dibersihkan dalam video | VERIFIED | Windows CI |
| Intel GPU (DirectML) | IMPLEMENTED | Belum pernah pada Intel GPU sebenar |
| Android: projek, media, fakta peranti | VERIFIED | Emulator Android 14 (x86_64). Pemilih fail sistem dan telefon sebenar belum diuji |
| Android: AI foto dan bunyi pada telefon, kerja latar belakang, muat turun model | VERIFIED | Emulator Android 14, dengan LaMa dan DDColor sebenar |
| Device Bridge: pasangan, token, penghantaran bersambung, kerja jauh | VERIFIED | Emulator Android 14 dengan enjin sebenar pada Linux; bahagian PC juga dalam Windows CI. Wi-Fi sebenar dan imbasan QR dengan kamera belum diuji |
| Smart Processing Router | VERIFIED | Emulator Android 14, termasuk ukuran laju telefon |
| Cloud: penyedia, persetujuan, barisan, had, anggaran kos, pemadaman | TESTED | Linux, kontena Docker, Windows CI dan emulator Android 14, semuanya pada mesin yang sama dengan pelayan. Pelayan di internet belum diuji |
| Cloud: penyegerakan projek, pengedaran model, bil | NOT STARTED | – |

## Syarat siap bagi phase seterusnya

- **6 Android:** pembesaran foto dengan ONNX Runtime di latar belakang, berhenti apabila panas atau bateri rendah, diukur pada telefon sebenar.
- **7 Device Bridge:** pasangan QR, sambung semula selepas Wi-Fi terputus, token dibatalkan berhenti serta-merta.
- **8 Router:** setiap cadangan mempunyai sebab yang boleh dibaca dan boleh ditukar.
- **9 Cloud:** VERIFIED hanya selepas diuji pada pelayan sebenar di internet yang anda pilih.
- **10 Keluaran:** APK dan AAB dengan kunci anda sendiri, dan ujian pada PC dan telefon sebenar.
