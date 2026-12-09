package id.toolpack.toolbox.ui.components

import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.drawOutline
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.highlight.HighlightStyle
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** Bentuk pil penuh. Harus [CornerBasedShape] karena efek lensa mensyaratkannya. */
val GlassPill: CornerBasedShape = RoundedCornerShape(percent = 50)

/** Pegas bersama, dibuat sekali supaya tidak mengalokasi objek baru tiap animasi. */
internal val PressSpring = spring<Float>(dampingRatio = .5f, stiffness = 300f)

/**
 * Parameter visual kaca.
 *
 *  - [refractionHeight], [refractionAmount], [depthEffect]: lensa refraktif.
 *  - [chromatic]: kekuatan dispersi warna 7 spektrum. 0 = mati, 1 = bawaan library, >1 = lebih kuat.
 *  - [rimColor], [rimStrength], [rimAngleDeg], [rimFalloff], [rimWidth]: rim light berarah
 *    (shader highlight bawaan library: intensitas = |dot(normal tepi, arah cahaya)|^falloff).
 */
data class GlassStyle(
    val blur: Dp = 4.dp,
    val refractionHeight: Dp = 16.dp,
    val refractionAmount: Dp = 32.dp,
    val depthEffect: Boolean = false,
    val chromatic: Float = 1f,
    val tint: Color = Color.White.copy(alpha = .10f),
    val rimColor: Color = Color.White,
    val rimStrength: Float = .5f,
    val rimAngleDeg: Float = 45f,
    val rimFalloff: Float = 1f,
    val rimWidth: Dp = 1.dp,
)

object GlassStyles {
    val Default = GlassStyle()

    // Navbar: kaca abu buram, blur tebal, dispersi sedang di tepi.
    val Bar = GlassStyle(
        blur = 10.dp, refractionHeight = 20.dp, refractionAmount = 46.dp,
        chromatic = 1.6f, tint = Color.White.copy(alpha = .10f), rimStrength = .55f,
    )

    // Gelembung aktif: lensa kuat dengan dispersi pelangi di tepi.
    val Bubble = GlassStyle(
        blur = 0.5.dp, refractionHeight = 28.dp, refractionAmount = 64.dp,
        depthEffect = true, chromatic = 2.4f, tint = Color.White.copy(alpha = .10f),
        rimStrength = .8f, rimWidth = 1.2.dp,
    )

    // Mini player: kaca gelap kebiruan, rim terang di kiri atas dan kanan bawah.
    val Mini = GlassStyle(
        blur = 10.dp, refractionHeight = 14.dp, refractionAmount = 28.dp,
        chromatic = 1.2f, tint = Color(0x66060B1C), rimColor = Color(0xFFCFE0FF),
        rimStrength = .8f, rimWidth = 1.2.dp,
    )

    val Button = GlassStyle(
        blur = 2.dp, refractionHeight = 12.dp, refractionAmount = 20.dp,
        chromatic = 1.2f, tint = Color.White.copy(alpha = .12f),
    )
}

/**
 * Menyimpan outline dan brush permukaan kaca supaya tidak dibuat ulang tiap frame saat
 * LazyColumn di-scroll. Isi cache hanya dihitung ulang kalau ukuran, density, atau arah layout berubah.
 *
 * Rim light di API 31+ digambar oleh library (shader highlight), jadi cache ini hanya menggambar
 * tint + kilau atas. Rim buatan sendiri ([withRim]) hanya dipakai pada fallback API < 31.
 */
internal class GlassSurfaceCache(
    private val shape: CornerBasedShape,
    private val style: GlassStyle,
) {
    private var cw = -1f
    private var ch = -1f
    private var cDensity = -1f
    private var cDir: LayoutDirection? = null

    private lateinit var outline: Outline
    private lateinit var sheen: Brush
    private lateinit var rim: Brush
    private lateinit var rimStroke: Stroke
    private lateinit var fallbackFill: Brush

    fun draw(scope: DrawScope, fallbackBase: Boolean = false, withRim: Boolean = false) {
        with(scope) {
            if (size.width != cw || size.height != ch ||
                density != cDensity || layoutDirection != cDir
            ) {
                rebuild(scope)
            }
            if (fallbackBase) drawRect(fallbackFill)
            drawOutline(outline, color = style.tint)
            drawOutline(outline, brush = sheen)
            if (withRim) drawOutline(outline, brush = rim, style = rimStroke)
        }
    }

    private fun rebuild(scope: DrawScope) {
        with(scope) {
            cw = size.width
            ch = size.height
            cDensity = density
            cDir = layoutDirection

            outline = shape.createOutline(size, layoutDirection, this)

            sheen = Brush.verticalGradient(
                colors = listOf(Color.White.copy(alpha = .14f), Color.Transparent),
                startY = 0f,
                endY = size.height * .5f,
            )

            val a = Math.toRadians(style.rimAngleDeg.toDouble())
            val dir = Offset(cos(a).toFloat(), sin(a).toFloat())
            val center = Offset(size.width / 2f, size.height / 2f)
            val extent = abs(dir.x) * size.width / 2f + abs(dir.y) * size.height / 2f
            val s = style.rimStrength.coerceIn(0f, 1f)
            val c = style.rimColor
            rim = Brush.linearGradient(
                0f to c.copy(alpha = s),
                .38f to c.copy(alpha = s * .08f),
                .62f to c.copy(alpha = s * .08f),
                1f to c.copy(alpha = s),
                start = center - dir * extent,
                end = center + dir * extent,
            )
            rimStroke = Stroke(width = style.rimWidth.toPx())

            fallbackFill = Brush.verticalGradient(
                listOf(Color(0xE62A2B2E), Color(0xE61A1B1D))
            )
        }
    }
}

/**
 * Permukaan liquid glass dengan tiga tingkat dukungan perangkat:
 *  - API 33+  : vibrancy + blur + lensa refraktif dengan dispersi (AGSL) + rim light shader
 *  - API 31-32: vibrancy + blur + rim light polos (RuntimeShader belum ada)
 *  - API 26-30: panel gelap transparan + rim light gradien (tanpa blur)
 *
 * Fungsi ini @Composable supaya lambda `shape`, `effects`, dan `highlight` di-memoize oleh
 * compiler Compose (strong skipping): modifier backdrop tidak dianggap berubah dan efeknya
 * tidak dibangun ulang tiap recomposition.
 *
 * [layerBlock] dipakai untuk transformasi (mis. skala saat ditekan) tanpa ikut
 * menskalakan isi backdrop. Kalau null, tidak dibuat graphicsLayer tambahan.
 */
@Composable
fun Modifier.liquidGlass(
    backdrop: Backdrop,
    shape: CornerBasedShape,
    style: GlassStyle = GlassStyles.Default,
    layerBlock: (GraphicsLayerScope.() -> Unit)? = null,
): Modifier {
    val cache = remember(shape, style) { GlassSurfaceCache(shape, style) }
    val highlight = remember(style) {
        Highlight(
            width = style.rimWidth,
            alpha = 1f,
            style = HighlightStyle.Default(
                color = style.rimColor.copy(alpha = style.rimStrength.coerceIn(0f, 1f)),
                angle = style.rimAngleDeg,
                falloff = style.rimFalloff,
            ),
        )
    }
    val sdk = Build.VERSION.SDK_INT
    return if (sdk >= Build.VERSION_CODES.S) {
        this.drawBackdrop(
            backdrop = backdrop,
            shape = { shape },
            effects = {
                vibrancy()
                blur(style.blur.toPx())
                if (sdk >= Build.VERSION_CODES.TIRAMISU) {
                    val h = style.refractionHeight.toPx()
                    val a = style.refractionAmount.toPx()
                    if (style.chromatic > 0f) {
                        lensDispersion(h, a, style.depthEffect, style.chromatic)
                    } else {
                        lens(h, a, style.depthEffect, false)
                    }
                }
            },
            highlight = { highlight },
            layerBlock = layerBlock,
            onDrawSurface = { cache.draw(this) },
        )
    } else {
        this
            .clip(shape)
            .drawBehind { cache.draw(this, fallbackBase = true, withRim = true) }
    }
}

/** Tombol bulat kaca dengan efek tekan membal (skala hanya pada kaca, bukan pada backdrop). */
@Composable
fun GlassIconButton(
    backdrop: Backdrop,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    size: Dp = 44.dp,
    style: GlassStyle = GlassStyles.Button,
    content: @Composable () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val press = remember { Animatable(0f) }
    Box(
        modifier
            .size(size)
            .liquidGlass(
                backdrop = backdrop,
                shape = CircleShape,
                style = style,
                layerBlock = {
                    val s = 1f + .14f * press.value
                    scaleX = s
                    scaleY = s
                },
            )
            .pointerInput(onClick) {
                detectTapGestures(
                    onPress = {
                        scope.launch { press.animateTo(1f, PressSpring) }
                        tryAwaitRelease()
                        scope.launch { press.animateTo(0f, PressSpring) }
                    },
                    onTap = { onClick() },
                )
            },
        contentAlignment = Alignment.Center,
    ) { content() }
}
