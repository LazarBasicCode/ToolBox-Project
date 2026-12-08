package id.toolpack.toolbox.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color

val Muted = Color(0xFF9A9CA5)
val CardColor = Color(0xE60E0F12)
val SurfaceDark = Color(0xFF0E0F12)
/** Latar Auvalys: polos #0B0C10 (diambil dari piksel screenshot aplikasi, tanpa langit/gradien). */
val AuvalysBg = Color(0xFF0B0C10)
val WallpaperBottom = AuvalysBg

/** Putih dengan opasitas [o] (0..1), setara helper `_w()` di kode Flutter. */
fun white(o: Float): Color = Color.White.copy(alpha = o.coerceIn(0f, 1f))

private val ToolboxColors = darkColorScheme(
    primary = Color.White,
    onPrimary = Color.Black,
    secondary = Color.White,
    surface = SurfaceDark,
    background = SurfaceDark,
    onSurface = Color.White,
    onBackground = Color.White,
)

/** Aplikasi selalu Dark Mode, sama seperti `ThemeMode.dark` di Flutter. */
@Composable
fun ToolboxTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = ToolboxColors, typography = Typography()) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            content()
        }
    }
}
