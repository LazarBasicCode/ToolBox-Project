# Toolbox (Flutter, Android)

Aplikasi native (tanpa WebView / HTML).

## File yang harus ada di repo
- lib/main.dart
- pubspec.yaml
- assets/wallpaper.jpg
- assets/fonts/wm.ttf              (font untuk watermark teks FFmpeg)
- android_patch/MainActivity.kt    (simpan ke Download/Toolpack + pemilih aplikasi)
- .github/workflows/build.yml

## Build di GitHub
Actions > Build APK > Run workflow. Unduh artifact "toolbox-apk".
APK hanya untuk HP 64-bit (arm64), supaya ukuran lebih kecil (FFmpeg cukup besar).

## Hasil unduhan
Download/Toolpack/TikTok/Video
Download/Toolpack/TikTok/Musik
Download/Toolpack/TikTok/Cover-Musik   (cover + musik digabung jadi 1 video)

## Catatan
- FFmpeg: ffmpeg_kit_flutter_new (Full GPL). Aplikasi yang memakainya berlisensi GPL-3.0.
- Api beranda: ubah kMonoFlame di main.dart menjadi false untuk api oranye.
