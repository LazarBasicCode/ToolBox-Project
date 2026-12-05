package com.toolbox.toolbox_app

import android.content.ContentValues
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// Menyimpan file ke Download/<sub>, mis. Download/Toolpack/TikTok/Video
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "toolpack/save")
            .setMethodCallHandler { call, result ->
                if (call.method == "save") {
                    try {
                        val src = call.argument<String>("path")!!
                        val sub = call.argument<String>("sub")!!
                        val name = call.argument<String>("name")!!
                        val mime = call.argument<String>("mime")!!
                        result.success(saveToDownloads(src, sub, name, mime))
                    } catch (e: Exception) {
                        result.error("SAVE", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun saveToDownloads(src: String, sub: String, name: String, mime: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "Download/$sub")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw Exception("Gagal membuat file di Download")
            contentResolver.openOutputStream(uri)!!.use { out ->
                File(src).inputStream().use { it.copyTo(out) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return "Download/$sub/$name"
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                sub
            )
            dir.mkdirs()
            val dst = File(dir, name)
            File(src).copyTo(dst, true)
            MediaScannerConnection.scanFile(this, arrayOf(dst.absolutePath), null, null)
            return dst.absolutePath
        }
    }
}
