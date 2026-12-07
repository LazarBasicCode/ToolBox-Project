package id.toolpack.toolbox.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import id.toolpack.toolbox.ui.theme.CardColor
import id.toolpack.toolbox.ui.theme.Muted
import id.toolpack.toolbox.ui.theme.white
import java.time.LocalTime

/** Daftar satu halaman: padding atas mengikuti status bar, bawah 170dp agar tidak tertutup navbar + mini player. */
@Composable
fun PageList(state: LazyListState, content: LazyListScope.() -> Unit) {
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    LazyColumn(
        state = state,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 18.dp, top = top + 28.dp, end = 18.dp, bottom = 170.dp),
        content = content,
    )
}

@Composable
fun PageTitle(text: String) {
    Text(
        text,
        fontSize = 34.sp,
        fontWeight = FontWeight.ExtraBold,
        letterSpacing = (-0.5).sp,
        modifier = Modifier.padding(bottom = 18.dp),
    )
}

@Composable
fun Caption(text: String) {
    Text(
        text.uppercase(),
        color = Muted,
        fontSize = 12.5.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = 1.1.sp,
        modifier = Modifier.padding(start = 6.dp, top = 16.dp, bottom = 8.dp),
    )
}

/** Kartu gelap `_Card` dari Flutter: warna E60E0F12, sudut 28, garis tepi putih 6%. */
@Composable
fun ToolboxCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(28.dp)
    Column(
        modifier
            .padding(bottom = 12.dp)
            .clip(shape)
            .background(CardColor)
            .border(1.dp, white(.06f), shape)
            .padding(18.dp),
        content = content,
    )
}

/** Tombol pil putih (gaya `TpButton`). Versi kaca dipasang di tahap berikutnya. */
@Composable
fun PrimaryPillButton(label: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier
            .clip(RoundedCornerShape(50))
            .background(Color.White)
            .clickable(onClick = onClick)
            .padding(horizontal = 22.dp, vertical = 14.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, color = Color.Black, fontWeight = FontWeight.Bold, fontSize = 15.sp)
    }
}

fun greeting(now: LocalTime = LocalTime.now()): String = when {
    now.hour < 11 -> "Selamat pagi"
    now.hour < 15 -> "Selamat siang"
    now.hour < 18 -> "Selamat sore"
    else -> "Selamat malam"
}
