package id.toolpack.toolbox.ui.components

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Box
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
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.util.lerp
import com.kyant.backdrop.Backdrop
import kotlin.math.roundToInt

data class NavTab(val label: String, val icon: ImageVector)

val BarHeight = 64.dp
private val BarPad = 4.dp

/**
 * Navbar kaca melayang. [collapse] 0 = penuh, 1 = lingkaran kecil (saat scroll turun).
 * Gelembung indikator berpindah dengan pegas dan memakai lensa refraktif + dispersi.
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
    val pos = remember { Animatable(selected.toFloat()) }
    LaunchedEffect(selected) {
        pos.animateTo(selected.toFloat(), spring(dampingRatio = .62f, stiffness = 380f))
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
                .pointerInput(Unit) {
                    detectTapGestures { if (collapse.value > .5f) onExpand() }
                },
        ) {
            // Gelembung indikator (di belakang ikon). Mengecil jadi bulatan saat bar diminimalkan.
            Box(
                Modifier
                    .fillMaxSize()
                    .layout { m, cs ->
                        val c = collapse.value
                        val w = lerp(tabW, hPx - 2 * padPx, c).roundToInt()
                        val x = lerp(padPx + pos.value * tabW, padPx, c).roundToInt()
                        val p = m.measure(Constraints.fixed(w, bubbleH))
                        layout(cs.maxWidth, cs.maxHeight) { p.place(x, padPx.roundToInt()) }
                    }
                    .liquidGlass(backdrop, GlassPill, GlassStyles.Bubble)
            )

            // Baris tab penuh: lebarnya dikunci, hanya dipotong oleh bar yang mengecil.
            Row(
                Modifier
                    .graphicsLayer { alpha = (1f - collapse.value * 1.6f).coerceIn(0f, 1f) }
                    .layout { m, cs ->
                        val p = m.measure(Constraints.fixed(fullPx.roundToInt(), cs.maxHeight))
                        layout(cs.maxWidth, cs.maxHeight) { p.place(0, 0) }
                    }
                    .padding(horizontal = BarPad),
            ) {
                tabs.forEachIndexed { i, tab ->
                    val on = i == selected
                    val tint = if (on) Color.White else Color.White.copy(alpha = .62f)
                    Column(
                        Modifier
                            .weight(1f)
                            .fillMaxHeight()
                            .clickable(interactionSource = null, indication = null) {
                                if (collapse.value < .5f) onSelect(i) else onExpand()
                            },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Icon(tab.icon, contentDescription = tab.label, tint = tint, modifier = Modifier.size(24.dp))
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

            // Ikon tab terpilih saat bar berbentuk lingkaran.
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
