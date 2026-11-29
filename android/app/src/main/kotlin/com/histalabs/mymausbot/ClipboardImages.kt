package com.histalabs.mymausbot

import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.Executors

internal object ClipboardImages {
    private const val MAX_IMAGE_BYTES = 10 * 1024 * 1024
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private class ImageTooLarge : Exception()

    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/clipboardImages")
            .setMethodCallHandler { call, result ->
                if (call.method != "readImage") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val clipboard = context.getSystemService(ClipboardManager::class.java)
                val uri = try {
                    val clip = clipboard.primaryClip
                    if (clip?.description?.hasMimeType("image/*") == true) {
                        (0 until clip.itemCount).asSequence().mapNotNull { clip.getItemAt(it).uri }
                            .firstOrNull { it.scheme == ContentResolver.SCHEME_CONTENT }
                    } else null
                } catch (_: SecurityException) {
                    result.error("unreadable", null, null)
                    return@setMethodCallHandler
                }
                if (uri == null) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                worker.execute {
                    try {
                        val input = requireNotNull(context.contentResolver.openInputStream(uri))
                        val bytes = input.use(::readImage)
                        main.post { result.success(bytes) }
                    } catch (_: ImageTooLarge) {
                        main.post { result.error("too_large", null, null) }
                    } catch (_: Exception) {
                        main.post { result.error("unreadable", null, null) }
                    }
                }
            }
    }

    private fun readImage(input: InputStream): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count <= 0) break
            if (out.size() + count > MAX_IMAGE_BYTES) throw ImageTooLarge()
            out.write(buffer, 0, count)
        }
        return out.toByteArray()
    }
}
