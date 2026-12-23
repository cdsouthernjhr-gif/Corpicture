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
  N -- "Device Bridge: HTTPS, Wi-Fi yang sama" --> E
  A -. "TLS, selepas persetujuan" .-> C[Pelayan Cloud anda, pilihan]
  E -. "TLS, selepas persetujuan" .-> C
```

Garis putus-putus ke Cloud hanya wujud selepas anda menyambungkan pelayan sendiri.

| Folder | Isi |
|---|---|
| `apps/windows`, `apps/android` | Dua aplikasi Flutter |
| `packages/shared_core` | Kontrak data, lokasi pemprosesan, fail projek; tiada antara muka |
| `packages/shared_ui` | Tema, komponen, paparan sebelum/selepas, berus dan pemain bunyi A/B |
| `ai_engine` | Pemprosesan foto, video dan audio, pemilihan CPU/GPU, pengurus model; tidak tahu tentang HTTP atau pangkalan data |
| `android_engine` | Pemprosesan foto dan bunyi yang sama dalam Kotlin tanpa kod Android, supaya boleh diuji tanpa telefon. Aplikasi menyusun fail sumber yang sama |
| `windows_engine` | API tempatan, baris gilir, projek; `device_bridge` ialah pelayan berasingan untuk telefon |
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
| Android | Internet hanya untuk memuat turun model daripada alamat HTTPS dalam manifest. Media hanya dihantar ke PC yang anda pasangkan dan pilih. Kamera hanya untuk QR. Tiada kebenaran storan, sandaran awan dimatikan. CI menggagalkan binaan jika senarai kebenaran berubah |
| Fail asal | Dibaca sahaja; hasil sentiasa fail baharu |
| Log | Tiada nama fail, laluan atau token |
| Rahsia | Tiada dalam kod atau repositori |

### Device Bridge

**Pasangan**

- Pelayan berasingan daripada API tempatan, dimatikan secara lalai. Alamat dari internet ditolak. VPN dengan alamat peribadi dibenarkan; relay belum ada.
- PC memaparkan QR dengan alamat, kod sekali guna dan cap jari sijil TLS. Telefon hanya menerima sijil itu.
- Dengan kod yang ditaip, telefon belum tahu sijil mana yang betul. Oleh itu kedua-dua pihak membuktikan bahawa mereka tahu kod itu, dan bukti itu merangkumi sijil yang dilihat. Peranti yang menyamar di tengah tidak mendapat bukti yang boleh digunakan.
- Kod sah lima minit, lima percubaan dan satu telefon.
- Setiap telefon mendapat token sendiri. PC menyimpan hash sahaja; telefon menyulitkannya dengan kunci dalam Android Keystore. Token disemak pada setiap permintaan, jadi telefon yang dibuang ditolak serta-merta.

**Satu kerja**

1. Telefon mengira SHA-256 dan meminta kerja. PC menyemak jenis, tetapan, saiz, ruang dan model **sebelum** menerima apa-apa.
2. Fail dihantar dalam bahagian 1 MB. PC memberitahu berapa yang sudah diterima, jadi jawapan yang hilang, jeda atau permulaan semula hanya mengulang satu bahagian.
3. PC menyemak keseluruhan fail, membukanya untuk memastikan isinya betul, dan memasukkannya ke baris gilir biasa dalam projek "From <telefon>".
4. Telefon bertanya tentang kemajuan, mengambil hasil dalam bahagian, menyemak SHA-256 dan menyimpannya. Barulah PC memadam salinannya, melainkan anda memilih untuk menyimpannya.

Jika PC tidak menjawab, telefon mencari alamat barunya dan mencuba selama 10 minit, kemudian menjeda kerja. PC meneruskan apa yang sudah diterimanya. Kerja PC mempunyai lorong sendiri dalam `WorkService`, jadi kerja pada telefon tidak perlu menunggu.

Telefon tidak boleh menyebut laluan atau folder PC, dan hanya nampak kerjanya sendiri. Nama fail dibersihkan. Muat naik yang tidak disambung selama seminggu dipadam.

### Smart Processing Router

`packages/shared_core/lib/src/router.dart` membandingkan tempat berdasarkan fakta yang diberi kepadanya. Ia tidak mengukur, menghantar atau memulakan apa-apa, jadi setiap keputusan boleh diuji tanpa peranti.

1. **Telefon** dinilai daripada RAM kosong, storan, bateri, suhu, mod jimat kuasa, jenis pemproses, versi Android, model yang sudah ada, saiz fail dan kerja yang sedang menunggu.
2. **Setiap PC** menilai dirinya sendiri melalui `POST /v1/plan`: format, saiz, model, RAM, ruang, giliran dan beban pemproses. Telefon hanya menghantar fakta fail, bukan fail atau namanya. Peraturannya sama seperti semasa kerja sebenar diterima.
3. Tempat yang tidak boleh melakukan kerja itu ditolak dengan sebabnya. Yang lain bermula dengan 100 mata dan hilang mata bagi setiap kekangan.
4. Jika masa kedua-duanya diketahui, yang lebih perlahan hilang sehingga 45 mata. Beza kurang daripada 30 saat atau 20% diabaikan. Jika mata sama, telefon menang kerana tiada fail perlu dihantar.

| Kekangan pada telefon | Mata |
|---|---|
| Bateri bawah 15% tanpa pengecas | 50 |
| Terlalu panas; atau lebih 5 jam pada Android 15 ke atas (had 6 jam sehari) | 40 |
| RAM keseluruhan kecil untuk model itu | 30 |
| Kerja panjang (lebih 20 minit; atau, tanpa ukuran, foto melebihi 4 juta piksel untuk pembesaran, 12 juta untuk yang lain, rakaman lebih 30 minit) | 20 |
| Kerja panjang dengan bateri bawah 40% | 20 lagi |
| Model perlu dimuat turun | 15 |
| Suam, jimat kuasa, 32-bit, atau setiap kerja yang menunggu (paling banyak 30) | 10 |

Pada PC: penghantaran 5 (15 jika fail melebihi 500 MB), setiap kerja yang menunggu 10 (paling banyak 30), pemproses melebihi 85% 10. Mata ini ialah pertimbangan reka bentuk, bukan ukuran; ukuran masa sebenar mengubah keputusan sebaik ada.

**Masa** ialah median lima kerja terakhir yang serupa pada peranti itu, diskala mengikut saiz. Hanya jenis kerja dan kelajuannya disimpan. Pembesaran foto pertama menggunakan ujian laju: satu tile dengan model sebenar. Kerja lain yang belum pernah dibuat tiada anggaran.

**Persetujuan:** dengan tetapan *Automatic*, tiada kerja bermula sebelum anda memilih. Jika PC hilang di tengah kerja, kerja itu dijeda, bukan dipindahkan secara senyap. **Cloud dicadangkan hanya apabila tiada peranti anda sendiri boleh melakukan kerja itu**, dan setiap fail tetap memerlukan persetujuan berasingan.

PC tidak boleh menghantar kerja kepada telefon. Aplikasi Windows menunjukkan cadangan apabila pelayan Cloud disambungkan.

### Cloud Adapter

| Bahagian | Tugas |
|---|---|
| `cloud/adapter/provider.py` | Apa yang mesti disokong oleh setiap penyedia: sambung, anggar, hantar, status, ambil, batal, padam |
| `cloud/providers/` | Penyedia yang didaftarkan. Kini satu: pelayan RestoreAI anda sendiri |
| `cloud/adapter/jobs.py` | Barisan Cloud pada PC, persetujuan, kemajuan, sambung semula |
| `cloud/adapter/vault.py` | Token: DPAPI pada Windows, fail 0600 pada sistem lain |
| `cloud/job_service/` | Pelayan: barisan, had bulanan, anggaran kos, pemadaman |

**Keputusan:** protokol Device Bridge digunakan semula (TLS dengan sijil yang diingati, kod sekali guna, token yang boleh dibatalkan, cebisan boleh disambung). Telefon dan PC bercakap dengan pelayan secara sama, tanpa akaun pihak ketiga. API tempatan tidak pernah dibuka pada pelayan.

**Persetujuan** diperiksa dalam skrin, dalam API Windows dan dalam lapisan natif Android. Kerja tanpa persetujuan ditolak dengan `CONSENT_MISSING`. Masa persetujuan disimpan dalam `cloud_jobs`.

**Belum dibina:** penyegerakan projek, pengedaran model melalui Cloud, dan bil.
