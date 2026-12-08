package id.toolpack.toolbox.ui.components

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.dp

/**
 * Ikon navbar Auvalys (set Lucide, hasil bongkar APK): garis 2 (Pustaka 1,75), ujung bulat.
 * Beranda punya versi terisi untuk tab terpilih. Warna diberikan lewat `Icon(tint = ...)`.
 */
object NavIcons {
    private val Ink = SolidColor(Color.Black)

    private fun icon(name: String, build: ImageVector.Builder.() -> Unit): ImageVector =
        ImageVector.Builder(
            name = name,
            defaultWidth = 24.dp, defaultHeight = 24.dp,
            viewportWidth = 24f, viewportHeight = 24f,
        ).apply(build).build()

    private fun ImageVector.Builder.stroke(d: String, width: Float = 2f) {
        addPath(
            pathData = PathParser().parsePathString(d).toNodes(),
            stroke = Ink,
            strokeLineWidth = width,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
        )
    }

    private const val HouseOutline =
        "M3 10a2 2 0 0 1 .709-1.528l7-6a2 2 0 0 1 2.582 0l7 6A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"
    private const val HouseDoor = "M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8"

    val Home: ImageVector = icon("NavHome") {
        stroke(HouseDoor)
        stroke(HouseOutline)
    }

    /** Beranda terpilih: badan rumah terisi dengan lubang pintu (even-odd), garis 1,75. */
    val HomeFilled: ImageVector = icon("NavHomeFilled") {
        addPath(
            pathData = PathParser().parsePathString("$HouseOutline${HouseDoor}z").toNodes(),
            pathFillType = PathFillType.EvenOdd,
            fill = Ink,
            stroke = Ink,
            strokeLineWidth = 1.75f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
        )
    }

    val Search: ImageVector = icon("NavSearch") {
        stroke("m21 21-4.34-4.34")
        stroke("M3 11a8 8 0 1 0 16 0a8 8 0 1 0 -16 0Z")
    }

    val Library: ImageVector = icon("NavLibrary") {
        stroke("M16 6l4 14", 1.75f)
        stroke("M12 6v14", 1.75f)
        stroke("M8 8v12", 1.75f)
        stroke("M4 4v16", 1.75f)
    }

    val User: ImageVector = icon("NavUser") {
        stroke("M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2")
        stroke("M8 7a4 4 0 1 0 8 0a4 4 0 1 0 -8 0Z")
    }
}
