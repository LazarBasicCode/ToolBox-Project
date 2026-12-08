package id.toolpack.toolbox.ui.components

import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.spring
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.util.fastCoerceIn
import androidx.compose.ui.util.fastRoundToInt
import androidx.compose.ui.util.lerp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberCombinedBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.shadow.InnerShadow
import com.kyant.backdrop.shadow.Shadow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.sign

data class NavTab(
    val label: String,
    val icon: ImageVector,
    /** Ikon saat tab terpilih (mis. Beranda terisi). Default sama dengan [icon]. */
    val iconSelected: ImageVector = icon,
)

/** Tinggi bar Auvalys (varian penuh). Lensa = 0,875 x bar = 63dp, seperti demo Kyant (56/64). */
val BarHeight = 72.dp
private val BarPad = 4.dp
private val BubbleHeight = 63.dp

private val TintOn = Color(0xFFF4F4F6)
private val TintOff = Color(0xFFF4F4F6).copy(alpha = .62f)

// Permukaan salinan bar yang dibiaskan lensa; selaras dengan isi kaca bar (putih ~10%).
private val LensSurface = Color.White.copy(alpha = .10f)

/**
 * Navbar kaca melayang bergaya Auvalys. [collapse] 0 = penuh, 1 = lingkaran kecil (saat scroll turun).
 *
 * Susunan mengikuti demo LiquidBottomTabs (Kyant0/AndroidLiquidGlass), yang juga dasar navbar Auvalys:
 *  1. bar kaca + ikon/label yang terlihat (ikon 26dp, label 11sp semibold, jarak 2dp);
 *  2. salinan bar yang tidak terlihat (alpha 0) berisi ikon putih membesar 1,2x, hanya direkam ke
 *     [rememberLayerBackdrop] supaya bisa dibiaskan;
 *  3. gelembung/lensa: [drawBackdrop] di atas backdrop gabungan (halaman + salinan), lensa
 *     10dp/14dp x progres tekan dengan dispersi warna, membesar 78/56 saat ditekan, meregang
 *     mengikuti kecepatan geser, dengan pegas Auvalys (lihat [DampedDragAnimation]).
 *
 * Drag hanya dimulai dari gelembung; tap pada tab lain memindahkan gelembung dengan pegas (0,86 / 380).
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
    val animationScope = rememberCoroutineScope()
    val onSelectNow by rememberUpdatedState(onSelect)
    val onExpandNow by rememberUpdatedState(onExpand)
    val selectedNow by rememberUpdatedState(selected)
    val n = tabs.size

    val tabsBackdrop = rememberLayerBackdrop()
    val bubbleBackdrop = rememberCombinedBackdrop(backdrop, tabsBackdrop)
    val collapsed by remember { derivedStateOf { collapse.value > .5f } }
    val useGlass = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

    BoxWithConstraints(modifier.fillMaxWidth().height(BarHeight)) {
        val fullPx = constraints.maxWidth.toFloat()
        val hPx = with(density) { BarHeight.toPx() }
        val padPx = with(density) { BarPad.toPx() }
        val tabW = (fullPx - 2 * padPx) / n
        val tabWState = rememberUpdatedState(tabW)
        val tabWDp = with(density) { tabW.toDp() }

        // Geseran ekstra ("karet") saat jari menarik panel; kembali dengan spring(1, 300).
        val offsetAnimation = remember { Animatable(0f) }
        val panelOffset by remember(density) {
            derivedStateOf {
                val fraction = (offsetAnimation.value / fullPx).fastCoerceIn(-1f, 1f)
                with(density) { 4f.dp.toPx() } * fraction.sign * EaseOut.transform(abs(fraction))
            }
        }

        var currentIndex by remember { mutableIntStateOf(selected) }
        val lastTick = remember { intArrayOf(selected) }

        val drag = remember(animationScope, n) {
            DampedDragAnimation(
                animationScope = animationScope,
                initialValue = selected.toFloat(),
                valueRange = 0f..(n - 1).toFloat(),
                visibilityThreshold = 0.001f,
                initialScale = 1f,
                pressedScale = 78f / 56f,
                onDragStarted = {},
                onDragStopped = {
                    val target = targetValue.fastRoundToInt().fastCoerceIn(0, n - 1)
                    currentIndex = target
                    animateToValue(target.toFloat())
                    animationScope.launch {
                        offsetAnimation.animateTo(0f, spring(1f, 300f, 0.5f))
                    }
                },
                onDrag = { _, dragAmount ->
                    updateValue(
                        (targetValue + dragAmount.x / tabWState.value)
                            .fastCoerceIn(0f, (n - 1).toFloat())
                    )
                    val r = targetValue.fastRoundToInt()
                    if (r != lastTick[0]) {
                        lastTick[0] = r
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    }
                    animationScope.launch {
                        offsetAnimation.snapTo(offsetAnimation.value + dragAmount.x)
                    }
                },
            )
        }

        // Sinkron dengan state luar (mis. tab diganti dari tempat lain).
        LaunchedEffect(Unit) {
            snapshotFlow { selectedNow }.collectLatest { currentIndex = it }
        }
        // Tap pada tab / lepas drag -> gelembung meluncur ke tab, lalu beritahu pemanggil.
        LaunchedEffect(drag) {
            snapshotFlow { currentIndex }
                .drop(1)
                .collectLatest { index ->
                    lastTick[0] = index
                    drag.animateToValue(index.toFloat())
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onSelectNow(index)
                }
        }

        val interactiveHighlight = remember(animationScope) {
            InteractiveHighlight(
                animationScope = animationScope,
                position = { size, _ ->
                    Offset(
                        padPx + (drag.value + 0.5f) * tabWState.value + panelOffset,
                        size.height / 2f,
                    )
                },
            )
        }

        // Tab yang sedang disorot; hanya memicu recomposition saat berpindah tab.
        val highlighted by remember(n) {
            derivedStateOf { drag.value.fastRoundToInt().fastCoerceIn(0, n - 1) }
        }

        Box(
            Modifier
                .layout { m, _ ->
                    val w = lerp(fullPx, hPx, collapse.value).fastRoundToInt()
                    val p = m.measure(Constraints.fixed(w, hPx.fastRoundToInt()))
                    layout(w, p.height) { p.place(0, 0) }
                }
                .graphicsLayer { translationX = panelOffset }
                .liquidGlass(
                    backdrop = backdrop,
                    shape = GlassPill,
                    style = GlassStyles.Bar,
                    layerBlock = {
                        // Bar melebar 16dp saat ditekan.
                        val s = lerp(1f, 1f + 16.dp.toPx() / size.width, drag.pressProgress)
                        scaleX = s
                        scaleY = s
                    },
                )
                .then(interactiveHighlight.modifier)
                .pointerInput(Unit) {
                    // Bar sedang berbentuk lingkaran: tap apa pun = membesarkan bar.
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        if (collapse.value <= .5f) return@awaitEachGesture
                        if (waitForUpOrCancellation() != null) onExpandNow()
                    }
                },
            contentAlignment = Alignment.CenterStart,
        ) {
            // Lapisan 1: ikon + label yang terlihat (memudar saat bar mengecil).
            TabRow(
                tabs = tabs,
                fullPx = fullPx,
                highlighted = highlighted,
                accent = false,
                scale = { 1f },
                enabled = !collapsed,
                onTab = { currentIndex = it },
                modifier = Modifier.graphicsLayer {
                    alpha = (1f - collapse.value * 1.6f).fastCoerceIn(0f, 1f)
                },
            )

            // Lapisan 2: salinan bar tak terlihat; hanya direkam ke tabsBackdrop.
            if (useGlass && !collapsed) {
                Box(
                    Modifier
                        .fillMaxSize()
                        .clearAndSetSemantics {}
                        .alpha(0f)
                        .layerBackdrop(tabsBackdrop)
                        .drawBackdrop(
                            backdrop = backdrop,
                            shape = { GlassPill },
                            effects = {
                                val p = drag.pressProgress
                                vibrancy()
                                blur(8f.dp.toPx())
                                lens(24f.dp.toPx() * p, 24f.dp.toPx() * p)
                            },
                            highlight = {
                                Highlight.Default.copy(alpha = drag.pressProgress)
                            },
                            onDrawSurface = { drawRect(LensSurface) },
                        ),
                ) {
                    TabRow(
                        tabs = tabs,
                        fullPx = fullPx,
                        highlighted = -1,
                        accent = true,
                        scale = { lerp(1f, 1.2f, drag.pressProgress) },
                        enabled = false,
                        onTab = {},
                    )
                }
            }

            // Lapisan 3: gelembung / lensa. Hanya aktif saat bar penuh.
            if (!collapsed) {
                val bubble = Modifier
                    .requiredWidth(tabWDp)
                    .height(BubbleHeight)
                    .graphicsLayer { translationX = padPx + drag.value * tabW }
                    .then(interactiveHighlight.gestureModifier)
                    .then(drag.modifier)
                if (useGlass) {
                    Box(
                        bubble.drawBackdrop(
                            backdrop = bubbleBackdrop,
                            shape = { GlassPill },
                            effects = {
                                val p = drag.pressProgress
                                lens(
                                    10f.dp.toPx() * p,
                                    14f.dp.toPx() * p,
                                    chromaticAberration = true,
                                )
                            },
                            highlight = {
                                Highlight.Default.copy(alpha = drag.pressProgress)
                            },
                            shadow = { Shadow(alpha = drag.pressProgress) },
                            innerShadow = {
                                val p = drag.pressProgress
                                InnerShadow(radius = 8f.dp * p, alpha = p)
                            },
                            layerBlock = {
                                scaleX = drag.scaleX
                                scaleY = drag.scaleY
                                val velocity = drag.velocity / 10f
                                scaleX /= 1f - (velocity * 0.75f).fastCoerceIn(-0.2f, 0.2f)
                                scaleY *= 1f - (velocity * 0.25f).fastCoerceIn(-0.2f, 0.2f)
                            },
                            onDrawSurface = {
                                val p = drag.pressProgress
                                // Diam: pil sorot tipis (putih 8% + garis gradien 1,5dp), seperti Auvalys.
                                drawRect(Color.White.copy(alpha = .08f), alpha = 1f - p)
                                val sw = 1.5f.dp.toPx()
                                drawRoundRect(
                                    brush = Brush.horizontalGradient(
                                        listOf(
                                            Color.White.copy(alpha = .15f),
                                            Color.White.copy(alpha = .15f),
                                            Color.Transparent,
                                        )
                                    ),
                                    topLeft = Offset(sw / 2f, sw / 2f),
                                    size = Size(size.width - sw, size.height - sw),
                                    cornerRadius = CornerRadius(size.height / 2f),
                                    style = Stroke(sw),
                                    alpha = 1f - p,
                                )
                                drawRect(Color.Black.copy(alpha = 0.03f * p))
                            },
                        )
                    )
                } else {
                    // Android 8-11: tanpa backdrop, cukup pil putih tipis yang membesar.
                    Box(
                        bubble
                            .graphicsLayer {
                                scaleX = drag.scaleX
                                scaleY = drag.scaleY
                            }
                            .clip(GlassPill)
                            .drawBehind {
                                drawRect(Color.White.copy(alpha = .10f + .10f * drag.pressProgress))
                            }
                    )
                }
            }

            // Lapisan 4: ikon tab terpilih saat bar berbentuk lingkaran.
            Box(
                Modifier
                    .fillMaxSize()
                    .graphicsLayer { alpha = ((collapse.value - .45f) / .55f).fastCoerceIn(0f, 1f) },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    tabs[selected].iconSelected,
                    contentDescription = tabs[selected].label,
                    tint = TintOn,
                    modifier = Modifier.size(26.dp),
                )
            }
        }
    }
}

/**
 * Baris ikon + label dengan lebar dikunci [fullPx] (tidak ikut menyempit saat bar mengecil; hanya
 * dipotong). [accent] = semua tab putih terang (salinan yang dibiaskan lensa).
 */
@Composable
private fun TabRow(
    tabs: List<NavTab>,
    fullPx: Float,
    highlighted: Int,
    accent: Boolean,
    scale: () -> Float,
    enabled: Boolean,
    onTab: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .layout { m, cs ->
                val p = m.measure(Constraints.fixed(fullPx.fastRoundToInt(), cs.maxHeight))
                layout(cs.maxWidth, cs.maxHeight) { p.place(0, 0) }
            }
            .padding(horizontal = BarPad),
    ) {
        tabs.forEachIndexed { i, tab ->
            val on = accent || i == highlighted
            val tint = if (on) TintOn else TintOff
            Column(
                Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .clip(GlassPill)
                    .clickable(
                        enabled = enabled,
                        interactionSource = null,
                        indication = null,
                        role = Role.Tab,
                        onClick = { onTab(i) },
                    )
                    .graphicsLayer {
                        val s = scale()
                        scaleX = s
                        scaleY = s
                    }
                    .semantics(mergeDescendants = true) { this.selected = i == highlighted },
                verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(
                    if (on) tab.iconSelected else tab.icon,
                    contentDescription = null,
                    tint = tint,
                    modifier = Modifier.size(26.dp),
                )
                Text(
                    tab.label,
                    color = tint,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                )
            }
        }
    }
}
