package com.toolbox.toolbox_app

import android.content.ClipData
import android.content.ContentUris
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

// save  : simpan file ke Download/<sub>, mis. Download/Toolpack/TikTok/Video
// open  : buka file dengan pemilih aplikasi (chooser) bawaan Android
// scan  : daftar file di Download/Toolpack (untuk halaman Pustaka)
// cache : salin content:// ke cache supaya bisa diputar pemutar internal
// overwrite : timpa isi file lama; delete : hapus file lewat uri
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
                        "overwrite" -> {
                            // Timpa isi file yang sudah ada (tanpa membuat duplikat)
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val src = call.argument<String>("path")!!
                            contentResolver.openOutputStream(uri, "wt")!!.use { o ->
                                File(src).inputStream().use { it.copyTo(o) }
                            }
                            result.success(true)
                        }
                        "delete" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val ok = if (uri.scheme == "file") {
                                File(uri.path ?: "").delete()
                            } else {
                                contentResolver.delete(uri, null, null) > 0
                            }
                            result.success(ok)
                        }
                        "fgs" -> {
                            // layanan latar: audio tetap jalan saat aplikasi ditinggalkan
                            val on = call.argument<Boolean>("on") ?: false
                            val i = Intent(this, PlaybackService::class.java)
                            if (on) {
                                i.putExtra("title", call.argument<String>("title") ?: "Toolbox")
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(i)
                                else startService(i)
                            } else {
                                stopService(i)
                            }
                            result.success(true)
                        }
                        "scan" -> result.success(scanToolpack())
                        "cache" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val name = call.argument<String>("name")!!
                            // buang salinan lama (>30 menit); nama unik per pemutaran
                            cacheDir.listFiles()?.forEach {
                                if (it.name.startsWith("play-") &&
                                    System.currentTimeMillis() - it.lastModified() > 30 * 60 * 1000
                                ) it.delete()
                            }
                            val f = File(cacheDir, "play-$name")
                            contentResolver.openInputStream(uri)!!.use { i ->
                                f.outputStream().use { o -> i.copyTo(o) }
                            }
                            result.success(f.absolutePath)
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

    private fun scanToolpack(): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val proj = arrayOf(
                MediaStore.Downloads._ID,
                MediaStore.Downloads.DISPLAY_NAME,
                MediaStore.Downloads.RELATIVE_PATH,
                MediaStore.Downloads.MIME_TYPE,
                MediaStore.Downloads.DATE_ADDED
            )
            val sel = "${MediaStore.Downloads.RELATIVE_PATH} LIKE ?"
            val args = arrayOf("Download/Toolpack/%")
            contentResolver.query(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                proj, sel, args, "${MediaStore.Downloads.DATE_ADDED} DESC"
            )?.use { c ->
                val iId = c.getColumnIndexOrThrow(MediaStore.Downloads._ID)
                val iName = c.getColumnIndexOrThrow(MediaStore.Downloads.DISPLAY_NAME)
                val iRel = c.getColumnIndexOrThrow(MediaStore.Downloads.RELATIVE_PATH)
                val iMime = c.getColumnIndexOrThrow(MediaStore.Downloads.MIME_TYPE)
                val iAdd = c.getColumnIndexOrThrow(MediaStore.Downloads.DATE_ADDED)
                while (c.moveToNext()) {
                    val name = c.getString(iName) ?: continue
                    val rel = c.getString(iRel) ?: ""
                    val uri = ContentUris.withAppendedId(
                        MediaStore.Downloads.EXTERNAL_CONTENT_URI, c.getLong(iId)
                    )
                    out.add(
                        mapOf(
                            "name" to name,
                            "path" to (Environment.getExternalStorageDirectory().absolutePath + "/" + rel + name),
                            "uri" to uri.toString(),
                            "mime" to (c.getString(iMime) ?: ""),
                            "folder" to rel.removePrefix("Download/").trimEnd('/'),
                            "time" to c.getLong(iAdd) * 1000L
                        )
                    )
                }
            }
        } else {
            val root = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                "Toolpack"
            )
            if (root.exists()) {
                root.walkTopDown().filter { it.isFile }.forEach { f ->
                    val parent = f.parentFile?.absolutePath ?: ""
                    out.add(
                        mapOf(
                            "name" to f.name,
                            "path" to f.absolutePath,
                            "uri" to Uri.fromFile(f).toString(),
                            "mime" to "",
                            "folder" to parent.substringAfter("/Download/"),
                            "time" to f.lastModified()
                        )
                    )
                }
            }
        }
        return out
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
            // Android bisa mengganti nama bila bentrok, mis. "a (1).m4a".
            var finalName = name
            contentResolver.query(
                uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null
            )?.use { c ->
                if (c.moveToFirst()) finalName = c.getString(0) ?: name
            }
            val full = Environment.getExternalStorageDirectory().absolutePath + "/Download/$sub/$finalName"
            return mapOf("path" to full, "uri" to uri.toString(), "name" to finalName)
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                sub
            )
            dir.mkdirs()
            val dst = File(dir, name)
            File(src).copyTo(dst, true)
            MediaScannerConnection.scanFile(this, arrayOf(dst.absolutePath), null, null)
            return mapOf("path" to dst.absolutePath, "uri" to Uri.fromFile(dst).toString(), "name" to name)
        }
    }
}
