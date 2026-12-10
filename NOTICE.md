# Pemberitahuan pihak ketiga

## AndroidLiquidGlass / backdrop (Kyant0)
- Library: `io.github.kyant0:backdrop` 2.0.0 — https://github.com/Kyant0/AndroidLiquidGlass
- Lisensi: Apache License 2.0
- `app/src/main/java/id/toolpack/toolbox/ui/components/LensDispersion.kt` memuat shader AGSL yang
  diadaptasi dari library tersebut. Perubahan: parameter `chromaticAberration` dijadikan
  kekuatan dispersi yang bisa diatur.

- `app/src/main/java/id/toolpack/toolbox/ui/components/GlassBottomBar.kt` mengikuti struktur dan nilai
  animasi dari contoh `LiquidBottomTabs` / `DampedDragAnimation` di repositori yang sama (Apache 2.0),
  dengan perubahan: gestur sentuh langsung, mode bar mengecil, dan dispersi yang bisa diatur.
