package com.toolbox.toolbox_app

import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// 1) save : simpan file ke Download/<sub>, mis. Download/Toolpack/TikTok/Video
// 2) open : buka file dengan pemilih aplikasi (chooser) bawaan Android
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "toolpack/save")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "save" -> {
                            val src = call.argument<String>("path")!!
                            val sub = call.argument<String>("sub")!!
                            val name = call.argument<String>("name")!!
                            val mime = call.argument<String>("mime")!!
                            result.success(saveToDownloads(src, sub, name, mime))
                        }
                        "open" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val mime = call.argument<String>("mime")!!
                            openWithChooser(uri, mime)
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("TOOLPACK", e.message, null)
                }
            }
    }

    private fun openWithChooser(uri: Uri, mime: String) {
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            clipData = ClipData.newRawUri("", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(view, "Putar dengan").apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(chooser)
    }

    private fun saveToDownloads(src: String, sub: String, name: String, mime: String): Map<String, String> {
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
            val full = Environment.getExternalStorageDirectory().absolutePath + "/Download/$sub/$name"
            return mapOf("path" to full, "uri" to uri.toString())
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                sub
            )
            dir.mkdirs()
            val dst = File(dir, name)
            File(src).copyTo(dst, true)
            MediaScannerConnection.scanFile(this, arrayOf(dst.absolutePath), null, null)
            return mapOf("path" to dst.absolutePath, "uri" to Uri.fromFile(dst).toString())
        }
    }
}
