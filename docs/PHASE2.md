# Phase 2: Pemulihan foto

## Ciri

| Ciri | Enjin | Nota |
|---|---|---|
| Baiki kerosakan | LaMa | Pengguna menanda kawasan dengan berus. Piksel lain tidak berubah langsung |
| Cadangkan calar cerah | Pemprosesan imej biasa, bukan AI | Dimatikan secara lalai; pengguna perlu semak dan padam kesilapan |
| Bersihkan | Real-ESRGAN pada saiz asal | Kurangkan bunyi, kabur ringan dan blok JPEG |
| Warnakan | DDColor | Kawalan kekuatan warna dan ton |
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

## Bagaimana LaMa menangani foto besar

LaMa menerima 512×512 sahaja. Kerosakan nipis dibaiki pada resolusi penuh dalam tetingkap 512 piksel, dan 256 piksel di tengah setiap tetingkap digunakan. Lubang yang lebar dibaiki pada resolusi lebih rendah supaya AI nampak konteks yang cukup, jadi isinya lebih lembut.

## Menambah ciri

Tambah modul dengan `run()` dan `ram_bytes()`, kemudian daftarkan dalam `backend/restoreai/tasks.py`.

## Belum ada

- Pemulihan wajah (GFPGAN atau CodeFormer).
- Pembetulan warna bagi kawasan tertentu.
- Perbandingan beberapa versi warna serentak; jalankan semula dengan tetapan lain buat masa ini.
- Ujian pada foto lama sebenar dan pada PC sasaran.
