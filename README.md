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
Download/Toolpack/TikTok/Custom-Musik

## Tool
Beranda menampilkan 5 tool favorit (TikTok, YouTube, Instagram, Threads, Telegram).
Semua tool ada di halaman Cari (daftar `_tools` di main.dart; `_pinned` menentukan yang tampil di Beranda).

## Custom + Musik
Pilih video atau gambar dari galeri, digabung dengan suara dari link. Video selesai = suara ikut berhenti.
Video lebih panjang dari suara = tidak dibuat (muncul peringatan). Gambar: durasi mengikuti suara.

## Kartu (tahan item audio di Pustaka > Buat kartu)
Digambar sekali (cover, judul, artis) lalu FFmpeg menganimasikan bar waktu, angka waktu, dan beat
berdasarkan timestamp video. Tidak merekam layar, jadi tidak glitch saat layar bergeser.

## Menu tahan-item (Pustaka)
Putar, Edit (warna video, suara), Buat kartu, Kembalikan ke asli, Putar di aplikasi lain. Edit menimpa file; aslinya dicadangkan.

## Menu samping (tanpa pop-up)
Tidak ada lagi dialog kaca layar penuh. Semua menu muncul DI SAMPING item yang diketuk / ditahan
(Pustaka, kartu Lanjutkan, tombol ⋮ di tiap downloader, notifikasi unduhan):
- Horizontal: utamakan kanan item. Kalau tidak muat, kiri. Kalau dua-duanya tidak muat
  (item selebar layar), menu dipasang di samping posisi jari, atau tepat di bawah/atas item.
- Vertikal: utamakan memanjang ke bawah. Kalau bawah tidak muat, ke atas.
- Desain memakai `liquid_glass_easy` (`LiquidGlassLite` untuk panel, `LiquidGlassSlider` untuk slider).
  Mode lite = tanpa shader dan tanpa capture layar, jadi ringan. Kode menu: `showTpMenu` di main.dart.

## Pemutar mini
Memutar audio/video di Toolbox tidak membuka dialog. Pemutar kecil melayang di atas navbar
(`TpMiniPlayer`): play/pause, seek, volume, tutup. "Putar di aplikasi lain" memakai chooser Android.

## Edit suara
Menu ⋮ > Suara: Gaya suara, Tempo dan nada, **Bass dan volume** (bass -10..+15 dB, volume 0..200%,
limiter otomatis saat diperkeras). Berlaku di pratinjau dan hasil unduhan.

## Kartu (menu tambahan)
Menu ⋮ > Kartu: Latar (cover blur / warna cover / hitam), Bentuk cover (kotak / bulat),
Visual beat, Angka waktu. Dirender ke video lewat FFmpeg.

## Catatan
- Instagram/Threads: hanya post publik, memakai tag OG / halaman embed (bisa berubah kapan saja).
- Telegram: hanya channel publik (halaman embed t.me).
- YouTube: paket youtube_explode_dart (mengikuti perubahan YouTube).
- Navbar memakai liquid_glass_widgets (versi dikunci 1.25.2). Menu dan pemutar mini memakai liquid_glass_easy ^5.2.0.
- FFmpeg: ffmpeg_kit_flutter_new_min_gpl (x264 untuk H.264). Efek suara/video ditulis sendiri
  (lihat EditSpec di main.dart).
- Lisensi: paket min_gpl berlisensi GPL-3.0 efektif.
- Api beranda: ubah kMonoFlame di main.dart menjadi false untuk api oranye.
