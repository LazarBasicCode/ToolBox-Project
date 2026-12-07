package id.toolpack.toolbox.media

/** Keadaan yang ditampilkan Mini Player. Di Tahap 3 diisi dari Media3 (PlaybackService). */
data class NowPlaying(
    val title: String,
    val subtitle: String,
    val isPlaying: Boolean,
    val progress: Float,
    val explicit: Boolean = false,
    val liked: Boolean = false,
)
