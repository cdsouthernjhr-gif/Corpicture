# Audit V3 (23 Disember 2026)

## Apa yang diperiksa

Repositori, susunan kod, pangkalan data, kontrak data, ujian dan persekitaran binaan. PC Windows dan telefon Android anda **tidak** dapat diperiksa dari sini.

| Bahagian | Keadaan sebelum V3 | Tindakan |
|---|---|---|
| Aplikasi Windows, enjin foto dan video | Berfungsi dan diuji | Dikekalkan |
| Susunan kod | Satu aplikasi dan satu backend | Dipindahkan ke monorepo; sejarah Git dikekalkan |
| Android | Tiada | Aplikasi asas dibina |
| Editor foto, saiz HD/Full HD/4K, preset warna | Tiada | Dibina |
| Preset video, H.265, kadar bingkai, bitrate, lokasi | Tiada | Dibina |
| Anggaran cakera dan RAM sebelum video bermula | Tiada | Dibina |
| Ralat | Mesej sahaja | Kod, punca, cara baiki dan boleh cuba semula |
| Muat turun model | Batal sahaja | Jeda, sambung dan semak checksum |
| Projek | Eksport sahaja | Import, konflik, salinan, cari, susun |
| Pangkalan data | Tiada sandaran | Sandaran harian dan pemulihan |
| Fail projek untuk dua platform | Tiada | Satu format dengan skema dan ujian dua hala |

## Audit perkakasan

- **PC anda: belum diketahui.** Buka aplikasi, pilih **Hardware**, kemudian **Copy report**; atau jalankan `scripts\windows\system_diagnostics.ps1`. Laporan tidak mengandungi nama komputer, nama pengguna atau nombor siri.
- **Telefon anda: belum diketahui.** Buka halaman **Devices** dalam aplikasi Android.
- Intel GPU sebenar belum pernah diuji. Aplikasi menguji GPU sendiri dan kembali kepada CPU jika gagal.

## Perbezaan yang disengajakan daripada susunan V3

| Pelan V3 | Yang dibuat | Sebab |
|---|---|---|
| Banyak pakej kongsi | `shared_core`, `shared_ui`, `database` | Pakej kosong hanya menambah kerja; boleh dipecahkan apabila isinya besar |
| 7 entri menu di bawah pada telefon | 5 di bawah, Devices dan Settings di atas | Tujuh entri terlalu sempit pada telefon. Tablet memaparkan semuanya di tepi |
| Folder `cloud`, `device_bridge` | Belum dicipta | Dicipta bersama kod sebenar, bukan sebagai folder kosong |
