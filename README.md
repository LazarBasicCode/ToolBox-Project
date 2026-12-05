# Toolbox (Flutter, Android)

Aplikasi native (tanpa WebView / HTML). Navbar memakai paket liquid_glass_widgets,
tombol dan pemilih opsi memakai widget kaca buatan sendiri.

## File yang harus ada di repo
- lib/main.dart
- pubspec.yaml
- assets/wallpaper.jpg
- android_patch/MainActivity.kt   (kode simpan ke Download/Toolpack)
- .github/workflows/build.yml

## Build di GitHub
Actions > Build APK > Run workflow. Unduh artifact "toolbox-apk".

## Lokasi hasil unduhan
Download/Toolpack/TikTok/Video
Download/Toolpack/TikTok/Musik
Download/Toolpack/TikTok/Cover-Musik   (cover.jpg + mp3, dua file terpisah)

## Belum ada
Watermark custom dan penggabungan cover + musik jadi video (butuh FFmpeg).
Api beranda: ubah kMonoFlame di main.dart menjadi false untuk api oranye.
