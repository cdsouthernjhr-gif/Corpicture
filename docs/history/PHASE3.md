# Phase 3: Pemulihan video

> Dokumen sejarah daripada pelan V2.0. Pelan semasa: [ROADMAP](../architecture/ROADMAP.md).

## Cara ia berfungsi

1. Apabila video ditambah, aplikasi membacanya sekali dalam saiz kecil untuk mencari babak.
2. Setiap bingkai mempunyai satu nombor tetap: bingkai n ialah gambar pada masa n / fps. Ini juga berlaku untuk video berkadar bingkai berubah, jadi bunyi kekal selari.
3. Babak diproses satu bingkai pada satu masa, dalam bahagian 60 bingkai (AI) atau 750 bingkai (tanpa AI). Video tidak pernah dimuatkan sepenuhnya ke dalam RAM dan bingkai tidak disimpan ke HDD.
4. Bahagian yang siap disimpan. Selepas jeda, ranap atau bekalan elektrik terputus, hanya bahagian yang belum siap dibuat semula.
5. Bahagian digabungkan tanpa pengekodan semula, bunyi ditambah, dan bilangan bingkai disemak sebelum fail disimpan.

Tahap warna pudar, kelipan dan laluan kamera diukur bagi seluruh babak dahulu, supaya tiada perubahan mendadak antara bahagian.

## Ciri

| Ciri | Kaedah |
|---|---|
| Bunyi, blok mampatan, ketajaman | Penapis FFmpeg |
| Warna pudar, kelipan, kecerahan, kontras, warna, goyangan | OpenCV |
| Bina semula butiran, besarkan sehingga 4K | Real-ESRGAN; AI, sangat perlahan |
| Warnakan video hitam putih | DDColor setiap 4 bingkai; warna bergerak bersama gambar supaya tidak berkelip |
| Gandakan kadar bingkai | Aliran optik OpenCV; gerakan pantas boleh kelihatan kabur |
| Editor babak | Garis masa, pilih, tinggalkan, tetapan sendiri, pecah, gabung, simpan babak terpilih sahaja |
| Editor bingkai | Baiki satu bingkai dengan alat foto; bina semula sehingga 12 bingkai rosak daripada jirannya |

## Ukuran

CPU pelayan 4 thread, bukan PC sasaran. Klip sebenar dirosakkan secara buatan.

| Ujian | Kelajuan | Puncak RAM | Kesamaan dengan asal (SSIM) |
|---|---|---|---|
| Penapis biasa, 480×352 | 0.01 s/bingkai | 175 MB | 0.42 → 0.55 |
| Semua penapis dan penstabil, 768×576 | 85 bingkai/s | – | – |
| Bina semula butiran, 480×352 | 3.2 s/bingkai | 296 MB | 0.39 → 0.60 |
| Warnakan, 480×352 | 0.4 s/bingkai | 1.3 GB | – |

Pada kelajuan itu, seminit video 24 fps mengambil kira-kira 77 minit dengan "Rebuild detail". Butang Preview mengukur masa sebenar pada PC pengguna.

Video 10 minit (480×360, 15,000 bingkai) dengan penapis biasa: 61 saat, puncak RAM 56 MB.

## Had

- Pudar beransur (fade/dissolve) antara babak tidak dikesan sebagai potongan. Pecahkan babak secara manual.
- Sesetengah fail lama memberi gambar rosak jika dibaca dari tengah. Aplikasi mengujinya dan membaca dari awal jika perlu; ini betul tetapi perlahan untuk video panjang.
- Video HDR diproses tanpa penukaran warna khas, jadi warnanya kelihatan pudar.
- Hasil sentiasa MP4 (H.264) dengan satu trek bunyi. Sari kata tidak disalin.
- Tiada main balik video di dalam aplikasi; buka hasil dengan pemain video biasa.
- "Rebuild detail" memproses setiap bingkai secara berasingan, jadi tekstur halus mungkin bergetar sedikit.
- FFmpeg yang disertakan (pakej `imageio-ffmpeg`) berlesen GPL. Ini perlu diambil kira jika aplikasi diedarkan kepada orang lain.
