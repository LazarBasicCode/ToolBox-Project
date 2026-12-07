package id.toolpack.toolbox.ui.components

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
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
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

data class NavTab(val label: String, val icon: ImageVector)

val BarHeight = 64.dp
private val BarPad = 4.dp

// Dibuat sekali; spring() baru di dalam composable akan mengalokasi objek tiap recomposition.
private val SwitchSpring = spring<Float>(dampingRatio = .62f, stiffness = 380f)

/**
 * Navbar kaca melayang. [collapse] 0 = penuh, 1 = lingkaran kecil (saat scroll turun).
 *
 * Gelembung aktif bisa di-tap atau disentuh lalu digeser horizontal:
 *  - saat digeser, gelembung membesar dengan pegas dan mengikuti jari;
 *  - ikon di bawahnya dibiaskan lensa (ikon direkam ke backdrop kedua, lalu digabung);
 *  - saat dilepas, gelembung menempel ke tab terdekat dengan getaran ringan.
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

    // Posisi gelembung dalam satuan indeks tab (0f..n-1). Tidak ada recomposition saat berubah:
    // hanya dibaca di blok layout / graphicsLayer.
    val pos = remember { Animatable(selected.toFloat()) }
    // 0 = diam, 1 = sedang digeser (gelembung membesar).
    val grow = remember { Animatable(0f) }
    // Indeks yang mengikuti jari; -1 berarti tidak sedang digeser.
    val dragIndex = remember { mutableFloatStateOf(-1f) }

    // Ikon navbar direkam ke backdrop sendiri agar bisa dibiaskan oleh gelembung.
    val tabsBackdrop = rememberLayerBackdrop()
    val bubbleBackdrop = rememberCombinedBackdrop(backdrop, tabsBackdrop)

    LaunchedEffect(selected) {
        if (dragIndex.floatValue < 0f) pos.animateTo(selected.toFloat(), SwitchSpring)
    }

    // Tab yang sedang disorot; hanya memicu recomposition saat berpindah tab.
    val highlighted by remember(tabs.size) {
        derivedStateOf {
            val i = if (dragIndex.floatValue >= 0f) dragIndex.floatValue else pos.value
            i.roundToInt().coerceIn(0, tabs.size - 1)
        }
    }

    BoxWithConstraints(modifier.fillMaxWidth().height(BarHeight)) {
        val fullPx = constraints.maxWidth.toFloat()
        val hPx = with(density) { BarHeight.toPx() }
        val padPx = with(density) { BarPad.toPx() }
        val tabW = (fullPx - 2 * padPx) / tabs.size
        val bubbleH = (hPx - 2 * padPx).roundToInt()

        Box(
            Modifier
                .layout { m, _ ->
                    val w = lerp(fullPx, hPx, collapse.value).roundToInt()
                    val p = m.measure(Constraints.fixed(w, hPx.roundToInt()))
                    layout(w, p.height) { p.place(0, 0) }
                }
                .liquidGlass(backdrop, GlassPill, GlassStyles.Bar)
                .pointerInput(tabs.size, tabW, padPx) {
                    val last = (tabs.size - 1).toFloat()
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)

                        // Bar sedang berbentuk lingkaran: tap apa pun = membesarkan bar.
                        if (collapse.value > .5f) {
                            if (waitForUpOrCancellation() != null) onExpandNow()
                            return@awaitEachGesture
                        }

                        val slop = viewConfiguration.touchSlop
                        var dragging = false
                        var released = false
                        var baseIdx = 0f
                        var baseX = 0f
                        var idx = 0f
                        var lastTick = 0

                        while (true) {
                            val change = awaitPointerEvent().changes
                                .firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                released = true
                                break
                            }
                            val x = change.position.x

                            if (!dragging && abs(x - down.position.x) > slop) {
                                dragging = true
                                baseIdx = pos.value
                                baseX = x
                                idx = baseIdx
                                lastTick = idx.roundToInt()
                                dragIndex.floatValue = idx
                                scope.launch { grow.animateTo(1f, PressSpring) }
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                            if (dragging) {
                                change.consume()
                                idx = (baseIdx + (x - baseX) / tabW).coerceIn(0f, last)
                                dragIndex.floatValue = idx
                                val r = idx.roundToInt()
                                if (r != lastTick) {
                                    lastTick = r
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                }
                            }
                        }

                        if (dragging) {
                            val from = idx
                            val target = from.roundToInt().coerceIn(0, tabs.size - 1)
                            scope.launch {
                                pos.snapTo(from)
                                dragIndex.floatValue = -1f
                                pos.animateTo(target.toFloat(), SwitchSpring)
                            }
                            scope.launch { grow.animateTo(0f, PressSpring) }
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onSelectNow(target)
                        } else if (released) {
                            val i = ((down.position.x - padPx) / tabW).toInt()
                                .coerceIn(0, tabs.size - 1)
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onSelectNow(i)
                        }
                    }
                },
        ) {
            // Lapisan 1: ikon + label yang terlihat (memudar saat bar mengecil).
            TabItems(
                tabs = tabs,
                fullPx = fullPx,
                highlighted = highlighted,
                bright = false,
                onSemanticSelect = { onSelectNow(it) },
                modifier = Modifier.graphicsLayer {
                    alpha = (1f - collapse.value * 1.6f).coerceIn(0f, 1f)
                },
            )

            // Lapisan 2: salinan ikon (putih terang) yang tidak terlihat. Hanya direkam ke
            // tabsBackdrop supaya gelembung di atasnya bisa membiaskan ikon.
            TabItems(
                tabs = tabs,
                fullPx = fullPx,
                highlighted = highlighted,
                bright = true,
                onSemanticSelect = {},
                modifier = Modifier
                    .clearAndSetSemantics {}
                    .graphicsLayer { alpha = 0f }
                    .layerBackdrop(tabsBackdrop),
            )

            // Lapisan 3: gelembung kaca aktif, di atas ikon. Mengecil jadi bulatan saat bar
            // diminimalkan, dan membesar dengan pegas saat digeser.
            Box(
                Modifier
                    .fillMaxSize()
                    .layout { m, cs ->
                        val c = collapse.value
                        val d = dragIndex.floatValue
                        val idx = if (d >= 0f) d else pos.value
                        val w = lerp(tabW, hPx - 2 * padPx, c).roundToInt()
                        val x = lerp(padPx + idx * tabW, padPx, c).roundToInt()
                        val p = m.measure(Constraints.fixed(w, bubbleH))
                        layout(cs.maxWidth, cs.maxHeight) { p.place(x, padPx.roundToInt()) }
                    }
                    .liquidGlass(
                        backdrop = bubbleBackdrop,
                        shape = GlassPill,
                        style = GlassStyles.Bubble,
                        layerBlock = {
                            val g = grow.value
                            scaleX = 1f + .12f * g
                            scaleY = 1f + .20f * g
                        },
                    )
            )

            // Lapisan 4: ikon tab terpilih saat bar berbentuk lingkaran.
            Box(
                Modifier
                    .fillMaxSize()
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
}

/**
 * Baris ikon + label dengan lebar dikunci [fullPx] (tidak ikut menyempit saat bar mengecil;
 * hanya dipotong). [bright] = semua tab putih terang, dipakai untuk salinan yang direkam.
 */
@Composable
private fun TabItems(
    tabs: List<NavTab>,
    fullPx: Float,
    highlighted: Int,
    bright: Boolean,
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
            val tint = if (bright || on) Color.White else Color.White.copy(alpha = .62f)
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
