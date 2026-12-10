package id.toolpack.toolbox.ui.components

import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.util.lerp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberCombinedBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.shadow.InnerShadow
import com.kyant.backdrop.shadow.Shadow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/*
 * Struktur navbar mengikuti contoh resmi `LiquidBottomTabs` dari AndroidLiquidGlass (Kyant0,
 * Apache License 2.0): panel kaca, salinan panel tak terlihat yang direkam ke backdrop kedua, dan
 * gelembung kaca yang membiaskan salinan itu. Nilai pegas dan efek tekan/peregangan mengikuti
 * DampedDragAnimation di contoh yang sama. Lihat NOTICE.md.
 */

data class NavTab(val label: String, val icon: ImageVector)

val BarHeight = 64.dp
private val BarPad = 4.dp
private val BubbleHeight = 56.dp

// ---- Angka yang bisa disetel ------------------------------------------------------------
/** Skala gelembung saat ditekan. 78/56 = gelembung 78dp pada bar 64dp, jadi menjulur ke luar bar. */
private const val PressedScale = 78f / 56f
/** Lensa gelembung saat ditekan. Aman bila jumlah refraksi tidak jauh di atas tingginya. */
private val BubbleLensHeight = 14.dp
private val BubbleLensAmount = 18.dp
/** Kekuatan dispersi pelangi gelembung (0 = mati, 1 = bawaan library). */
private const val BubbleDispersion = 2.2f
/** Lensa panel (tepi bar). */
private val PanelLensHeight = 24.dp
private val PanelLensAmount = 24.dp
private const val PanelDispersion = 1.4f
private val PanelBlur = 10.dp
private val PanelTint = Color.White.copy(alpha = .10f)
// -----------------------------------------------------------------------------------------

private val ValueSpring = spring<Float>(dampingRatio = 1f, stiffness = 1000f, visibilityThreshold = .001f)
private val ProgressSpring = spring<Float>(dampingRatio = 1f, stiffness = 1000f, visibilityThreshold = .001f)
private val ScaleXSpring = spring<Float>(dampingRatio = .6f, stiffness = 250f, visibilityThreshold = .001f)
private val ScaleYSpring = spring<Float>(dampingRatio = .7f, stiffness = 250f, visibilityThreshold = .001f)
private val VelocitySpring = spring<Float>(dampingRatio = .5f, stiffness = 300f, visibilityThreshold = .01f)

/** Seluruh keadaan animasi gelembung. Hanya dibaca di blok layout/graphicsLayer/efek, bukan di komposisi. */
@Stable
private class BubbleAnim(private val scope: CoroutineScope, initial: Float) {
    /** Posisi gelembung dalam satuan indeks tab (0f..n-1) saat tidak digeser. */
    val pos = Animatable(initial)

    /** Indeks yang mengikuti jari; -1 berarti tidak sedang digeser. */
    val dragIndex = mutableFloatStateOf(-1f)

    /** 0 = diam, 1 = ditekan. Mengatur kekuatan lensa, highlight, dan bayangan. */
    val press = Animatable(0f, .001f)
    val sx = Animatable(1f, .001f)
    val sy = Animatable(1f, .001f)

    /** Kecepatan geser ternormalisasi, dipakai untuk efek peregangan. */
    val vel = mutableFloatStateOf(0f)

    private var releaseJob: Job? = null

    val value: Float get() = if (dragIndex.floatValue >= 0f) dragIndex.floatValue else pos.value

    fun beginDrag(idx: Float) {
        releaseJob?.cancel()
        vel.floatValue = 0f
        dragIndex.floatValue = idx
        scope.launch {
            launch { press.animateTo(1f, ProgressSpring) }
            launch { sx.animateTo(PressedScale, ScaleXSpring) }
            launch { sy.animateTo(PressedScale, ScaleYSpring) }
        }
    }

    fun release(from: Float, target: Int) {
        releaseJob = scope.launch {
            pos.snapTo(from)
            dragIndex.floatValue = -1f
            launch {
                animate(vel.floatValue, 0f, animationSpec = VelocitySpring) { v, _ -> vel.floatValue = v }
            }
            try {
                pos.animateTo(target.toFloat(), ValueSpring)
            } catch (e: CancellationException) {
                // Animasi pos bisa diganti animasi lain ke tujuan yang sama; hanya berhenti kalau job ini dibatalkan.
                if (!currentCoroutineContext().isActive) throw e
            }
            launch { press.animateTo(0f, ProgressSpring) }
            launch { sx.animateTo(1f, ScaleXSpring) }
            launch { sy.animateTo(1f, ScaleYSpring) }
        }
    }
}

private fun Modifier.barGeometry(collapse: State<Float>, fullPx: Float, hPx: Float): Modifier =
    this.layout { m, _ ->
        val w = lerp(fullPx, hPx, collapse.value).roundToInt()
        val p = m.measure(Constraints.fixed(w, hPx.roundToInt()))
        layout(w, p.height) { p.place(0, 0) }
    }

/**
 * Navbar kaca melayang. [collapse] 0 = penuh, 1 = lingkaran kecil (saat scroll turun).
 *
 * Gelembung aktif bisa di-tap atau disentuh lalu digeser. Gelembung menempel ke jari begitu
 * disentuh (tanpa menunggu ambang geser), membesar sampai keluar dari bar, membiaskan ikon
 * di bawahnya dengan dispersi warna, dan menempel ke tab terdekat saat dilepas.
 */
@Composable
fun GlassBottomBar(
    backdrop: Backdrop,
    tabs: List<NavTab>,
    selected: Int,
    collapse: State<Float>,
    onSelect: (Int) -> Unit,
    onExpand: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val onSelectNow by rememberUpdatedState(onSelect)
    val onExpandNow by rememberUpdatedState(onExpand)
    val selectedNow by rememberUpdatedState(selected)

    val anim = remember(scope) { BubbleAnim(scope, selected.toFloat()) }
    val tabsBackdrop = rememberLayerBackdrop()
    val bubbleBackdrop = rememberCombinedBackdrop(backdrop, tabsBackdrop)

    LaunchedEffect(selected) {
        if (anim.dragIndex.floatValue < 0f) anim.pos.animateTo(selected.toFloat(), ValueSpring)
    }

    // Tab yang sedang disorot; hanya memicu recomposition saat berpindah tab.
    val highlighted by remember(tabs.size) {
        derivedStateOf { anim.value.roundToInt().coerceIn(0, tabs.size - 1) }
    }

    val sdk = Build.VERSION.SDK_INT
    val glassSupported = sdk >= Build.VERSION_CODES.S

    BoxWithConstraints(modifier.fillMaxWidth().height(BarHeight)) {
        val fullPx = constraints.maxWidth.toFloat()
        val hPx = with(density) { BarHeight.toPx() }
        val padPx = with(density) { BarPad.toPx() }
        val tabW = (fullPx - 2 * padPx) / tabs.size
        val bubbleH = with(density) { BubbleHeight.toPx() }.roundToInt()

        // ---- 1. Panel kaca dengan ikon yang terlihat; semua gestur ada di sini ----
        Box(
            Modifier
                .barGeometry(collapse, fullPx, hPx)
                .then(
                    if (glassSupported) {
                        Modifier.drawBackdrop(
                            backdrop = backdrop,
                            shape = { GlassPill },
                            effects = {
                                vibrancy()
                                blur(PanelBlur.toPx())
                                if (sdk >= Build.VERSION_CODES.TIRAMISU) {
                                    lensDispersion(
                                        PanelLensHeight.toPx(),
                                        PanelLensAmount.toPx(),
                                        false,
                                        PanelDispersion,
                                    )
                                }
                            },
                            layerBlock = {
                                val s = lerp(1f, 1f + 16.dp.toPx() / size.width, anim.press.value)
                                scaleX = s
                                scaleY = s
                            },
                            onDrawSurface = { drawRect(PanelTint) },
                        )
                    } else {
                        Modifier.clip(GlassPill).background(Color(0xE61C1D1F))
                    }
                )
                .pointerInput(tabs.size, tabW, padPx) {
                    val last = (tabs.size - 1).toFloat()
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)

                        // Bar sedang berbentuk lingkaran: tap apa pun = membesarkan bar.
                        if (collapse.value > .5f) {
                            if (waitForUpOrCancellation() != null) onExpandNow()
                            return@awaitEachGesture
                        }

                        // Gelembung langsung menempel ke jari begitu disentuh. Kalau jari mendarat
                        // di atas gelembung, selisih posisinya dipertahankan agar tidak melompat.
                        val startFinger = (down.position.x - padPx) / tabW - .5f
                        val grab = if (abs(startFinger - anim.value) <= .5f) anim.value - startFinger else 0f
                        var idx = (startFinger + grab).coerceIn(0f, last)
                        var lastTick = idx.roundToInt()
                        var released = false
                        anim.beginDrag(idx)
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)

                        while (true) {
                            val change = awaitPointerEvent().changes
                                .firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                released = true
                                break
                            }
                            change.consume()
                            val prev = idx
                            idx = ((change.position.x - padPx) / tabW - .5f + grab).coerceIn(0f, last)
                            anim.dragIndex.floatValue = idx

                            val dt = (change.uptimeMillis - change.previousUptimeMillis) / 1000f
                            if (dt > 0f) {
                                val v = (idx - prev) / dt / max(last, 1f)
                                anim.vel.floatValue += (v - anim.vel.floatValue) * .4f
                            }

                            val r = idx.roundToInt()
                            if (r != lastTick) {
                                lastTick = r
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                        }

                        // Dilepas: tempel ke tab terdekat. Dibatalkan: kembali ke tab terpilih.
                        val target = if (released) idx.roundToInt().coerceIn(0, tabs.size - 1) else selectedNow
                        anim.release(idx, target)
                        if (released) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onSelectNow(target)
                        }
                    }
                },
        ) {
            TabItems(
                tabs = tabs,
                fullPx = fullPx,
                highlighted = highlighted,
                bright = false,
                contentScale = { 1f },
                onSemanticSelect = { onSelectNow(it) },
                modifier = Modifier.graphicsLayer {
                    alpha = (1f - collapse.value * 1.6f).coerceIn(0f, 1f)
                },
            )
        }

        if (glassSupported) {
            // ---- 2. Salinan panel yang tidak terlihat (alpha 0), hanya direkam ke tabsBackdrop ----
            // Berisi panel kaca + ikon terang, dengan lensa yang membesar mengikuti tekanan. Gelembung
            // membiaskan salinan ini, sehingga ikon di dalam gelembung ikut terbiaskan dan membesar.
            Box(
                Modifier
                    .barGeometry(collapse, fullPx, hPx)
                    .clearAndSetSemantics {}
                    .alpha(0f)
                    .layerBackdrop(tabsBackdrop)
                    .drawBackdrop(
                        backdrop = backdrop,
                        shape = { GlassPill },
                        effects = {
                            val p = anim.press.value
                            vibrancy()
                            blur(PanelBlur.toPx())
                            if (sdk >= Build.VERSION_CODES.TIRAMISU) {
                                lensDispersion(
                                    PanelLensHeight.toPx() * p,
                                    PanelLensAmount.toPx() * p,
                                    false,
                                    PanelDispersion,
                                )
                            }
                        },
                        highlight = { Highlight.Default.copy(alpha = anim.press.value) },
                        onDrawSurface = { drawRect(PanelTint) },
                    ),
            ) {
                TabItems(
                    tabs = tabs,
                    fullPx = fullPx,
                    highlighted = highlighted,
                    bright = true,
                    contentScale = { lerp(1f, 1.2f, anim.press.value) },
                    onSemanticSelect = {},
                    modifier = Modifier,
                )
            }

            // ---- 3. Gelembung kaca aktif: saudara dari panel, jadi bebas keluar dari batas bar ----
            Box(
                Modifier
                    .fillMaxSize()
                    .layout { m, cs ->
                        val c = collapse.value
                        val w = lerp(tabW, hPx - 2 * padPx, c).roundToInt()
                        val x = lerp(padPx + anim.value * tabW, padPx, c).roundToInt()
                        val y = ((hPx - bubbleH) / 2f).roundToInt()
                        val p = m.measure(Constraints.fixed(w, bubbleH))
                        layout(cs.maxWidth, cs.maxHeight) { p.place(x, y) }
                    }
                    .drawBackdrop(
                        backdrop = bubbleBackdrop,
                        shape = { GlassPill },
                        effects = {
                            val p = anim.press.value
                            if (sdk >= Build.VERSION_CODES.TIRAMISU) {
                                lensDispersion(
                                    BubbleLensHeight.toPx() * p,
                                    BubbleLensAmount.toPx() * p,
                                    false,
                                    BubbleDispersion,
                                )
                            }
                        },
                        highlight = { Highlight.Default.copy(alpha = anim.press.value) },
                        shadow = { Shadow(alpha = anim.press.value) },
                        innerShadow = {
                            val p = anim.press.value
                            InnerShadow(radius = 8.dp * p, alpha = p)
                        },
                        layerBlock = {
                            // Membesar saat ditekan, lalu meregang/menipis sesuai kecepatan geser.
                            val v = anim.vel.floatValue / 10f
                            scaleX = anim.sx.value / (1f - (v * .75f).coerceIn(-.2f, .2f))
                            scaleY = anim.sy.value * (1f - (v * .25f).coerceIn(-.2f, .2f))
                        },
                        onDrawSurface = {
                            val p = anim.press.value
                            drawRect(Color.White.copy(alpha = .10f), alpha = 1f - p)
                            drawRect(Color.Black.copy(alpha = .03f * p))
                        },
                    ),
            )
        } else {
            // API < 31: gelembung polos tanpa lensa.
            Box(
                Modifier
                    .fillMaxSize()
                    .layout { m, cs ->
                        val c = collapse.value
                        val w = lerp(tabW, hPx - 2 * padPx, c).roundToInt()
                        val x = lerp(padPx + anim.value * tabW, padPx, c).roundToInt()
                        val y = ((hPx - bubbleH) / 2f).roundToInt()
                        val p = m.measure(Constraints.fixed(w, bubbleH))
                        layout(cs.maxWidth, cs.maxHeight) { p.place(x, y) }
                    }
                    .clip(GlassPill)
                    .background(Color.White.copy(alpha = .14f))
            )
        }

        // ---- 4. Ikon tab terpilih saat bar berbentuk lingkaran (di atas gelembung) ----
        Box(
            Modifier
                .barGeometry(collapse, fullPx, hPx)
                .graphicsLayer { alpha = ((collapse.value - .45f) / .55f).coerceIn(0f, 1f) },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                tabs[selected].icon,
                contentDescription = tabs[selected].label,
                tint = Color.White,
                modifier = Modifier.size(26.dp),
            )
        }
    }
}

/**
 * Baris ikon + label dengan lebar dikunci [fullPx] (tidak ikut menyempit saat bar mengecil;
 * hanya dipotong). [bright] = semua tab putih terang (salinan yang direkam).
 * [contentScale] membesarkan isi tab, dipakai agar ikon di dalam gelembung ikut membesar.
 */
@Composable
private fun TabItems(
    tabs: List<NavTab>,
    fullPx: Float,
    highlighted: Int,
    bright: Boolean,
    contentScale: () -> Float,
    onSemanticSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .layout { m, cs ->
                val p = m.measure(Constraints.fixed(fullPx.roundToInt(), cs.maxHeight))
                layout(cs.maxWidth, cs.maxHeight) { p.place(0, 0) }
            }
            .padding(horizontal = BarPad),
    ) {
        tabs.forEachIndexed { i, tab ->
            val on = i == highlighted
            val tint = if (bright || on) Color.White else Color(0xFFB4B4B8)
            Column(
                Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .semantics(mergeDescendants = true) {
                        role = Role.Tab
                        this.selected = on
                        onClick(label = tab.label) {
                            onSemanticSelect(i)
                            true
                        }
                    }
                    .graphicsLayer {
                        val s = contentScale()
                        scaleX = s
                        scaleY = s
                    },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Icon(
                    tab.icon,
                    contentDescription = tab.label,
                    tint = tint,
                    modifier = Modifier.size(24.dp),
                )
                Text(
                    tab.label,
                    color = tint,
                    fontSize = 10.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                )
            }
        }
    }
}
