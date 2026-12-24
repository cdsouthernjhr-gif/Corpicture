# Perubahan

## 0.11.0 (24 Disember 2026)

- **Film:** membuang habuk, serat dan garisan lurus yang halus, serta mengurangkan bintik. Suis *Show in red what is removed* menunjukkan tempat yang dibaiki.
- **Film:** setiap tanda kini mempunyai kawasan sendiri (*Reach of a mark*), dengan bulatan pada foto. Tanda **Skin** tidak lagi merebak ke kain dan lantai.

## 0.10.0 (24 Disember 2026)

- **Film (Windows):** halaman baharu untuk foto yang diimbas daripada filem negatif lama. Ia mengesan lapisan warna yang sudah hilang dan membinanya semula, meratakan cahaya antara tengah dan tepi, dan membetulkan warna mengikut tempat yang anda tanda sebagai putih, hitam, kulit atau warna lain. Semua dengan pratonton langsung. Warna daripada AI pilihan sahaja dan menggunakan model Color.

## 0.9.4 (24 Disember 2026)

- **Warna lebih jelas pada foto pudar (Windows):** *Revive faded photo* memulihkan hitam, putih dan kontras foto, menguatkan warna yang lemah dan menjadikan baju putih kurang bertompok. *Natural skin on faces* memberi warna kulit pada muka yang dibiarkan kelabu oleh AI. *Vivid* kini pilihan permulaan.

## 0.9.3 (24 Disember 2026)

- Diperbaiki: Dashboard dan Hardware menyatakan Python, Git atau Flutter "not found". Aplikasi membawa Python dan FFmpeg sendiri, jadi alat itu tidak lagi disemak dalam aplikasi.

## 0.9.2 (24 Disember 2026)

- Diperbaiki: **AI color** memberi hasil tanpa warna bagi sesetengah foto yang pucat atau kabur. AI kini melihat foto dengan beberapa cara, dan anda memilih warna yang terbaik daripada gambar kecil. Jika tiada satu pun yang berwarna, aplikasi menyatakannya dan tidak menyimpan hasil. Android dan video mencuba semula dengan cara yang sama, tanpa pilihan.
- **Pratonton langsung:** foto berubah semasa Intensity, Saturation dan Warmth dilaras, dan semasa mewarna dengan tangan. Tekan *Save this version* untuk menyimpannya.
- **Warna yang sesuai:** selepas mengecat sesuatu kawasan, aplikasi mencadangkan warna yang sepadan dengan kecerahannya, termasuk anggaran AI. Warna juga boleh diambil daripada foto lain.

## 0.9.1 (24 Disember 2026)

- Diperbaiki: enjin Windows mengkompil semula semua kodnya setiap kali dibuka pada PC di zon waktu lain, seperti Malaysia. Aplikasi juga menunggu sehingga 10 minit pada permulaan yang perlahan, dan menunjukkan di mana ia tersekat.

## 0.9.0 (23 Disember 2026)

- **Pemasang Windows:** pasang tanpa hak pentadbir, kemas kini tanpa menghilangkan projek, dan nyahpasang dari Settings.
- **Android:** APK dan AAB boleh ditandatangani dengan kunci anda sendiri, supaya versi baharu boleh dipasang di atas versi lama.
- **Calar automatik** kini menggunakan rangkaian kecil (2.4 MB, sudah ada dalam aplikasi) dan menemui retakan yang bengkok dan bercabang. Dalam ujian ia menemui 90% retakan, dahulu 45%. Mata dan mulut tidak lagi ditanda dengan sendirinya. Tanda masih perlu disemak.
- Satu nombor versi untuk Windows, Android dan pelayan.
- Ikon aplikasi baharu, daripada gambar anda (`assets/icon.jpg`).
- Ujian penerimaan dengan foto lama, filem dan rakaman sebenar. [Keputusan](docs/testing/README.md)
- Diperbaiki: halaman AI Models boleh memaparkan ralat tepat ketika muat turun selesai.
- Diperbaiki: fail telefon pada PC kadangkala tidak dipadam jika Windows masih membacanya.

## 0.4.0 (belum dikeluarkan)

- **Cloud pilihan:** sambungkan pelayan yang anda sewa atau miliki. Aplikasi tidak menyediakan pelayan dan tidak mengutip bayaran. [Panduan](docs/cloud/README.md)
- Persetujuan bagi setiap fail, dengan saiz, pelayan, anggaran masa dan kos, had bulanan dan tempoh simpanan. Fail dipadam pada pelayan selepas hasil diterima.
- Cloud dicadangkan hanya apabila peranti anda sendiri tidak dapat melakukan kerja itu.
- Windows: cadangan tempat kerja dengan sebabnya, apabila pelayan disambungkan. Kerja Cloud menunggu dalam barisan apabila internet terputus.
- Muat turun model yang gagal pada Android kini menyebut puncanya.

## 0.3.0 (belum dikeluarkan)

- **Smart Processing Router:** sebelum setiap kerja, telefon membandingkan dirinya dengan PC yang dipasangkan, mencadangkan satu tempat dan menerangkan sebabnya, dengan masa, storan dan memori. Anda boleh memilih tempat lain, atau menetapkan satu tempat untuk semua kerja dalam Settings.
- Masa datang daripada kerja lepas pada peranti itu, atau ujian laju yang pendek untuk pembesaran foto. Jika belum pernah diukur, aplikasi menyatakannya.
- Diperbaiki: membersihkan bunyi video sentiasa berjalan pada telefon, walaupun PC dipilih.
- **Device Bridge:** pasangkan telefon dengan PC melalui QR atau kod sekali guna, dan hantar foto, rakaman atau video untuk dipulihkan pada PC. Hasil kembali ke telefon dengan sendirinya.
- Wajah dan gambar video kini boleh dipulihkan dari telefon, melalui PC.
- Penghantaran bersambung selepas Wi-Fi terputus, apabila aplikasi ditutup, atau apabila alamat PC berubah.
- PC: hidupkan atau matikan Device Bridge, senarai telefon, buang telefon, senarai kerja dari telefon. Dimatikan secara lalai.
- Kerja pada PC dan kerja pada telefon boleh berjalan serentak.
- Android: kebenaran kamera baharu, hanya untuk mengimbas QR.

## 0.2.0 (belum dikeluarkan)

- Pemulihan audio: buang bunyi latar (AI untuk suara, penapis lembut untuk muzik), dengung, desis dan klik; kejelasan, kelantangan, pratonton dan perbandingan A/B. Video boleh dieksport dengan bunyi yang dibersihkan.
- Android memulihkan sendiri tanpa PC: besarkan dan bersihkan foto, baiki dengan berus, warnakan, bersihkan bunyi rakaman dan video.
- Android: kerja berjalan di latar belakang dengan jeda, sambung dan batal; menunggu apabila telefon panas, berhenti sementara apabila bateri rendah atau storan penuh.
- Android: model besar dimuat turun hanya selepas anda bersetuju, disemak dengan SHA-256 dan boleh dipadam. Aplikasi kini mempunyai kebenaran internet untuk tujuan ini.
- APK berasingan bagi setiap jenis pemproses.
- Aplikasi Android pertama: projek, import foto, video dan audio, fakta peranti.
- Susunan monorepo V3 dengan pakej kongsi dan satu skema pangkalan data.
- Editor foto dengan undo dan redo; saiz sasaran HD, Full HD, 4K dan sendiri; preset dan ketepuan warna.
- Preset video, H.265, bitrate, kadar bingkai, tanpa audio, folder hasil, anggaran cakera dan RAM.
- Ralat dengan kod, punca dan cara membaiki; fail log.
- Muat turun model boleh dijeda, disambung dan disemak.
- Projek boleh diimport, dicari dan disusun; format fail yang sama untuk Windows dan Android.
- Sandaran harian pangkalan data dan pemulihan automatik.

## 0.1.0

- Aplikasi Windows: pembesaran, pembaikan, pewarnaan, wajah, video, babak dan bingkai.
