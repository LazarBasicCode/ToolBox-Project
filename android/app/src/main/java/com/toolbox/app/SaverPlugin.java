package com.toolbox.app;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;
import android.util.Base64;

import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;

/** Simpan file ke Download/ToolBox lewat MediaStore (tanpa izin tambahan, Android 10+). */
@CapacitorPlugin(name = "Saver")
public class SaverPlugin extends Plugin {

    private static final String FOLDER = "ToolBox";

    private InputStream open(String url) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setInstanceFollowRedirects(true);
        c.setConnectTimeout(20000);
        c.setReadTimeout(60000);
        c.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36");
        c.setRequestProperty("Referer", "https://www.tiktok.com/");
        return c.getInputStream();
    }

    /** Buka stream tujuan di Download/ToolBox. Mengembalikan uri via holder. */
    private OutputStream target(String name, String mime, Uri[] holder) throws Exception {
        ContentResolver r = getContext().getContentResolver();
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
        v.put(MediaStore.MediaColumns.MIME_TYPE, mime);
        v.put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/" + FOLDER);
        v.put(MediaStore.MediaColumns.IS_PENDING, 1);
        Uri uri = r.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
        if (uri == null) throw new Exception("Gagal membuat file di Download/" + FOLDER);
        holder[0] = uri;
        return r.openOutputStream(uri);
    }

    private void finish(Uri uri) {
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.IS_PENDING, 0);
        getContext().getContentResolver().update(uri, v, null, null);
    }

    private JSObject ok(String name) {
        JSObject o = new JSObject();
        o.put("path", "Download/" + FOLDER + "/" + name);
        return o;
    }

    @PluginMethod
    public void download(PluginCall call) {
        final String url = call.getString("url");
        final String name = call.getString("name", "file");
        final String mime = call.getString("mime", "application/octet-stream");
        new Thread(() -> {
            Uri[] h = new Uri[1];
            try (InputStream in = open(url); OutputStream out = target(name, mime, h)) {
                byte[] buf = new byte[64 * 1024];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                out.flush();
                finish(h[0]);
                call.resolve(ok(name));
            } catch (Exception e) {
                if (h[0] != null) getContext().getContentResolver().delete(h[0], null, null);
                call.reject(String.valueOf(e.getMessage()));
            }
        }).start();
    }

    @PluginMethod
    public void saveBase64(PluginCall call) {
        final String data = call.getString("data");
        final String name = call.getString("name", "file");
        final String mime = call.getString("mime", "application/octet-stream");
        new Thread(() -> {
            Uri[] h = new Uri[1];
            try (OutputStream out = target(name, mime, h)) {
                out.write(Base64.decode(data, Base64.DEFAULT));
                out.flush();
                finish(h[0]);
                call.resolve(ok(name));
            } catch (Exception e) {
                if (h[0] != null) getContext().getContentResolver().delete(h[0], null, null);
                call.reject(String.valueOf(e.getMessage()));
            }
        }).start();
    }

    /** Ambil file dari URL dan kembalikan sebagai base64 (untuk diproses di JS, mis. watermark). */
    @PluginMethod
    public void getBase64(PluginCall call) {
        final String url = call.getString("url");
        new Thread(() -> {
            try (InputStream in = open(url)) {
                ByteArrayOutputStream bo = new ByteArrayOutputStream();
                byte[] buf = new byte[64 * 1024];
                int n;
                while ((n = in.read(buf)) > 0) bo.write(buf, 0, n);
                JSObject o = new JSObject();
                o.put("data", Base64.encodeToString(bo.toByteArray(), Base64.NO_WRAP));
                call.resolve(o);
            } catch (Exception e) {
                call.reject(String.valueOf(e.getMessage()));
            }
        }).start();
    }
}
