package id.toolpack.toolbox.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import id.toolpack.toolbox.ui.components.Caption
import id.toolpack.toolbox.ui.components.PageList
import id.toolpack.toolbox.ui.components.PageTitle
import id.toolpack.toolbox.ui.components.PrimaryPillButton
import id.toolpack.toolbox.ui.components.ToolboxCard
import id.toolpack.toolbox.ui.components.greeting
import id.toolpack.toolbox.ui.theme.Muted

private val Spectrum = listOf(
    Color(0xFFFF3B30), Color(0xFFFF9500), Color(0xFFFFCC00), Color(0xFF34C759),
    Color(0xFF32D2D6), Color(0xFF0A84FF), Color(0xFFAF52DE),
)

/** Kartu berpita warna: gampang melihat refraksi dan dispersi saat navbar melintas di atasnya. */
private fun LazyListScope.glassTestCard() {
    item {
        ToolboxCard {
            Text("Uji kaca", fontSize = 18.sp, fontWeight = FontWeight.Bold)
            Text("Geser halaman agar navbar melintasi pita warna ini.", color = Muted)
            Spacer(Modifier.height(14.dp))
            Row(Modifier.fillMaxWidth()) {
                Spectrum.forEach { Stripe(it) }
            }
        }
    }
}

@Composable
private fun RowScope.Stripe(color: Color) {
    Box(Modifier.weight(1f).height(72.dp).background(color))
}

@Composable
fun HomeScreen(state: LazyListState, playerVisible: Boolean, onToggleDemoPlayer: () -> Unit) {
    PageList(state) {
        item { PageTitle(greeting()) }
        item { Caption("Kerangka Tahap 1") }
        item {
            ToolboxCard {
                Text("Mini Player", fontSize = 18.sp, fontWeight = FontWeight.Bold)
                Text(
                    "Tombol ini hanya untuk mencoba tampilan Mini Player. " +
                        "Pemutar sungguhan (Media3) dipasang di Tahap 3.",
                    color = Muted,
                )
                Spacer(Modifier.height(14.dp))
                PrimaryPillButton(
                    label = if (playerVisible) "Sembunyikan Mini Player" else "Tampilkan Mini Player",
                    onClick = onToggleDemoPlayer,
                )
            }
        }
        glassTestCard()
        item { Caption("Dari Flutter") }
        items(listOf("Grid alat 2x2", "Kartu streak api", "TikTok Downloader", "Carousel Lanjutkan")) { name ->
            ToolboxCard {
                Text(name, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Text("Dibangun di Tahap 2", color = Muted)
            }
        }
    }
}

@Composable
fun SearchScreen(state: LazyListState) {
    PageList(state) {
        item { PageTitle("Cari") }
        glassTestCard()
        items(8) { i ->
            ToolboxCard {
                Text("Hasil contoh ${i + 1}", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Text("Pencarian pustaka dibangun di tahap berikutnya.", color = Muted)
            }
        }
    }
}

@Composable
fun LibraryScreen(state: LazyListState) {
    PageList(state) {
        item { PageTitle("Pustaka") }
        glassTestCard()
        items(10) { i ->
            ToolboxCard {
                Text("Berkas contoh ${i + 1}", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Text("Daftar dari Download/Toolpack dibaca lewat MediaStore di Tahap 2.", color = Muted)
            }
        }
    }
}

@Composable
fun MeScreen(state: LazyListState) {
    PageList(state) {
        item { PageTitle("Kamu") }
        items(6) { i ->
            ToolboxCard {
                Text("Pengaturan ${i + 1}", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Text("Halaman profil dan pengaturan.", color = Muted)
            }
        }
    }
}
