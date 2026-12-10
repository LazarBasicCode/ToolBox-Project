package com.toolbox.toolbox_app

import android.content.ClipData
import android.content.ContentUris
import android.content.ContentValues
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// save  : simpan file ke Download/<sub>, mis. Download/Toolpack/TikTok/Video
// open  : buka file dengan pemilih aplikasi (chooser) bawaan Android
// scan  : daftar file di Download/Toolpack (untuk halaman Pustaka)
// cache : salin content:// ke cache supaya bisa diputar pemutar internal
// perm  : minta izin baca media (supaya unduhan versi lama ikut terbaca)
// overwrite : timpa isi file yang sudah ada dengan file baru
// delete    : hapus file di Download
class MainActivity : AudioServiceActivity() {
    private var permResult: MethodChannel.Result? = null
    private var notifResult: MethodChannel.Result? = null

    private fun mediaPerms(): Array<String> =
        if (Build.VERSION.SDK_INT >= 33)
            arrayOf(
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.READ_MEDIA_AUDIO,
                Manifest.permission.READ_MEDIA_IMAGES
            )
        else arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)

    private fun hasMediaPerm(): Boolean =
        mediaPerms().all {
            checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4417) {
            permResult?.success(hasMediaPerm())
            permResult = null
        } else if (requestCode == 4418) {
            notifResult?.success(
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            )
            notifResult = null
        }
    }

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
                        "scan" -> result.success(scanToolpack())
                        "perm" -> {
                            if (hasMediaPerm() || Build.VERSION.SDK_INT < 23) {
                                result.success(true)
                            } else {
                                permResult = result
                                requestPermissions(mediaPerms(), 4417)
                            }
                        }
                        "notif" -> {
                            if (Build.VERSION.SDK_INT < 33 ||
                                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                PackageManager.PERMISSION_GRANTED
                            ) {
                                result.success(true)
                            } else {
                                notifResult = result
                                requestPermissions(
                                    arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4418
                                )
                            }
                        }
                        "overwrite" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val src = call.argument<String>("path")!!
                            contentResolver.openOutputStream(uri, "wt")!!.use { out ->
                                File(src).inputStream().use { it.copyTo(out) }
                            }
                            result.success(true)
                        }
                        "delete" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val n = contentResolver.delete(uri, null, null)
                            result.success(n > 0)
                        }
                        "cache" -> {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val name = call.argument<String>("name")!!
                            // salin di thread latar (file besar tidak boleh
                            // membekukan layar) dan pakai ulang bila sudah ada
                            Thread {
                                try {
                                    val f = File(cacheDir, "play-$name")
                                    val len = contentResolver
                                        .openAssetFileDescriptor(uri, "r")
                                        ?.use { it.length } ?: -1L
                                    if (!(f.exists() && len > 0 && f.length() == len)) {
                                        contentResolver.openInputStream(uri)!!.use { i ->
                                            f.outputStream().use { o -> i.copyTo(o) }
                                        }
                                    }
                                    runOnUiThread { result.success(f.absolutePath) }
                                } catch (e: Exception) {
                                    runOnUiThread {
                                        result.error("TOOLPACK", e.message, null)
                                    }
                                }
                            }.start()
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

    /// Membaca Download/Toolpack. Unduhan dari versi aplikasi lama (tanda tangan
    /// APK berbeda / sudah dipasang ulang) dianggap "milik aplikasi lain" oleh
    /// Android, jadi hanya terlihat bila izin baca media diberikan. Karena itu:
    /// 1) query MediaStore.Files (bukan hanya Downloads), 2) telusuri folder
    /// langsung sebagai cadangan, 3) gabungkan tanpa duplikat.
    private fun scanToolpack(): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val seen = HashSet<String>()
        val root = Environment.getExternalStorageDirectory().absolutePath

        fun add(name: String, rel: String, uri: String, mime: String, time: Long) {
            val key = (rel + name).lowercase()
            if (!seen.add(key)) return
            out.add(
                mapOf(
                    "name" to name,
                    "path" to "$root/$rel$name",
                    "uri" to uri,
                    "mime" to mime,
                    "folder" to rel.removePrefix("Download/").trimEnd('/'),
                    "time" to time
                )
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collections = listOf(
                MediaStore.Files.getContentUri("external"),
                MediaStore.Downloads.EXTERNAL_CONTENT_URI
            )
            for (col in collections) {
                try {
                    val proj = arrayOf(
                        MediaStore.MediaColumns._ID,
                        MediaStore.MediaColumns.DISPLAY_NAME,
                        MediaStore.MediaColumns.RELATIVE_PATH,
                        MediaStore.MediaColumns.MIME_TYPE,
                        MediaStore.MediaColumns.DATE_ADDED
                    )
                    contentResolver.query(
                        col, proj,
                        "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?",
                        arrayOf("Download/Toolpack/%"),
                        "${MediaStore.MediaColumns.DATE_ADDED} DESC"
                    )?.use { c ->
                        val iId = c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                        val iName = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                        val iRel = c.getColumnIndexOrThrow(MediaStore.MediaColumns.RELATIVE_PATH)
                        val iMime = c.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
                        val iAdd = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED)
                        while (c.moveToNext()) {
                            val name = c.getString(iName) ?: continue
                            val rel = c.getString(iRel) ?: continue
                            val uri = ContentUris.withAppendedId(col, c.getLong(iId))
                            add(name, rel, uri.toString(), c.getString(iMime) ?: "",
                                c.getLong(iAdd) * 1000L)
                        }
                    }
                } catch (e: Exception) {
                    // koleksi ini tidak bisa dibaca: lanjut ke yang lain
                }
            }
        }

        // Cadangan / Android 9 ke bawah: telusuri folder langsung.
        try {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                "Toolpack"
            )
            if (dir.exists()) {
                dir.walkTopDown().filter { it.isFile }.forEach { f ->
                    val parent = (f.parentFile?.absolutePath ?: "").substringAfter("$root/")
                    val rel = if (parent.endsWith("/")) parent else "$parent/"
                    add(f.name, rel, Uri.fromFile(f).toString(), "", f.lastModified())
                }
            }
        } catch (e: Exception) {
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
            var real = name
            contentResolver.query(
                uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null
            )?.use { c -> if (c.moveToFirst()) real = c.getString(0) ?: name }
            val full = Environment.getExternalStorageDirectory().absolutePath + "/Download/$sub/$real"
            return mapOf("path" to full, "uri" to uri.toString(), "name" to real)
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                sub
            )
            dir.mkdirs()
            val dst = File(dir, name)
            File(src).copyTo(dst, true)
            MediaScannerConnection.scanFile(this, arrayOf(dst.absolutePath), null, null)
            return mapOf("path" to dst.absolutePath, "uri" to Uri.fromFile(dst).toString(), "name" to dst.name)
        }
    }
}
