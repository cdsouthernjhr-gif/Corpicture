# Penyelesaian masalah

Setiap ralat dalam aplikasi menyatakan punca dan cara membaikinya. Log: **Settings → Measure → Show the log file**. Log tidak mengandungi nama fail anda.

| Masalah | Cuba |
|---|---|
| *The engine did not start* | Buka semula sekali: permulaan kedua lebih cepat kerana fail sudah dibaca. Jika masih gagal, hantar baris di bawah mesej itu. Antivirus yang mengimbas setiap fail boleh melambatkan permulaan pertama |
| Aplikasi tidak bermula | Pastikan keseluruhan ZIP telah diekstrak. Jalankan `scripts\windows\check_dependencies.ps1` dalam folder aplikasi |
| "The job needs more memory" | Tutup program lain, atau kecilkan saiz sasaran |
| "The disk or the limit for temporary files is too small" | Pilih folder sementara pada pemacu lain dalam Settings |
| Suara jadi pecah atau perkataan hilang | Turunkan **Strength**, atau guna *Music* yang lebih lembut |
| "This sound cannot be played here" | Buka fail hasil dengan pemain lain; hasil itu sendiri sudah disemak |
| Hasil AI color kelabu, tanpa warna | Pasang 0.9.2 atau lebih baharu, kemudian tekan **Add color** semula. Bagi "almost no colors", laras kontras foto dalam **Edit** dahulu, atau guna **By hand** |
| Terlalu perlahan | Jangan gunakan AI untuk keseluruhan video; pilih babak penting sahaja |
| Hasil GPU pelik atau gagal | Settings → *AI runs on* → CPU |
| Muat turun model terputus | AI Models → **Continue download** |
| "Not found on this PC" | Fail telah dipindahkan. Letakkan semula, atau tambah sekali lagi |
| Senarai projek rosak | Aplikasi menggunakan sandaran harian secara automatik dan menyimpan fail yang rosak |
| Android: "This file cannot be opened" | Format itu tidak dikenali oleh telefon, atau failnya rosak |
| Android: "This needs about … MB of free memory" | Tutup aplikasi lain dan cuba lagi. Jika masih gagal, telefon itu terlalu kecil untuk model tersebut; guna Windows |
| Android: "Waiting until the device is cooler" | Biarkan. Kerja bersambung sendiri selepas telefon sejuk |
| Android: kerja menjadi *Paused* selepas aplikasi ditutup | Sesetengah telefon menghentikan aplikasi untuk menjimatkan bateri. Tekan **Continue**, dan benarkan RestoreAI berjalan di latar belakang dalam tetapan bateri |
| Android: muat turun model terputus | Tekan **Download** semula; ia bersambung dari tempat terakhir |
| "No place can do this now" | Baca sebab di bawah setiap tempat: selalunya model AI belum dimuat turun pada PC, aplikasi PC tertutup, atau memori telefon tidak cukup |
| Anggaran masa jauh tersasar | Anggaran pertama datang daripada ujian yang pendek. Ia dibetulkan selepas kerja sebenar yang pertama |
| Telefon: "The PC does not answer" atau tiada PC dalam senarai | Pastikan Device Bridge hidup, aplikasi PC terbuka dan kedua-duanya dalam Wi-Fi yang sama, bukan Wi-Fi tetamu. Dalam Windows, rangkaian itu mesti *Private*, dan firewall mesti membenarkan Python daripada folder RestoreAI |
| Tiada PC dalam senarai, tetapi semuanya betul | Sesetengah router mengasingkan peranti. Pilih **Type the address** dan masukkan alamat yang dipaparkan pada PC |
| "The code is wrong" | Kod lama atau tersalah taip. Buat kod baharu pada PC |
| "This phone is not paired with the PC" | Telefon telah dibuang pada PC. Buang PC itu pada telefon dan pasangkan semula |
| Kerja telefon berhenti apabila PC tidur | Matikan mod tidur semasa video panjang diproses. Kerja boleh disambung selepas PC hidup semula |

## Cloud

| Masalah | Semak |
|---|---|
| *The cloud server does not answer* | Pelayan hidup (`docker ps`), port TCP 47653 dibuka dalam firewall penyedia, dan alamat betul |
| Kod ditolak | Kod berlaku sekali dan tamat selepas 5 minit. Minta kod baharu dengan `pair` |
| Pelayan bukan lagi pelayan yang sama | Data pelayan telah dipasang semula. Putuskan sambungan dan sambung semula dengan kod baharu |
| Had bulanan habis | Tunggu bulan berikutnya, ubah `minutes_per_month`, atau proses pada peranti anda |
| Model tiada | Pasang pada pelayan dengan `install` |

## Pemasangan

| Masalah | Semak |
|---|---|
| *Windows protected your PC* | Pemasang tidak ditandatangani. *More info → Run anyway* jika anda memuat turunnya daripada repositori anda |
| Android: *App not installed* atau konflik pakej | Versi lama mempunyai kunci lain. Eksport projek, nyahpasang, kemudian pasang semula. Lihat [kunci Android](../release/README.md) |
| Kerja terhenti selepas kemas kini | Buka *Jobs* dan tekan *Resume* |
