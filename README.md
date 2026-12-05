# Toolbox (Flutter, Android)

Aplikasi native (tanpa WebView / HTML).

## File yang harus ada di repo
- lib/main.dart
- pubspec.yaml
- assets/wallpaper.jpg
- android_patch/MainActivity.kt    (simpan ke Download/Toolpack, scan Pustaka, pemilih aplikasi)
- .github/workflows/build.yml
(Folder assets/fonts sudah tidak dipakai: boleh dihapus dari repo.)

## Build di GitHub
Actions > Build APK > Run workflow. Unduh artifact "toolbox-apk".
APK hanya untuk HP 64-bit (arm64).

## Hasil unduhan
Download/Toolpack/TikTok/Video
Download/Toolpack/TikTok/Musik
Download/Toolpack/TikTok/Cover-Musik

## Catatan
- Menu, dialog, dan navbar memakai widget dari paket liquid_glass_widgets (versi dikunci 1.25.2).
- FFmpeg: ffmpeg_kit_flutter_new_min_gpl (x264 untuk H.264). Efek suara/video ditulis sendiri
  (lihat EditSpec di main.dart).
- Lisensi: paket min_gpl berlisensi GPL-3.0 efektif.
- Api beranda: ubah kMonoFlame di main.dart menjadi false untuk api oranye.
