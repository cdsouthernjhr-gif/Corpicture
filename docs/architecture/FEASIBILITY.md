# Kajian kebolehlaksanaan

"Diuji" bermaksud model itu benar-benar dijalankan. Yang lain ialah penilaian daripada saiz dan RAM yang diukur pada CPU Linux; ia bukan hasil ujian Android. Kelajuan pada telefon sebenar **belum diukur**.

| Fungsi | Model | Windows CPU 16 GB | Android | Cloud |
|---|---|---|---|---|
| Besarkan dan bersihkan foto | Real-ESRGAN general x4v3, 5 MB | Diuji | Dibina; ~250 MB RAM | Tidak perlu |
| Besarkan foto, kualiti lebih tinggi | Real-ESRGAN x4plus, 67 MB | Boleh, 2–3 minit bagi foto 1 MP; berat sebenar belum diuji | Terlalu perlahan untuk kebanyakan telefon | Sesuai |
| Calar dan koyak | LaMa, 93 MB, ~900 MB RAM | Diuji | Dibina; model sahaja ~540 MB RAM | Sesuai |
| Warna | DDColor tiny, 135 MB, ~1.5 GB RAM | Diuji | Dibina; model sahaja ~1.25 GB RAM, jadi telefon 4 GB mungkin tidak mampu | Sesuai |
| Wajah | GFPGAN 1.4, 340 MB | Diuji | Tidak dicadangkan | Perlu semakan lesen |
| Video, penapis biasa | FFmpeg dan OpenCV | Diuji, lebih laju daripada masa main bagi video kecil | Belum; hanya bunyi video | Tidak perlu |
| Video, AI setiap bingkai | general x4v3 | Diuji; 1 minit video mengambil masa berjam-jam | Tidak dicadangkan; bateri dan haba | **Pilihan terbaik** |
| Tambah bingkai | Penapis FFmpeg | Diuji; pergerakan pantas boleh kabur | Tidak dirancang | Model khas mungkin |
| Bunyi pertuturan | DeepFilterNet3, 8 MB | Diuji: kira-kira 15 kali lebih laju daripada masa main, RAM 332 MB | Dibina | Tidak perlu |

## Keputusan

- Runtime AI ialah **ONNX Runtime** pada kedua-dua platform, supaya fail model yang sama digunakan. CPU sentiasa ada. DirectML dan pemecut Android hanya digunakan jika ujian pada peranti itu lulus dan lebih laju.
- Tiada kebergantungan pada CUDA.
- FFmpeg dalam aplikasi Windows ialah binaan **GPL**. Ini tidak menjadi masalah untuk kegunaan sendiri. Pengedaran kepada orang lain mesti mengikut GPL.
- Android tidak akan menggunakan FFmpeg; MediaCodec bawaan Android mencukupi untuk membaca dan menulis video.
- Video tidak pernah dimuatkan sepenuhnya ke dalam RAM. Ia diproses mengikut segmen yang boleh disambung semula.

## Had yang perlu dijangka

AI meneka butiran dan warna. Wajah kecil, tulisan dan pakaian paling kerap salah. Hasil mesti disemak dengan mata sebelum digunakan sebagai rekod keluarga atau sejarah.
