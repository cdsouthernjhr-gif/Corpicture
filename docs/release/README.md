# Keluaran

Setiap push membina dan menguji semua fail di bawah. Keluaran rasmi hanya dibuat apabila anda menolak tag versi.

| Fail | Untuk |
|---|---|
| `RestoreAI-Studio-<versi>-Setup.exe` | Windows 10 (1809) atau 11, 64-bit |
| `RestoreAI-Studio-<versi>-arm64-v8a.apk` | Hampir semua telefon |
| `...-armeabi-v7a.apk`, `...-x86_64.apk` | Telefon 32-bit lama; emulator |
| `RestoreAI-Studio-<versi>.aab` | Google Play sahaja; tidak boleh dipasang terus |

## Versi

`VERSION` ialah satu-satunya nombor. `python scripts/version.py 1.0.0` menulisnya ke semua bahagian; tanpa nombor, ia menyemak sahaja. Tambah bahagian `## 1.0.0` dalam `CHANGELOG.md`; ia menjadi nota keluaran.

## Kunci Android (sekali sahaja)

Android hanya menerima kemas kini yang ditandatangani dengan **kunci yang sama**. Tanpa kunci anda sendiri, setiap binaan CI mendapat kunci sementara, dan APK baharu tidak boleh dipasang di atas yang lama.

1. Pada PC anda: `powershell -ExecutionPolicy Bypass -File scripts\android\create_key.ps1`
2. Salin folder `RestoreAI-key` ke tempat kedua yang selamat. **Jika kunci hilang, aplikasi tidak boleh dikemas kini lagi.** Jangan hantar kunci atau kata laluan melalui chat atau e-mel.
3. Supaya GitHub boleh menandatangani, buka repositori → *Settings → Secrets and variables → Actions* dan tambah:
   - `ANDROID_KEYSTORE_BASE64`: hasil `[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\RestoreAI-key\restoreai.jks"))`
   - `ANDROID_KEYSTORE_PASSWORD`: nilai `storePassword` dalam `RestoreAI-key\key.properties`

## Buat keluaran

```bash
python scripts/version.py 1.0.0   # kemudian lengkapkan CHANGELOG.md, commit dan push
git tag v1.0.0 && git push origin v1.0.0
```

CI membina, menguji, menandatangani dan membuat **draf** keluaran dengan `SHA256SUMS.txt`. Hanya anda melihat draf itu sehingga anda menekan *Publish*. Repositori ini awam, jadi keluaran yang diterbitkan boleh dimuat turun oleh sesiapa. Baca `LICENSES.md` dahulu: FFmpeg yang disertakan ialah GPL, dan jika anda mengedarkannya anda mesti menawarkan kod sumbernya. Projek ini disediakan untuk kegunaan sendiri.

## Bina pada PC sendiri

| Skrip | Hasil |
|---|---|
| `scripts\windows\build_windows.ps1` | `dist\RestoreAI` |
| `scripts\windows\build_installer.ps1` | Pemasang; perlukan Inno Setup 6 |
| `scripts\android\build_android.ps1` | `dist\android`, dengan kunci anda jika ada |

## Tandatangan Windows

Pemasang **tidak ditandatangani**, jadi SmartScreen memaparkan *Windows protected your PC*. Sijil tandatangan kod dibeli daripada pihak berkuasa sijil dan memerlukan pengesahan identiti. Untuk kegunaan sendiri ia tidak perlu: bandingkan SHA-256 fail dengan `SHA256SUMS.txt`, kemudian pilih *More info → Run anyway*.
