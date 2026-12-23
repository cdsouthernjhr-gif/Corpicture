# Lesen komponen

Projek ini dibina untuk **kegunaan sendiri, bukan komersial**. Semak semula senarai ini sebelum mengedarkannya kepada orang lain.

## Model AI

| Model | Lesen | Dalam repositori? | Nota |
|---|---|---|---|
| Real-ESRGAN general x4v3 | BSD-3-Clause | Ya | |
| YuNet | MIT | Ya | |
| Scratch finder | Projek ini | Ya | Dilatih sendiri dengan foto CC BY 2.0 daripada Open Images; `tools/scratch_model/photos.py` menyenaraikan pengarangnya |
| Real-ESRGAN x4plus | BSD-3-Clause | Tidak | Belum boleh dipasang |
| LaMa (OpenCV) | Apache-2.0 untuk kod | Tidak; dimuat turun dengan izin | Lesen berat model perlu disahkan sebelum kegunaan komersial |
| DDColor tiny | Apache-2.0 | Tidak; dimuat turun dengan izin | |
| GFPGAN 1.4 | Apache-2.0 dengan bahagian bukan komersial | Tidak; dimuat turun dengan izin | **Kegunaan peribadi sahaja** |
| CodeFormer | S-Lab 1.0 | Tidak | **Bukan komersial**; tidak digunakan |
| DeepFilterNet3 | MIT atau Apache-2.0 | Ya | Tiga fail rasmi digabungkan menjadi satu |

Sumber, versi dan SHA-256 ada dalam `models/manifest.json`.

## Perisian

| Komponen | Lesen |
|---|---|
| FFmpeg (melalui imageio-ffmpeg, dengan x264 dan x265) | **GPL**; aplikasi Windows menjalankannya sebagai program berasingan |
| ONNX Runtime (Windows dan Android), FastAPI, Pydantic | MIT |
| OpenCV | Apache-2.0 |
| Pillow | MIT-CMU |
| NumPy, Uvicorn, Flutter | BSD-3-Clause |
| Python | PSF |
| cryptography | Apache-2.0 atau BSD-3-Clause |
| segno (kod QR pada PC) | BSD-3-Clause |
| ZXing, zxing-android-embedded (imbas QR pada telefon) | Apache-2.0 |
| audioplayers | MIT |
| sqflite | BSD-2-Clause |

Lesen penuh pakej Flutter dipaparkan dalam aplikasi Android di **Settings → Licenses**.
