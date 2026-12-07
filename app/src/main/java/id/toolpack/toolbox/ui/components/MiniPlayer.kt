package id.toolpack.toolbox.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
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

val MiniHeight = 58.dp

private val CoverBrush = Brush.linearGradient(listOf(Color(0xFF2E7D32), Color(0xFFFF6A4D)))
private val CoverShape = CircleShape
private val BadgeShape = RoundedCornerShape(4.dp)

/**
 * Mini Player kaca melayang: sampul bulat, judul tebal, lencana E, tombol suka,
 * tombol putar bulat putih, dan maju cepat. Ukuran dan posisinya ditentukan oleh
 * pemanggil (lihat MainScreen).
 */
@Composable
fun MiniPlayer(
    backdrop: Backdrop,
    state: NowPlaying,
    onToggle: () -> Unit,
    onNext: () -> Unit,
    onLike: () -> Unit,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = GlassPill
    Row(
        modifier
            .fillMaxSize()
            .liquidGlass(backdrop, shape, GlassStyles.Mini)
            .clip(shape)
            .clickable(interactionSource = null, indication = null, onClick = onOpen)
            .drawBehind {
                // Garis progres tipis di dasar, dibuat tanpa alokasi objek (Offset/Color = value class).
                val inset = 30.dp.toPx()
                val y = size.height - 2.5.dp.toPx()
                val full = size.width - inset * 2
                drawLine(
                    color = Color.White.copy(alpha = .12f),
                    start = Offset(inset, y), end = Offset(inset + full, y),
                    strokeWidth = 1.5.dp.toPx(), cap = StrokeCap.Round,
                )
                drawLine(
                    color = Color.White.copy(alpha = .7f),
                    start = Offset(inset, y),
                    end = Offset(inset + full * state.progress.coerceIn(0f, 1f), y),
                    strokeWidth = 1.5.dp.toPx(), cap = StrokeCap.Round,
                )
            }
            .padding(start = 10.dp, end = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            Modifier
                .size(40.dp)
                .clip(CoverShape)
                .background(CoverBrush),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.MusicNote, null, tint = Color.White, modifier = Modifier.size(22.dp))
        }

        Column(Modifier.weight(1f)) {
            Text(
                state.title,
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (state.explicit) {
                    Box(
                        Modifier
                            .padding(end = 6.dp)
                            .size(16.dp)
                            .border(1.4.dp, Color.White.copy(alpha = .75f), BadgeShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            "E",
                            fontSize = 10.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = Color.White.copy(alpha = .85f),
                        )
                    }
                }
                Text(
                    state.subtitle,
                    fontSize = 14.sp,
                    color = Color.White.copy(alpha = .82f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        Box(
            Modifier
                .size(36.dp)
                .clip(CircleShape)
                .clickable(interactionSource = null, indication = null, onClick = onLike),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (state.liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                contentDescription = "Suka",
                tint = if (state.liked) Color(0xFFFF5A7A) else Color.White,
                modifier = Modifier.size(26.dp),
            )
        }

        Box(
            Modifier
                .size(44.dp)
                .clip(CircleShape)
                .background(Color(0xFFF2F2F6))
                .clickable(interactionSource = null, indication = null, onClick = onToggle),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (state.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                contentDescription = if (state.isPlaying) "Jeda" else "Putar",
                tint = Color(0xFF0B0C10),
                modifier = Modifier.size(28.dp),
            )
        }

        Box(
            Modifier
                .size(36.dp)
                .clip(CircleShape)
                .clickable(interactionSource = null, indication = null, onClick = onNext),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Rounded.FastForward,
                contentDescription = "Lagu berikutnya",
                tint = Color.White,
                modifier = Modifier.size(28.dp),
            )
        }
    }
}
