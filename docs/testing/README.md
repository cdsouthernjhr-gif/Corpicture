# Laporan ujian, versi 0.9.0

## Di mana diuji

| Tempat | Apa |
|---|---|
| CI Windows Server 2025, AMD EPYC, 4 teras, 16 GB | Enjin, pemasang, aplikasi, media sebenar |
| Emulator Android 14 x86_64, 4 GB | Aplikasi, AI pada telefon, PC jauh, Cloud |
| Linux, Intel Xeon 2.3 GHz, 4 teras, 16 GB | Enjin, media sebenar, GFPGAN, pelayan Cloud |

**Pada PC sebenar pengguna (Windows, Dell):** aplikasi dipasang, dibuka dan boleh mewarna foto; AI color memberi hasil kelabu pada satu foto. Punca ditemui dan dibaiki dalam 0.9.2 menggunakan salinan foto itu; pengguna mengesahkan foto itu berwarna dalam 0.9.3, tetapi pudar. Add color mengambil 62–74 s pada PC itu.

**Belum pernah diuji:** kerja lain pada PC itu, HDD, Windows 10/11 edisi biasa, Intel GPU, telefon sebenar, suhu dan bateri sebenar, Wi-Fi rumah, dan pelayan di internet. Mesin CI menggunakan SSD dan pemproses pelayan, jadi PC anda mungkin lebih perlahan.

## Media sebenar pada Windows

Diukur oleh `tests/acceptance.py`, 26 daripada 26 lulus. Sampel ialah fail awam daripada projek lain, dimuat turun semasa ujian. *RAM* ialah puncak proses kerja.

| Ujian | Keputusan | Masa | RAM |
|---|---|---|---|
| Retakan dilukis pada 2 foto, dicari automatik | 93% ditemui; 90% tanda betul | – | – |
| Foto lama bercalar (3 foto), calar dicari automatik | 4–10% foto ditanda dan dibaiki; piksel lain tidak berubah | 4–26 s | 765 MB |
| Baiki calar dengan berus, dibandingkan dengan foto asal | Ralat turun dari 8.9 ke 21.6 dB PSNR | 34 s | 765 MB |
| Foto 500×348 mampat, dibesarkan 2x | Ketajaman tepi 11.4 → 33.4 (asal 34.3) | 7 s | 123 MB |
| Foto pudar, imbangan warna | Condong warna 39.9 → 16.0 | 0.1 s | 67 MB |
| Imbasan filem negatif yang hilang lapisan biru (2 imbasan sebenar, Linux) | Lapisan dikesan; baju kuning menjadi putih; habuk dan serat hilang; garisan hanya berkurang; dinilai dengan mata | pratonton 0.4–1.2 s | – |
| Lapisan hilang disalah kesan pada foto biasa (193 foto) | 3 | – | – |
| Foto hitam putih diwarnakan (2 foto) | Kecerahan asal kekal | 3 s, sejak 0.9.2 kira-kira 4 kali lebih lama | 1.1 GB |
| Filem 320×240 berhingar ke 640×480, 8 s | Kelipan kawasan diam 0.25 → 0.10; semua bingkai kekal | 2 s | 43 MB |
| Filem dengan bunyi, bunyi dibersihkan, H.265 | Bunyi beralih 0.0 ms | 4 s | 207 MB |
| Beberapa babak, kadar bingkai digandakan | Kedua-dua potongan sebenar ditemui; satu atau dua tambahan | 16 s | 51 MB |
| Filem 80 s, 768×576 | 795 daripada 795 bingkai | 8 s | 42 MB |
| Filem hitam putih 3 s diwarnakan | Tiada lompatan warna antara bingkai | 56 s | 1.3 GB |
| **Filem 10 minit**, 320×240 | 17,982 bingkai; memori tidak membesar mengikut panjang | 125 s | 45 MB |
| Suara dalam bunyi latar kuat | Suara di atas hingar 6.0 → 19.7 dB | 0.4 s | 206 MB |
| Suara dengan desis; dengung; kedua-duanya | +12.9; +15.5; +13.2 dB | 0.3 s | 50 MB |
| Suara yang sudah bersih | Hampir tidak berubah (beza 40.6 dB di bawah suara) | 0.4 s | 206 MB |
| MP3, M4A, FLAC masuk dan keluar | Panjang sama, tiada bunyi terpotong | <1 s | 206 MB |
| Fail sementara dan fail asal | 0 GB tinggal; fail asal tidak berubah | | |

Desis dan dengung ditambah pada rakaman suara sebenar supaya hasilnya boleh dikira. Penggunaan CPU purata 30–90%.

Wajah (GFPGAN), pada Linux sahaja: 2 wajah ditemui, ketajaman 8.3 → 12.6, keserupaan dengan wajah asal 0.96 SSIM, 4 s.

## Pengesanan calar: lama dan baharu

Retakan bengkok dan bercabang dilukis pada lima foto yang elok, jadi tempat sebenarnya diketahui. Tetapan *Normal*.

| | Kaedah lama | Rangkaian kecil baharu |
|---|---|---|
| Retakan yang ditemui | 45% | 90% |
| Tanda yang betul | 72% | 83% |
| Foto elok yang tersilap ditanda | 1.6% | 0.6% |

Retakan ini dilukis oleh program, walaupun bukan program yang melatih rangkaian itu. Retakan sebenar lebih pelbagai, jadi jangkakan hasil yang lebih rendah. Tetapan dan saiz kerja dipilih dengan foto yang sama. Pada PC ujian pengesanan mengambil kira-kira 1 saat dan 375 MB RAM.

## Apa yang dilihat dengan mata

- **Calar automatik** kini membuang kebanyakan retakan pada tiga foto lama. Yang masih terlepas: retakan halus dan pudar, sebahagian calar lebar dan tompok permukaan yang tertanggal. Ia juga boleh menanda kain cerah, kolar, reben dan kening. Semak tanda sebelum memproses: padam yang salah dan tambah dengan berus.
- Untuk retakan nipis dan lurus, tampalan biasa memberi PSNR lebih tinggi sedikit (22.6 dB) daripada AI (21.6 dB). AI tidak semestinya lebih tepat.
- Foto yang dibesarkan kelihatan lebih tajam, tetapi AI mereka butiran. Dari segi keserupaan dengan foto asal ia sedikit di bawah pembesaran biasa (0.754 berbanding 0.778 SSIM).
- Warna munasabah tetapi hanya tekaan: rumput hijau menjadi hijau kebiruan, topi putih menjadi krim.
- Hingar rumput dan butiran halus menjadi lebih lembut apabila hingar video dibuang.

## Pemasang dan aplikasi

| Ujian | Status |
|---|---|
| Pasang tanpa hak pentadbir ke folder dengan ruang dan aksen; buka | VERIFIED, CI Windows (31 s, 587 MB) |
| Kemas kini semasa aplikasi terbuka; fail program lama dibuang | VERIFIED, CI Windows |
| Nyahpasang; projek kekal | VERIFIED, CI Windows |
| APK keluaran dibuka dalam emulator; kebenaran dan ONNX Runtime | VERIFIED, emulator Android 14 |
| APK dan AAB ditandatangani dengan kunci sendiri | VERIFIED dalam CI dengan kunci sementara |
| Draf keluaran GitHub daripada tag | IMPLEMENTED; belum dijalankan kerana memerlukan kunci anda |

## Peranti

| Ujian V3 | Status |
|---|---|
| Windows sendiri; Android sendiri; luar talian | VERIFIED (CI Windows; emulator) |
| Android ke Windows, dan hasil kembali ke telefon | VERIFIED, emulator dengan enjin sebenar pada Linux |
| Windows ke Android | Fail projek boleh dibawa dan dibuka. PC tidak boleh memulakan kerja pada telefon |
| Rangkaian terputus, sambung semula | TESTED, dengan rangkaian yang sengaja diputuskan |
| Cloud | TESTED, pelayan sebenar dalam proses dan kontena; belum di internet |

## Isu yang belum selesai

1. Semua yang disenaraikan di bawah *Belum pernah diuji*.
2. Calar automatik masih memerlukan semakan pengguna (lihat di atas), dan belum ada pada Android.
3. Pemasang tidak ditandatangani, jadi SmartScreen memberi amaran.
4. Penyegerakan projek dan pengedaran model melalui Cloud belum dibina.

## Uji pada PC anda

Selepas memasang: buka *Hardware* dan catat pemproses, GPU dan hasil ujian AI; besarkan satu foto; bersihkan satu video pendek; kemudian pasangkan telefon. Fail log berada dalam `%LOCALAPPDATA%\RestoreAI\logs`.
