# Cloud: pelayan anda sendiri

Cloud adalah pilihan. Tanpanya, aplikasi berfungsi seperti biasa dan tiada fail anda dihantar ke internet. RestoreAI Studio **tidak menyediakan pelayan**: anda menyewa atau menggunakan komputer sendiri, dan memasang perkhidmatan kerja daripada repositori ini di situ.

## Bila berbaloi

- PC anda kekurangan memori atau terlalu perlahan, atau tidak dihidupkan apabila telefon memerlukannya.
- Anda mempunyai internet yang cukup laju untuk menghantar fail. Video besar selalunya lebih baik diproses di rumah.

Pelayan CPU biasa tidak semestinya lebih laju daripada PC anda. Perkhidmatan ini menggunakan CPU sahaja.

## Apa yang diperlukan

- Pelayan Linux x64 dengan alamat awam dan Docker. Cadangan: 4 teras, 8 GB RAM, 40 GB cakera. Ini anggaran, bukan ukuran.
- Satu port terbuka: TCP 47653.
- Kos sewa dibayar terus kepada penyedia pelayan. Aplikasi ini tidak mengutip bayaran dan tidak boleh melihat bil anda. Semak harga penyedia sebelum menyewa, dan **matikan atau padam pelayan apabila tidak digunakan**: kebanyakan penyedia mengenakan bayaran walaupun pelayan tidak bekerja.

## Pasang

```bash
git clone https://github.com/cdsouthernjhr-gif/Corpicture.git && cd Corpicture
docker build -f cloud/job_service/Dockerfile -t restoreai-cloud .
docker run -d --name cloud --restart unless-stopped -p 47653:47653 -v cloud-data:/data restoreai-cloud
```

Tetapan (pilihan) ialah fail `cloud.json`. Tukar nilainya, salin, kemudian mulakan semula:

```json
{"name": "Pelayan saya", "address": "203.0.113.7", "minutes_per_month": 600, "price_per_hour": 0.05, "currency": "USD", "keep_hours": 24}
```

```bash
docker cp cloud.json cloud:/data/cloud.json && docker restart cloud
```

| Tetapan | Maksud |
|---|---|
| `address` | Alamat awam pelayan, untuk QR telefon |
| `minutes_per_month` | Had masa pemprosesan sebulan bagi semua peranti. Tanpanya tiada had |
| `price_per_hour`, `currency` | Harga sewa sejam, **hanya untuk anggaran** yang dipaparkan sebelum menghantar |
| `keep_hours` | Fail yang tidak diambil dipadam selepas ini (1 hingga 168, lalai 24) |
| `ram_limit_gb` | Memori paling banyak bagi satu kerja (lalai 4) |

Model AI besar dipasang pada pelayan apabila anda memintanya. Senarai menunjukkan saiz dan lesen setiap model:

```bash
docker exec cloud python -m cloud.job_service models
docker exec cloud python -m cloud.job_service install lama-opencv
```

## Sambungkan

1. Pada pelayan: `docker exec cloud python -m cloud.job_service pair`. Kod berlaku sekali, selama 5 minit.
2. **Windows:** buka *Cloud*, taip alamat dan kod. **Android:** buka *Devices*, bahagian *Cloud*, taip alamat dan kod atau imbas QR.

Arahan lain: `status`, `devices`, `remove ID`.

## Privasi dan keselamatan

- Aplikasi meminta persetujuan **bagi setiap fail**, dengan saiz, pelayan, anggaran masa dan kos, baki had dan tempoh simpanan. Kerja yang gagal meminta persetujuan semula.
- Sambungan sentiasa TLS. Sijil pelayan diingati semasa sambungan pertama dan disahkan melalui kod; pelayan lain pada alamat yang sama ditolak.
- Fail **tidak** disulitkan daripada pelayan itu sendiri: pelayan mesti membukanya untuk memproses. Sesiapa yang menguasai pelayan, termasuk syarikat sewaan, secara teknikal boleh melihatnya semasa ia berada di situ.
- Fail dan hasil dipadam sebaik peranti menerima hasil, atau selepas `keep_hours`. Catatan nama fail dipadam selepas `keep_hours` lagi. Hanya jumlah masa penggunaan kekal.
- Setiap peranti hanya melihat kerjanya sendiri. Token disimpan sebagai hash pada pelayan, disulitkan dengan DPAPI pada Windows dan Android Keystore pada telefon.
- API tempatan aplikasi tidak dibuka pada pelayan.
- *Delete everything there* memadam semua data peranti itu. *Disconnect* memadamnya dan membatalkan akses.

Pastikan sistem pelayan dan Docker sentiasa dikemas kini. Itu tanggungjawab pemilik pelayan.

## Apabila internet terputus

Windows menyimpan kerja dalam barisan dan menyambungnya sendiri. Telefon mencuba semula sehingga 10 minit, kemudian menjeda kerja; tekan *Continue*. Kerja tempatan tidak menunggu Cloud.

## Had

- Kerja yang sedang berjalan diselesaikan walaupun had bulanan dicapai di tengah jalan. Had ini tidak mengehadkan bil penyedia.
- Dari Windows: mewarna dengan berus, tetapan babak tunggal dan bingkai yang dibaiki hanya boleh dibuat pada PC.
- Penyegerakan projek melalui Cloud dan pengedaran model melalui Cloud belum dibina.
- Satu pelayan pada satu masa bagi setiap peranti.

## Menambah penyedia lain

`cloud/adapter/provider.py` menyenaraikan apa yang mesti disokong. Buat kelas dalam `cloud/providers/`, daftarkan dalam `PROVIDERS`, dan jalankan `tests/test_cloud.py` terhadapnya. Penyedia tanpa pelayan sebenar tidak boleh didaftarkan. Aplikasi Android kini hanya menyokong pelayan RestoreAI.
