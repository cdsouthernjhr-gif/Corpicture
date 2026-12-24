# API tempatan Windows

Hanya untuk aplikasi pada PC yang sama. Pelayan mendengar pada 127.0.0.1 dengan port dan token yang baharu setiap kali; token dihantar dalam pengepala `X-RestoreAI-Token`. API ini **tidak** boleh dibuka kepada rangkaian. Device Bridge ialah pelayan berasingan, lihat di bawah.

| Laluan | Tujuan |
|---|---|
| `GET /health` | Keadaan enjin dan notis permulaan |
| `GET /hardware` · `POST /hardware/scan` | Fakta PC dan ujian CPU/GPU |
| `GET /stats` · `GET /storage` · `POST /temp/clean` | Penggunaan semasa, ruang, pembersihan |
| `GET, PUT /settings` | Tetapan |
| `GET /models` | Daftar model dan status |
| `POST /models/{id}/install, /pause, /cancel, /verify` · `DELETE /models/{id}` | Muat turun (juga menyambung), jeda, buang, semak, padam |
| `GET, POST /projects` · `GET, PUT, DELETE /projects/{id}` | Projek |
| `POST /projects/{id}/duplicate, /export` · `POST /projects/import` | Salin, eksport, import (`as_copy`) |
| `POST /projects/{id}/media` · `DELETE /media/{id}` | Tambah dan keluarkan media (`sound_only` untuk bunyi video sahaja) |
| `POST /media/{id}/damage` · `GET /media/{id}/faces` | Cari calar dan wajah |
| `POST /media/{id}/edit/preview` | Pratonton editor |
| `GET /media/{id}/video` · `POST /media/{id}/scenes/find` | Butiran video, cari babak |
| `PUT /media/{id}/scenes` · `POST /media/{id}/scenes/split, /scenes/{sid}/merge` | Ubah babak |
| `GET /media/{id}/thumbs, /frames/{n}` · `POST /media/{id}/frames/{n}/edit, /frames/reset` · `PUT /media/{id}/frames` | Bingkai |
| `POST /media/{id}/estimate, /preview, /restore` | Anggaran, pratonton, pemulihan video |
| `GET /media/{id}/sound` | Fakta, bentuk gelombang, kelantangan dan dengung. Panggilan pertama membaca seluruh rakaman |
| `POST /media/{id}/sound/preview, /sound/restore` | Pratonton 15 saat (`start`), pemulihan penuh (`sound`, `folder`) |
| `POST /media/{id}/listen, /jobs/{id}/listen` | Fail yang boleh dimainkan Windows: fail itu sendiri atau salinan FLAC |
| `GET /jobs/{id}/waveform` | Bentuk gelombang hasil (`before=true` untuk bahagian asal pratonton) |
| `GET, PUT /bridge` | Keadaan Device Bridge; `enabled`, `keep_files`, `name` |
| `POST, DELETE /bridge/pairing` · `DELETE /bridge/devices/{id}` · `POST /bridge/jobs/{id}/cancel` | Buka dan tutup pasangan, buang telefon, batalkan kerja telefon |
| `GET, POST /jobs` · `POST /jobs/{id}/cancel, /pause, /resume` | Baris gilir |
| `WS /events` | Perubahan kerja, model dan penggunaan secara langsung |

Ralat: `{"detail", "code", "cause", "fix", "retry"}`. Kod penuh ada dalam `ai_engine/core/errors.py`.

Jenis kerja foto untuk `POST /jobs`: `photo_upscale` (`scale`, atau `width`/`height`/`keep_aspect`), `photo_repair`, `photo_colorize` (`strength`, `saturation`, `warmth`, `revive`, `skin`, `version`), `photo_tint`, `photo_film` (`layer`, `even`, `ai`, `skin`, `strength`, `warmth`, `contrast`, `dust`, `lines`, `grain`, `points` dengan `size`), `photo_face`, `photo_edit`. Skema tepat dijana daripada model pydantic dalam `windows_engine/api`.

Pratonton warna, tanpa kerja baharu dan tanpa model. Jawapan mengandungi JPEG dalam base64.

| Alamat | Kegunaan |
|---|---|
| `GET /media/{id}/color/versions` | Versi warna AI sebagai gambar kecil. Kosong sebelum AI color pertama |
| `POST /media/{id}/color/preview` | Foto dengan tetapan `photo_colorize`. 409 sebelum AI color pertama |
| `POST /media/{id}/film/preview` | Filem dengan tetapan `photo_film`, juga sebelum AI. `lost`: lapisan yang hilang; `ai_ready`: AI sudah melihatnya. `?marks=true` menunjukkan habuk yang dibuang dengan warna merah |
| `POST /media/{id}/tint/preview` | Foto dengan kawasan yang dicat |
| `POST /media/{id}/tint/suggest` | Kecerahan satu kawasan dan warna anggaran AI di situ |

Tetapan `sound`: `noise` (`off`, `speech`, `gentle`), `strength`, `hiss`, `clarity` (0–1), `hum` (0, 50, 60), `clicks`, `normalize`, `volume` (dB), `format` (`wav`, `flac`, `mp3`, `m4a`), `quality`. Untuk video, hantar `sound` bersama `export.audio = "restore"`.

## Device Bridge

Pelayan untuk telefon yang dipasangkan: HTTPS sahaja, port 47653 (atau port lain jika sudah digunakan), dan hanya untuk alamat rangkaian peribadi. Selain dua laluan pertama, setiap permintaan memerlukan `Authorization: Bearer <token>`. Laluan API tempatan tidak wujud di sini.

| Laluan | Tujuan |
|---|---|
| `POST /v1/pair` | `id`, `name`, `nonce` telefon; jawapan `session`, `nonce`, `id`, `name` PC |
| `POST /v1/pair/{session}` | `proof` telefon; jawapan `token` dan `proof` PC |
| `GET, DELETE /v1/pc` | Nama, ruang kosong, fungsi dan model yang tiada; atau tamatkan pasangan |
| `POST /v1/plan` | Penilaian PC sebelum apa-apa dihantar: `type`, `kind`, `ending`, `size`, `width`, `height`, `seconds`, `frames`, `params`. Jawapan `problem`, `code`, `seconds`, `basis` (`history`, `test` atau kosong), `ram_bytes`, `ram_free_bytes`, `disk_free_bytes`, `cpu_percent`, `waiting` |
| `POST /v1/jobs` | Mulakan atau sambung: `key`, `name`, `kind`, `size`, `sha256`, `type`, `params` |
| `GET /v1/jobs/{key}` | `status`, `received`, `progress`, `note`, `error`, dan `result` apabila siap |
| `PUT /v1/jobs/{key}/data?offset=` | Satu bahagian, paling besar 4 MB. Jawapan `received` menyatakan tempat untuk sambung |
| `GET /v1/jobs/{key}/result?offset=` | Satu bahagian hasil |
| `POST /v1/jobs/{key}/pause, /cancel, /received` | Jeda, batal, dan "hasil sudah selamat pada telefon" |

Kerja yang diterima: `photo_upscale`, `photo_repair`, `photo_colorize`, `photo_face`, `photo_edit`, `audio_restore`, `video_restore`, dengan tetapan yang sama seperti API tempatan. `hum` boleh juga −1: PC mengesannya sendiri.

Bukti pasangan: `HMAC-SHA256(PBKDF2-SHA256(kod, nonce telefon + nonce PC, 200 000), "restoreai-pair-1", peranan, cap jari sijil, id dan nama PC, id dan nama telefon, kedua-dua nonce)`, setiap bahagian dipisahkan dengan baris baharu.

Mencari PC: telefon menghantar `RESTOREAI-FIND-1` melalui UDP ke port 47653, PC menjawab dengan `id`, `name` dan `port`.

## Cloud

| Laluan | Kegunaan |
|---|---|
| `GET /cloud` · `POST /cloud/check` | Sambungan, had dan penggunaan |
| `POST, DELETE /cloud/connection` | Sambung (`provider`, `form` dengan `address` dan `code`) dan putuskan |
| `PUT /cloud/where` | `auto`, `here` atau `cloud` |
| `POST /cloud/plan` | Anggaran bagi PC ini dan Cloud, tanpa menghantar fail |
| `POST /cloud/jobs` | Mulakan kerja; `consent` mesti `true` |
| `DELETE /cloud/data` | Padam semua data peranti ini pada pelayan |

Pelayan menggunakan laluan Device Bridge di atas pada port yang sama. `GET /v1/pc` juga memberi `cloud` (had dan harga), dan `DELETE /v1/data` memadam semua data peranti.

## Kontrak fail projek

`database/schemas/project.schema.json`, versi 1. Contoh: `tests/data/windows_project.json` dan `tests/data/android_project.json`. Ujian memastikan setiap aplikasi boleh membuka fail aplikasi yang lain.
