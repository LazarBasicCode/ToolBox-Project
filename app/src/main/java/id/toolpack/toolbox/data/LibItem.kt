package id.toolpack.toolbox.data

enum class MediaKind { VIDEO, AUDIO, IMAGE }

/** Satu berkas di Pustaka; port dari `LibItem` di Flutter. */
data class LibItem(
    val name: String,
    val path: String,
    val uri: String,
    val kind: MediaKind,
    val folder: String,
    val timeMillis: Long = System.currentTimeMillis(),
) {
    val mime: String
        get() {
            val n = name.lowercase()
            return when {
                n.endsWith(".m4a") -> "audio/mp4"
                n.endsWith(".mp3") -> "audio/mpeg"
                n.endsWith(".mp4") -> "video/mp4"
                kind == MediaKind.VIDEO -> "video/mp4"
                kind == MediaKind.AUDIO -> "audio/mpeg"
                else -> "image/jpeg"
            }
        }
}
