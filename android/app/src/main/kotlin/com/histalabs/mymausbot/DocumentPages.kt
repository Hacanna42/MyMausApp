package com.histalabs.mymausbot

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.min

internal object DocumentPages {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine, context: Context) {
        val cache = context.cacheDir.canonicalPath + File.separator
        MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/documents")
            .setMethodCallHandler { call, result ->
                if (call.method != "count" && call.method != "render") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val index = call.argument<Int>("page")
                worker.execute {
                    try {
                        val file = File(requireNotNull(path)).canonicalFile
                        require(file.path.startsWith(cache) &&
                            file.parentFile?.name?.startsWith("mymaus-preview-") == true)
                        val value = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                            PdfRenderer(descriptor).use { pdf ->
                                if (call.method == "count") pdf.pageCount else render(pdf, requireNotNull(index))
                            }
                        }
                        main.post { result.success(value) }
                    } catch (_: Exception) {
                        main.post { result.error("document", context.getString(R.string.document_unreadable), null) }
                    }
                }
            }
    }

    private fun render(pdf: PdfRenderer, index: Int): ByteArray {
        return pdf.openPage(index).use { page ->
            val scale = min(1400f / page.width, 2000f / page.height)
            val bitmap = Bitmap.createBitmap(
                (page.width * scale).toInt().coerceAtLeast(1),
                (page.height * scale).toInt().coerceAtLeast(1),
                Bitmap.Config.ARGB_8888
            )
            try {
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                ByteArrayOutputStream().use { out ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 90, out)
                    out.toByteArray()
                }
            } finally {
                bitmap.recycle()
            }
        }
    }
}
