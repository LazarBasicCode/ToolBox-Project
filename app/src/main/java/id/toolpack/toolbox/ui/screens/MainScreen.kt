package id.toolpack.toolbox.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Search
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import id.toolpack.toolbox.media.NowPlaying
import id.toolpack.toolbox.ui.components.BarHeight
import id.toolpack.toolbox.ui.components.GlassBottomBar
import id.toolpack.toolbox.ui.components.MiniHeight
import id.toolpack.toolbox.ui.components.MiniPlayer
import id.toolpack.toolbox.ui.components.NavTab
import id.toolpack.toolbox.ui.theme.FireGlow
import id.toolpack.toolbox.ui.theme.SkyBackdrop
import id.toolpack.toolbox.ui.theme.WallpaperBottom
import id.toolpack.toolbox.ui.theme.rememberSkyColor
import kotlin.math.roundToInt

private val Tabs = listOf(
    NavTab("Beranda", Icons.Rounded.Home),
    NavTab("Cari", Icons.Rounded.Search),
    NavTab("Pustaka", Icons.Rounded.LibraryMusic),
    NavTab("Kamu", Icons.Rounded.Person),
)

private val SideMargin = 14.dp
private val Gap = 10.dp

@Composable
fun MainScreen() {
    val sky = rememberSkyColor()
    // Semua yang ada di bawah kaca (langit + halaman) direkam ke sini, lalu dibiaskan oleh kaca.
    val backdrop = rememberLayerBackdrop {
        drawRect(WallpaperBottom)
        drawContent()
    }

    var tab by rememberSaveable { mutableIntStateOf(0) }
    var minimized by remember { mutableStateOf(false) }
    val collapse = animateFloatAsState(
        targetValue = if (minimized) 1f else 0f,
        animationSpec = spring(dampingRatio = .72f, stiffness = 260f),
        label = "navCollapse",
    )

    // Demo Mini Player; diganti state Media3 di Tahap 3.
    var now by remember { mutableStateOf<NowPlaying?>(null) }
    val lastNow = remember { mutableStateOf(now) }
    SideEffect { now?.let { lastNow.value = it } }

    BackHandler(enabled = tab != 0) { tab = 0 }

    // Bar mengecil saat scroll turun, membesar saat scroll naik.
    val scrollConnection = remember {
        object : NestedScrollConnection {
            var acc = 0f
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                val dy = available.y
                if (dy * acc < 0f) acc = 0f
                acc += dy
                if (acc < -48f) minimized = true else if (acc > 24f) minimized = false
                return Offset.Zero
            }
        }
    }

    val listStates = List(Tabs.size) { rememberLazyListState() }
    val navInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    Box(Modifier.fillMaxSize()) {
        Box(
            Modifier
                .fillMaxSize()
                .layerBackdrop(backdrop)
                .nestedScroll(scrollConnection)
        ) {
            SkyBackdrop(sky)
            FireGlow(sky)
            PageHost(active = tab == 0) {
                HomeScreen(
                    state = listStates[0],
                    playerVisible = now != null,
                    onToggleDemoPlayer = {
                        now = if (now == null) {
                            NowPlaying("Judul Lagu Contoh", "Artis Contoh", isPlaying = true, progress = .35f, explicit = true)
                        } else null
                    },
                )
            }
            PageHost(active = tab == 1) { SearchScreen(listStates[1]) }
            PageHost(active = tab == 2) { LibraryScreen(listStates[2]) }
            PageHost(active = tab == 3) { MeScreen(listStates[3]) }
        }

        // Lapisan kaca di atas konten: Mini Player + navbar.
        Box(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .padding(bottom = navInset + 8.dp)
        ) {
            AnimatedVisibility(
                visible = now != null,
                enter = slideInVertically { it } + fadeIn(),
                exit = slideOutVertically { it } + fadeOut(),
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .layout { m, c ->
                        val side = SideMargin.roundToPx()
                        val bar = BarHeight.roundToPx()
                        val gap = Gap.roundToPx()
                        val t = collapse.value
                        val startX = lerp(side.toFloat(), (side + bar + gap).toFloat(), t).roundToInt()
                        val lift = lerp((bar + gap).toFloat(), 0f, t).roundToInt()
                        val w = (c.maxWidth - startX - side).coerceAtLeast(0)
                        val p = m.measure(Constraints.fixed(w, MiniHeight.roundToPx()))
                        layout(c.maxWidth, p.height + lift) { p.place(startX, 0) }
                    },
            ) {
                lastNow.value?.let { s ->
                    MiniPlayer(
                        backdrop = backdrop,
                        state = s,
                        onToggle = { now = now?.copy(isPlaying = !now!!.isPlaying) },
                        onNext = { now = now?.copy(progress = 0f) },
                        onLike = { now = now?.copy(liked = !now!!.liked) },
                        onOpen = { /* Tahap 3: buka layar pemutar penuh */ },
                    )
                }
            }

            GlassBottomBar(
                backdrop = backdrop,
                tabs = Tabs,
                selected = tab,
                collapse = collapse,
                onSelect = { tab = it },
                onExpand = { minimized = false },
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(horizontal = SideMargin),
            )
        }
    }
}

/**
 * Satu halaman tab: fade + geser halus, lalu tidak digambar lagi setelah selesai memudar.
 * State scroll disimpan di luar (MainScreen), jadi posisi tidak hilang saat pindah tab.
 */
@Composable
private fun PageHost(active: Boolean, content: @Composable () -> Unit) {
    val alpha = remember { Animatable(if (active) 1f else 0f) }
    LaunchedEffect(active) {
        alpha.animateTo(if (active) 1f else 0f, tween(240, easing = FastOutSlowInEasing))
    }
    val visible by remember { derivedStateOf { alpha.value > 0f } }
    if (visible) {
        Box(
            Modifier
                .fillMaxSize()
                .graphicsLayer {
                    this.alpha = alpha.value
                    translationY = (1f - alpha.value) * .02f * size.height
                }
        ) { content() }
    }
}
