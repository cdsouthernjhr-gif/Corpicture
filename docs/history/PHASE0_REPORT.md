# RestoreAI Studio: Laporan Phase 0

> Dokumen sejarah daripada pelan V2.0. Pelan semasa: [ROADMAP](../architecture/ROADMAP.md).

Tarikh: 23 Disember 2026

## Status

**Audit PC sebenar belum dibuat.** Pembangunan ini berjalan dalam kontena Linux di cloud, yang tidak boleh membaca komputer anda. CPU, generasi Intel GPU, versi Windows, ruang HDD, dan status Flutter/Python/FFmpeg PC anda masih tidak diketahui.

Sudah siap dan diuji: alat audit, ujian inferens AI, dan semakan model.

## Jalankan audit pada PC anda

Dalam folder projek, buka PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows\system_diagnostics.ps1
powershell -ExecutionPolicy Bypass -File scripts\windows\verify_environment.ps1
```

1. `system_diagnostics.ps1` hanya membaca. Ia tidak memasang apa-apa dan tidak perlukan internet.
2. `verify_environment.ps1` menguji AI sebenar pada CPU, kemudian Intel GPU. Ia perlukan Python 3.11–3.13 dan meminta izin sebelum memuat turun kira-kira 60 MB pakej Python.

Hasil disimpan dalam `reports\`. Nama komputer, nama pengguna dan nombor siri tidak direkodkan. Folder itu tidak dimasukkan ke Git kerana repositori ini awam.

## Syarat asas untuk Phase 1

| Perkara | Lulus | Amaran | Gagal |
|---|---|---|---|
| Windows 64-bit | 10 versi 1903+ | 10 versi 1809 (CPU sahaja) | lebih lama |
| Jumlah RAM | 14 GB+ | 7–14 GB (LITE sahaja) | bawah 7 GB |
| Ruang kosong pada satu pemacu | 50 GB+ | 15–50 GB | bawah 15 GB |
| AVX2, DirectX 12, Python, Flutter, FFmpeg | ada | tiada | – |

## Keserasian mengikut Windows dan Intel GPU

| Laluan | Keperluan | Cadangan |
|---|---|---|
| ONNX Runtime CPU | Windows 64-bit | Sentiasa ada; laluan utama |
| DirectML | Windows 10 1903+, Intel generasi 4 (Haswell) atau lebih baharu | Guna hanya jika lulus ujian **dan** lebih laju daripada CPU |
| Windows ML + OpenVINO | Windows 11 24H2; CPU Intel generasi 11+, GPU generasi 12+ | Pilihan masa depan |

DirectML kini dalam mod penyelenggaraan: masih disokong, tetapi tiada ciri baharu. Sebab itu pemilihan provider diasingkan daripada kod model.

Sumber: [DirectML README](https://github.com/microsoft/DirectML), [Windows ML execution providers](https://github.com/MicrosoftDocs/windows-ai-docs/blob/docs/docs/new-windows-ml/supported-execution-providers.md).

## Model AI

Butiran penuh (saiz, checksum, lesen, sumber) ada dalam `models/manifest.json`.

Projek ini untuk **kegunaan sendiri (bukan komersial)**, jadi semua lesen di bawah membenarkan penggunaannya. Berat model yang melarang kegunaan komersial tidak boleh dimasukkan ke repositori awam ini.

| Fungsi | Model | Saiz | Lesen komersial | Status |
|---|---|---|---|---|
| Upscale + pembersihan | Real-ESRGAN general x4v3 | 5 MB | Ya (BSD-3) | **Diuji pada CPU** (Linux dan Windows) |
| Upscale kualiti | Real-ESRGAN x4plus | 67 MB | Ya (BSD-3) | Kos diukur; berat sebenar belum diuji |
| Bunyi latar pertuturan | DeepFilterNet3 | 8 MB | Ya (MIT/Apache) | Dimuatkan pada CPU; belum diuji pada audio |
| Calar, koyak, buang objek | LaMa (OpenCV) | 93 MB | Sahkan lesen berat | **Diuji pada CPU** (Linux) |
| Pewarnaan | DDColor tiny | 135 MB | Ya (Apache-2.0) | **Diuji pada CPU** (Linux) |
| Wajah | GFPGAN 1.4 | 349 MB | Perlu semakan undang-undang | Belum diuji |
| Wajah | CodeFormer | 377 MB | **Tidak** | Belum diuji |

"Belum diuji" bermaksud kami belum tahu sama ada ia berjalan dengan baik pada CPU.

### Prestasi diukur

CPU Xeon 2.3 GHz, 4 thread, dalam kontena Linux. **Ini bukan PC anda.** RAM ialah puncak keseluruhan proses.

| Model | Tile | Masa setiap tile | RAM puncak |
|---|---|---|---|
| general x4v3 | 128 | 0.13 s | 112 MB |
| general x4v3 | 256 | 0.48 s | 200 MB |
| general x4v3 | 512 | 2.28 s | 541 MB |
| x4plus | 128 | 1.61 s | 676 MB |
| x4plus | 192 | 4.14 s | 951 MB |
| x4plus | 256 | 8.99 s | 2036 MB |

| LaMa (OpenCV) | 512 | 3.1–3.3 s | 880 MB |
| DDColor tiny, tetapan lalai | seluruh foto | 1.5–1.6 s | 3361 MB |
| DDColor tiny, tetapan jimat memori | seluruh foto | 1.6–1.8 s | 1497 MB |

Tetapan jimat memori mengubah hasil DDColor paling banyak 1/255. Ia menaikkan RAM LaMa kepada 1291 MB, jadi LaMa kekal dengan tetapan lalai.

### Kualiti diukur

Foto ujian dirosakkan atau dijadikan hitam putih, kemudian dibandingkan dengan yang asal.

| Ujian LaMa | AI | OpenCV biasa |
|---|---|---|
| 14 calar (PSNR dalam kawasan rosak) | 24.6 dB | 21.5 dB |
| Lubang besar 140×250 piksel | 14.3 dB | 12.7 dB |

| Ujian DDColor (ralat warna, rendah lebih baik) | AI | Kekal hitam putih |
|---|---|---|
| Cawan kopi | 13.3 | 43.0 |
| Roket malam | 9.3 | 18.3 |
| Kucing | 18.3 | 22.9 |
| Potret angkasawan | **28.0** | 20.6 |

Pada potret, sut jingga menjadi ungu kelabu dengan tompok merah jambu, dan latar kelabu menjadi biru. Pembetulan warna manual dan kawalan keamatan memang diperlukan.

Ulang ujian dengan `tools/benchmark_photo_models.py`.

Pada Windows (CI, AMD EPYC, 2 teras), general x4v3 mengambil 0.96 s bagi tile 256.

Unjuran daripada angka di atas, dengan tile bertindih 32 piksel:

| Kerja | general x4v3 | x4plus |
|---|---|---|
| Foto 1000×750 → 4000×3000 | ~10 saat | ~2–3 minit |
| Video 640×480, 25 fps, setiap 1 minit | ~1.5–2.5 jam | ~1 hari |

## Anggaran RAM (PC 16 GB)

| Komponen | RAM |
|---|---|
| Windows dan program lain | 4–6 GB (anggaran) |
| Aplikasi Flutter + backend | 0.5–1 GB (anggaran) |
| Satu model AI aktif | 0.1–1.5 GB (diukur; model wajah belum diukur) |
| Penimbal imej/video | 0.5–1 GB (anggaran) |
| **Had kerja AI** | **4 GB lalai, 6 GB maksimum** |

## Anggaran storan

| Komponen | Ruang |
|---|---|
| Aplikasi + Python + FFmpeg | ~1 GB (anggaran) |
| Set model teras (x4v3, DeepFilterNet3, LaMa, DDColor) | ~0.24 GB |
| Tambah x4plus | +0.07 GB |
| Tambah satu model wajah | +0.35–0.38 GB |
| Fail sementara video | had lalai 10 GB |
| Alat pembinaan (Flutter + Visual Studio C++) | ~10–15 GB (anggaran), hanya jika membina aplikasi pada PC anda |

Bingkai PNG 1080p kira-kira 3 MB, jadi seminit video ~4.5 GB. Video mesti diproses dalam bahagian kecil dan bingkai dipadam selepas dikodkan.

## Had teknikal

1. **Video AI pada CPU sangat perlahan.** Laluan praktikal: pulihkan babak terpilih, guna penapis FFmpeg untuk bunyi/kestabilan, dan AI hanya apabila perlu.
2. **Real-ESRGAN boleh mengubah wajah.** Dalam ujian, wajah kecil (foto 128×128) kelihatan berbeza daripada asal. UI mesti memberi amaran dan membenarkan wajah dikecualikan.
3. **Skor ujian:** pada foto yang sama PSNR ialah 23.4 dB berbanding 25.4 dB bagi bicubic; imej lebih tajam tetapi kurang setia. Satu foto sahaja, jadi ini bukan penilaian kualiti penuh.
4. **DeepFilterNet3 untuk pertuturan**, bukan muzik.
5. **LaMa (OpenCV) dirancang untuk CPU sahaja.** Ia guna opset 21; DirectML menyokong sehingga opset 20.
6. **LaMa menerima 512×512 sahaja.** Foto besar perlu dipotong di sekitar kerosakan. Kawasan hilang yang besar menjadi kabur dan bukan butiran asal.
7. **DirectML belum pernah lulus di sini**, kerana tiada Intel GPU untuk diuji. Fallback ke CPU telah disahkan pada Windows.

## Konfigurasi cadangan (sementara, menunggu audit)

| Tetapan | Nilai |
|---|---|
| Profil | LITE dahulu; BALANCED jika CPU 4+ teras dengan AVX2 |
| Provider | Auto: CPU, atau DirectML jika lulus dan lebih laju |
| Python | 3.11 64-bit (pakej Windows DeepFilterNet berhenti pada 3.11) |
| ONNX Runtime | `onnxruntime-directml` 1.24.4 (CPU dan DirectML dalam satu pakej) |
| Thread | bilangan teras fizikal |
| Tile | x4v3: 256; x4plus: 128 |
| Model dalam RAM | satu pada satu masa |

## Seni bina

```
Flutter (Windows) ──HTTP + WebSocket, 127.0.0.1 sahaja──> FastAPI
                                                           ├─ SQLite (projek, kerja, tetapan)
                                                           ├─ Baris gilir: satu kerja pada satu masa
                                                           ├─ Proses pekerja AI (berasingan) ─ adapter model ─ ONNX Runtime
                                                           ├─ FFmpeg (proses berasingan, penstriman)
                                                           └─ Adapter cloud (dimatikan secara lalai)
```

Pekerja AI berjalan dalam proses sendiri: jika pemacu GPU ranap, aplikasi kekal hidup, dan semua RAM model dilepaskan apabila proses tamat.

## Peta jalan

- [x] 0: alat audit, ujian inferens, manifest model, CI Windows
- [ ] 0: **audit PC sebenar** (kini boleh dibuat dari halaman Hardware Monitor)
- [x] 1a: FastAPI, SQLite, baris gilir, storan sementara, pemulihan kerja terganggu
- [x] 1b: aplikasi Flutter Windows: Dashboard, Hardware Monitor, Queue, Settings
- [x] 2a: foto: upscale, pembersihan, LaMa, DDColor, pemasangan model
- [x] 2b: foto: wajah, pembetulan warna setiap kawasan
- [x] 3: video: babak, bingkai, pembinaan semula
- [ ] 4: audio
- [ ] 5: cloud pilihan
- [ ] 6: pengoptimuman pada PC sebenar
- [ ] 7: pemasang dan manual
