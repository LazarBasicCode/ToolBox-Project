package id.toolpack.toolbox.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.kyant.backdrop.Backdrop
import id.toolpack.toolbox.media.NowPlaying
import id.toolpack.toolbox.ui.theme.Muted
import id.toolpack.toolbox.ui.theme.white

val MiniHeight = 64.dp

/** Mini Player kaca melayang. Ukuran dan posisinya ditentukan oleh pemanggil (lihat MainScreen). */
@Composable
fun MiniPlayer(
    backdrop: Backdrop,
    state: NowPlaying,
    onToggle: () -> Unit,
    onNext: () -> Unit,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(32.dp)
    Row(
        modifier
            .fillMaxSize()
            .liquidGlass(backdrop, shape, GlassStyles.Mini)
            .clip(shape)
            .clickable(interactionSource = null, indication = null, onClick = onOpen)
            .drawBehind {
                val inset = 26.dp.toPx()
                val y = size.height - 3.dp.toPx()
                val full = size.width - inset * 2
                drawLine(
                    color = Color.White.copy(alpha = .14f),
                    start = Offset(inset, y), end = Offset(inset + full, y),
                    strokeWidth = 2.dp.toPx(), cap = StrokeCap.Round,
                )
                drawLine(
                    color = Color.White.copy(alpha = .75f),
                    start = Offset(inset, y),
                    end = Offset(inset + full * state.progress.coerceIn(0f, 1f), y),
                    strokeWidth = 2.dp.toPx(), cap = StrokeCap.Round,
                )
            }
            .padding(start = 10.dp, end = 10.dp, bottom = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            Modifier
                .size(44.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(Brush.linearGradient(listOf(Color(0xFF6A5CFF), Color(0xFFFF6A4D)))),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.MusicNote, null, tint = Color.White, modifier = Modifier.size(24.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(
                state.title, fontSize = 14.sp, fontWeight = FontWeight.Bold,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(
                state.subtitle, fontSize = 12.sp, color = Muted,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        RoundControl(onToggle) {
            Icon(
                if (state.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                contentDescription = if (state.isPlaying) "Jeda" else "Putar",
                modifier = Modifier.size(24.dp),
            )
        }
        RoundControl(onNext) {
            Icon(Icons.Rounded.SkipNext, contentDescription = "Lagu berikutnya", modifier = Modifier.size(24.dp))
        }
    }
}

@Composable
private fun RoundControl(onClick: () -> Unit, content: @Composable () -> Unit) {
    Box(
        Modifier
            .size(40.dp)
            .clip(CircleShape)
            .background(white(.10f))
            .clickable(interactionSource = null, indication = null, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { content() }
}
