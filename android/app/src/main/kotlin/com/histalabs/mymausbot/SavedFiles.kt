package com.histalabs.mymausbot

import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/// Copies a finished download into the shared Downloads folder without
/// passing its bytes through the Flutter channel.
internal object SavedFiles {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/savedFiles")
            .setMethodCallHandler { call, result ->
                if (call.method == "open") {
                    open(context, call.argument<String>("path"), call.argument<String>("mime"), result)
                    return@setMethodCallHandler
                }
                if (call.method != "saveToDownloads") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.error("unsupported", null, null)
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val name = call.argument<String>("name")
                val mime = call.argument<String>("mime") ?: "application/octet-stream"
                if (path == null || name == null) {
                    result.error("bad_args", null, null)
                    return@setMethodCallHandler
                }
                worker.execute {
                    try {
                        save(context, File(path), name, mime)
                        main.post { result.success(null) }
                    } catch (_: Exception) {
                        main.post { result.error("unwritable", null, null) }
                    }
                }
            }
    }

    /// Shows a downloaded file in the app the phone uses for its type; an APK
    /// goes to the system installer, which asks before installing.
    private fun open(context: Context, path: String?, mime: String?, result: MethodChannel.Result) {
        if (path == null) {
            result.error("bad_args", null, null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.opened", File(path))
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, mime ?: "*/*")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            result.success(null)
        } catch (_: ActivityNotFoundException) {
            result.error("no_app", null, null)
        } catch (_: IllegalArgumentException) {
            result.error("bad_args", null, null)
        }
    }

    private fun save(context: Context, source: File, name: String, mime: String) {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri = requireNotNull(resolver.insert(collection, values))
        try {
            requireNotNull(resolver.openOutputStream(uri)).use { out ->
                source.inputStream().use { it.copyTo(out, 64 * 1024) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (failure: Exception) {
            resolver.delete(uri, null, null)
            throw failure
        }
    }
}
