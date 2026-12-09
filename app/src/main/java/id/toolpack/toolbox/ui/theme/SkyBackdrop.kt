package id.toolpack.toolbox.ui.theme

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.lerp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import java.time.LocalTime
import kotlin.math.PI
import kotlin.math.sin

private val SkyKeys = floatArrayOf(0f, 5f, 8.5f, 13f, 16.5f, 18.5f, 20.5f, 24f)
private val SkyColors = arrayOf(
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF6A5CFF), // subuh/pagi: ungu kebiruan
    Color(0xFF3F7DFF), // pagi menuju siang: biru
    Color(0xFF2E9BFF), // siang: biru
    Color(0xFFFF8A3D), // sore: oranye
    Color(0xFFFF6A4D), // senja
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF7B3FE4),
)

/** Warna langit menurut jam; port dari `_skyColor()` di Flutter. */
fun skyColor(time: LocalTime): Color {
    val h = time.hour + time.minute / 60f
    for (i in 0 until SkyKeys.size - 1) {
        if (h <= SkyKeys[i + 1]) {
            val f = (h - SkyKeys[i]) / (SkyKeys[i + 1] - SkyKeys[i])
            return lerp(SkyColors[i], SkyColors[i + 1], f)
        }
    }
    return SkyColors.last()
}

/** Warna langit yang diperbarui tiap 10 menit. */
@Composable
fun rememberSkyColor(): Color {
    var now by remember { mutableStateOf(LocalTime.now()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(10 * 60 * 1000L)
            now = LocalTime.now()
        }
    }
    return skyColor(now)
}

/**
 * Latar statis: abu hangat + semburat warna waktu di 30% bagian atas.
 * Brush dibuat sekali per ukuran/warna (drawWithCache), bukan tiap gambar ulang.
 */
@Composable
fun SkyBackdrop(sky: Color, modifier: Modifier = Modifier) {
    Box(
        modifier
            .fillMaxSize()
            .drawWithCache {
                val base = Brush.verticalGradient(
                    0f to Color(0xFF45443F),
                    .55f to Color(0xFF2F2E2B),
                    1f to Color(0xFF1F1E1C),
                )
                val topH = size.height * .30f
                val top = Brush.verticalGradient(
                    colors = listOf(sky.copy(alpha = 110f / 255f), sky.copy(alpha = 0f)),
                    startY = 0f,
                    endY = topH,
                )
                val topSize = Size(size.width, topH)
                onDrawBehind {
                    drawRect(base)
                    drawRect(top, size = topSize)
                }
            }
    )
}

/**
 * Cahaya warna-waktu yang bergerak pelan seperti api (port `TpFireGlow`).
 * Diperbarui ~15x per detik dan dijeda otomatis saat aplikasi tidak di layar.
 *
 * Brush radial dibuat sekali (berpusat di titik nol) lalu digeser dengan translate();
 * opasitas per frame lewat parameter `alpha` drawCircle. Jadi tiap frame tidak ada
 * Brush/List baru yang dialokasikan.
 */
@Composable
fun FireGlow(color: Color, modifier: Modifier = Modifier) {
    val time = remember { mutableFloatStateOf(0f) }
    val owner = LocalLifecycleOwner.current

    LaunchedEffect(owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            var last = -1L
            while (true) {
                delay(60)
                val ns = withFrameNanos { it }
                if (last < 0) {
                    last = ns
                } else if (ns - last >= 66_000_000L) {
                    time.floatValue += (ns - last) / 1_000_000_000f
                    last = ns
                }
            }
        }
    }

    Box(
        modifier
            .fillMaxSize()
            .drawWithCache {
                val w = size.width
                val h = size.height
                val stops = listOf(color, color.copy(alpha = 0f))
                val left = Brush.radialGradient(stops, center = Offset.Zero, radius = w * .85f)
                val right = Brush.radialGradient(stops, center = Offset.Zero, radius = w * .80f)
                val bottom = Brush.radialGradient(stops, center = Offset.Zero, radius = w * .95f)

                onDrawBehind {
                    val t = time.floatValue

                    // Kiri dan kanan berlawanan fase: satu menyala, satu memudar.
                    val l = .5f + .5f * sin(t * .75f)
                    val rr = .5f + .5f * sin(t * .75f + PI.toFloat())
                    val flick = 1f + .07f * sin(t * 6.1f) * sin(t * 2.3f)

                    glowBlob(
                        left,
                        w * (.05f + .05f * sin(t * .5f)),
                        h * (.10f + .03f * sin(t * .9f)),
                        w * .85f,
                        (.06f + .36f * l) * flick,
                    )
                    glowBlob(
                        right,
                        w * (.97f - .05f * sin(t * .45f + 1f)),
                        h * (.18f + .03f * sin(t * .8f + 2f)),
                        w * .80f,
                        (.06f + .36f * rr) * flick,
                    )
                    glowBlob(
                        bottom,
                        w * (.5f + .18f * sin(t * .3f)),
                        h * 1.02f,
                        w * .95f,
                        .10f + .10f * (.5f + .5f * sin(t * .55f + 1.3f)),
                    )
                }
            }
    )
}

private fun DrawScope.glowBlob(brush: Brush, cx: Float, cy: Float, r: Float, alpha: Float) {
    translate(cx, cy) {
        drawCircle(
            brush = brush,
            radius = r,
            center = Offset.Zero,
            alpha = alpha.coerceIn(0f, 1f),
        )
    }
}
