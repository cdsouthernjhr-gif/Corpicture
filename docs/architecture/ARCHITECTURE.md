# Seni bina

```mermaid
flowchart LR
  W[apps/windows<br>Flutter] -- "HTTP 127.0.0.1 + token" --> E[windows_engine<br>FastAPI]
  E -- "satu proses bagi setiap kerja" --> K[ai_engine<br>ONNX Runtime, OpenCV, FFmpeg]
  E --> D[(SQLite)]
  A[apps/android<br>Flutter] -- MethodChannel --> N[Kotlin: fail, codec, servis latar depan]
  N --> AE[android_engine<br>Kotlin, ONNX Runtime]
  A --> DA[(SQLite)]
  D -. "database/migrations yang sama" .- DA
  W -. "shared_core, shared_ui" .- A
  A -. "Phase 7: Device Bridge" .-> E
  A -. "Phase 9: Cloud Adapter" .-> C[Pelayan pilihan]
  E -. "Phase 9" .-> C
```

Garis putus-putus ke Device Bridge dan Cloud **belum dibina**.

| Folder | Isi |
|---|---|
| `apps/windows`, `apps/android` | Dua aplikasi Flutter |
| `packages/shared_core` | Kontrak data, lokasi pemprosesan, fail projek; tiada antara muka |
| `packages/shared_ui` | Tema, komponen, paparan sebelum/selepas, berus dan pemain bunyi A/B |
| `ai_engine` | Pemprosesan foto, video dan audio, pemilihan CPU/GPU, pengurus model; tidak tahu tentang HTTP atau pangkalan data |
| `android_engine` | Pemprosesan foto dan bunyi yang sama dalam Kotlin tanpa kod Android, supaya boleh diuji tanpa telefon. Aplikasi menyusun fail sumber yang sama |
| `windows_engine` | API tempatan, baris gilir, projek |
| `database` | Migrasi SQL dan skema fail projek; juga pakej Dart untuk Android |
| `models` | `manifest.json` dan model kecil; juga pakej Dart, supaya Android menggunakan fail yang sama |

## Aliran satu kerja pada Windows

1. Aplikasi memulakan enjin pada port rawak di 127.0.0.1 dengan token baharu setiap kali.
2. Kerja disimpan dalam SQLite dahulu, kemudian masuk baris gilir. Satu kerja berjalan pada satu masa.
3. Proses berasingan membaca media, memproses secara tile atau segmen, dan melaporkan kemajuan sebenar.
4. Hasil ditulis ke fail sementara, dibuka semula dan disemak, kemudian barulah dinamakan. Kerja yang gagal semakan tidak pernah ditanda siap.
5. Jika aplikasi tertutup, kerja ditanda "interrupted" dan boleh disambung. Segmen video yang siap digunakan semula.

## Aliran satu kerja pada Android

1. Kerja disimpan dalam SQLite, kemudian diserahkan kepada Kotlin dengan semua tetapannya dalam `files/Jobs/<kerja>/job.json`.
2. Servis latar depan (`WorkService`) menjalankan satu kerja pada satu masa. Ia tidak bergantung pada skrin aplikasi.
3. Foto dibuka ke fail RGB dan diproses secara tile. Bunyi dibaca oleh MediaCodec ke fail PCM dan diproses sesaat demi sesaat.
4. Setiap 5 saat, antara tile, bateri, suhu dan storan disemak. RAM dan storan juga disemak sebelum bermula.
5. Hasil dibuka semula dan disemak sebelum dinamakan. Keadaan akhir kekal dalam `state.json` sehingga aplikasi mencatatnya, jadi kerja yang siap semasa aplikasi tertutup tidak hilang.
6. Jika Android menamatkan proses, kerja menjadi "interrupted". Pembesaran dan muat turun bersambung dari tempat terakhir; kerja lain bermula semula.

ONNX Runtime berjalan pada CPU telefon. Versi 1.29.0 tidak digunakan kerana DDColor tidak pernah selesai dengannya. NNAPI dan GPU belum digunakan.

## Data

Jadual utama: `projects` (`uid` sama pada semua peranti, `version` naik setiap perubahan), `media_files`, `restoration_jobs` (`location` = LOCAL_WINDOWS, LOCAL_ANDROID atau CLOUD; `error_code`), `restoration_settings`, `scene_segments`, `video_frames`, `processing_history`, `ai_models`, `application_settings`, `hardware_profiles`, `cloud_jobs` (belum digunakan).

- Versi pangkalan data ialah bilangan migrasi yang telah dijalankan. Migrasi lama tidak pernah diubah.
- Sandaran dibuat sekali sehari dan lima yang terakhir disimpan. Fail rosak diketepikan, bukan dipadam. Pangkalan data daripada versi lebih baharu tidak disentuh.
- Fail projek (`restoreai-project` versi 1) mengikut `database/schemas/project.schema.json`. Media tidak termasuk. Projek yang sudah ada tidak pernah ditimpa; pengguna boleh mengimport salinan.

## Model

`models/manifest.json` ialah satu-satunya daftar model: sumber, lesen, saiz, SHA-256, platform, RAM minimum, had dan status ujian. Aplikasi tidak memasang model tanpa checksum yang disahkan, dan sentiasa bertanya sebelum memuat turun.

## Keselamatan dan privasi

| Perkara | Cara |
|---|---|
| API Windows | Hanya 127.0.0.1, dengan token setiap kali dibuka |
| Android | Internet hanya untuk memuat turun model daripada alamat HTTPS dalam manifest; tiada kod yang menghantar media. Tiada kebenaran storan, sandaran awan dimatikan. CI menggagalkan binaan jika senarai kebenaran berubah |
| Fail asal | Dibaca sahaja; hasil sentiasa fail baharu |
| Log | Tiada nama fail, laluan atau token |
| Rahsia | Tiada dalam kod atau repositori |

### Device Bridge (Phase 7, reka bentuk)

- Berasingan daripada API tempatan, dimatikan secara lalai, hanya pada rangkaian rumah.
- PC memaparkan QR dengan alamat, kod sekali guna dan cap jari sijil TLS. Telefon hanya menerima sijil itu.
- Selepas dipasangkan, telefon mendapat token sendiri yang boleh dibatalkan pada PC. PC menyimpan hash token sahaja.
- Fail dihantar dalam bahagian dengan checksum dan boleh disambung. Telefon tidak boleh menyebut laluan fail PC.

### Router (Phase 8, reka bentuk)

Cadangan dibuat daripada fakta: RAM kosong, bateri, suhu, ruang, model yang dipasang dan kelajuan yang pernah diukur. Skrin menunjukkan sebabnya, dan pengguna boleh menukar pilihan. **Cloud tidak pernah dipilih secara automatik.**

### Cloud Adapter (Phase 9, reka bentuk)

Satu antara muka kecil (hantar, status, ambil, batal, padam) tanpa ikatan kepada satu penyedia. Setiap penghantaran memerlukan persetujuan yang menyebut fail, destinasi dan kos. Fungsi ini kekal "tidak tersedia" sehingga ada pelayan sebenar. Akaun, kunci API dan kos memerlukan keputusan anda.
