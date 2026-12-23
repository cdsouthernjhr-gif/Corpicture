# Phase 2: Pemulihan foto

> Dokumen sejarah daripada pelan V2.0. Pelan semasa: [ROADMAP](../architecture/ROADMAP.md).

## Ciri

| Ciri | Enjin | Nota |
|---|---|---|
| Baiki kerosakan | LaMa | Pengguna menanda kawasan dengan berus. Piksel lain tidak berubah langsung |
| Cadangkan calar cerah | Pemprosesan imej biasa, bukan AI | Dimatikan secara lalai; pengguna perlu semak dan padam kesilapan |
| Bersihkan | Real-ESRGAN pada saiz asal | Kurangkan bunyi, kabur ringan dan blok JPEG |
| Warnakan | DDColor | Kawalan kekuatan warna dan ton |
| Pulihkan wajah | GFPGAN 1.4 | Pengguna memilih wajah. Wajah di bawah 48 piksel tidak dipilih secara lalai |
| Tukar warna kawasan | Pemprosesan imej biasa, bukan AI | Terang dan bayang kekal; tepi kawasan mengikut tepi dalam foto |
| Pasang model | – | Selepas persetujuan pengguna; SHA-256 disemak; boleh dibuang |

Setiap hasil ialah fail PNG baharu. Komen di dalam fail menyatakan bahawa butiran atau warna itu dijana oleh AI.

## Hasil ukuran

CPU pelayan 4 thread, bukan PC sasaran. Kerosakan dibuat secara buatan supaya jawapan asal diketahui.

| Ujian | AI | Kaedah biasa |
|---|---|---|
| Baiki foto 1024×1024: 14 calar dan penjuru koyak (PSNR dalam kawasan rosak) | 22.8 dB, 50 saat | 16.4 dB (OpenCV) |
| Bersihkan potret (SSIM; asal 0.754) | 0.872 | 0.797 (NLM) |
| Bersihkan kopi (SSIM; asal 0.719) | 0.778 | 0.732 |
| Bersihkan kucing (SSIM; asal 0.795) | 0.829 | 0.791 |

Pengesan calar pada lima foto ujian, tetapan Normal: menemui 67–92% kawasan calar; 43–96% daripada kawasan yang ditanda memang calar. Ia lemah pada tekstur berjalur seperti kayu, dan tidak mencari calar gelap, habuk atau kotoran.

### Wajah: GFPGAN dan CodeFormer

Empat wajah, dirosakkan secara buatan. Identiti ialah skor persamaan daripada model pengecaman wajah (SFace) berbanding foto asal; dua orang berlainan dalam ujian ini mendapat purata 0.15 dan paling tinggi 0.35. Sampel ini kecil.

| | Identiti, rosak ringan | Identiti, rosak teruk | Masa setiap wajah | RAM |
|---|---|---|---|---|
| Foto rosak | 0.94 | 0.54 | | |
| GFPGAN 1.4 | 0.90 | 0.54 | 1.7 s | 1.0 GB |
| CodeFormer (0.7) | 0.88 | 0.54 | 3.7 s | 1.3 GB |
| CodeFormer (1.0) | 0.92 | 0.53 | 3.7 s | 1.3 GB |

Kedua-duanya menjadikan wajah nampak lebih tajam, tetapi tidak memulihkan identiti yang sudah hilang. GFPGAN dipilih kerana lebih laju, lebih ringan dan kurang menghasilkan kedutan palsu. Lesennya mengandungi bahagian bukan komersial, jadi ia untuk kegunaan sendiri sahaja dan fail model tidak disimpan dalam repo.

## Bagaimana LaMa menangani foto besar

LaMa menerima 512×512 sahaja. Kerosakan nipis dibaiki pada resolusi penuh dalam tetingkap 512 piksel, dan 256 piksel di tengah setiap tetingkap digunakan. Lubang yang lebar dibaiki pada resolusi lebih rendah supaya AI nampak konteks yang cukup, jadi isinya lebih lembut.

## Menambah ciri

Tambah modul dengan `run()` dan `ram_bytes()`, kemudian daftarkan dalam `backend/restoreai/tasks.py`.

## Belum ada

- Perbandingan beberapa versi warna serentak; jalankan semula dengan tetapan lain buat masa ini.
- Ujian pada foto lama sebenar dan pada PC sasaran.
