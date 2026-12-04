# Toolbox (Flutter, Android)

Versi aplikasi Android dari toolbox_v3.html, memakai paket `liquid_glass_widgets`
(GlassScaffold + GlassTabBar.minimizable) untuk navbar liquid glass asli.

## Cara 1: build di komputer
1. Pasang Flutter >= 3.41 (https://docs.flutter.dev/get-started/install)
2. Di folder ini jalankan:
       flutter create --platforms=android --org com.toolbox --project-name toolbox_app .
3. Buka android/app/src/main/AndroidManifest.xml, tambahkan di dalam <manifest>,
   tepat sebelum <application>:
       <uses-permission android:name="android.permission.INTERNET"/>
       <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="29"/>
4. flutter pub get
5. HP tersambung (USB debugging):  flutter run --release
   Atau bikin APK:                 flutter build apk --release
   Hasil: build/app/outputs/flutter-apk/app-release.apk

## Cara 2: tanpa komputer, build di GitHub
1. Buat repo di github.com, upload SEMUA isi folder ini (termasuk .github/workflows/build.yml).
2. Buka tab Actions > "Build APK" > Run workflow.
3. Tunggu selesai, unduh artifact "toolbox-apk", ekstrak, lalu install app-release.apk di HP.

## Catatan
- Video disimpan ke Galeri. Musik dibuka di browser, browser yang mengunduhnya.
- Watermark custom dan video cover+musik dari versi HTML belum dipindah
  (butuh FFmpeg di Android).
