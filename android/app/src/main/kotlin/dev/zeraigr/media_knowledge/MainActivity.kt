package dev.zeraigr.media_knowledge

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.graphics.Bitmap
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var videoResult: MethodChannel.Result? = null

    private companion object {
        const val PICK_VIDEO = 4381
        const val MAX_BYTES = 1L shl 30
        var cleaned = false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "media_knowledge/video").setMethodCallHandler { call, result ->
            when {
                call.method != "pick" -> result.notImplemented()
                videoResult != null -> result.error("busy", null, null)
                else -> {
                    videoResult = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "video/mp4"
                        }, PICK_VIDEO)
                    } catch (_: Exception) {
                        videoResult = null
                        result.error("unavailable", null, null)
                    }
                }
            }
        }
        MethodChannel(messenger, "media_knowledge/cover",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            val path = call.arguments as? String
            if (call.method != "preview" || path == null) {
                result.notImplemented()
            } else {
                result.success(runCatching { preview(path) }.getOrNull())
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_VIDEO) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = videoResult ?: return
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            videoResult = null
            result.success(null)
            return
        }
        thread(name = "video-picker") {
            val picked = runCatching { copyVideo(uri) }
            runOnUiThread {
                videoResult = null
                picked.fold(
                    onSuccess = { result.success(it) },
                    onFailure = {
                        val code = when (it) {
                            is InvalidVideo -> "invalid"
                            is StorageFull -> "space"
                            else -> "read"
                        }
                        result.error(code, null, null)
                    }
                )
            }
        }
    }

    private class InvalidVideo : IOException()
    private class StorageFull : IOException()

    // Providers may return a pipe with no known size. Keep only one block in memory
    // and return metadata to Flutter, never the contents of the video.
    private fun copyVideo(uri: Uri): Map<String, String> {
        if (uri.scheme != "content") throw InvalidVideo()
        val directory = File(cacheDir, "video-picks")
        if (!directory.isDirectory && !directory.mkdirs()) throw StorageFull()
        if (!cleaned) {
            // Leftovers from a killed process have no surviving editor.
            directory.listFiles()?.forEach { it.delete() }
            cleaned = true
        }
        var name = "Видео.mp4"
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        contentResolver.query(uri, columns, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val label = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (label >= 0) name = cursor.getString(label)?.takeIf { it.isNotBlank() } ?: name
                val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (index >= 0 && !cursor.isNull(index)) {
                    val size = cursor.getLong(index)
                    if (size > MAX_BYTES) throw InvalidVideo()
                    if (size > directory.usableSpace) throw StorageFull()
                }
            }
        }
        if (!name.endsWith(".mp4", ignoreCase = true)) {
            if (contentResolver.getType(uri) != "video/mp4") throw InvalidVideo()
            name += ".mp4"
        }
        // The provider controls the display name. Never use it as a local path.
        val file = File.createTempFile("clip-", ".mp4", directory)
        try {
            val input = contentResolver.openInputStream(uri) ?: throw IOException()
            input.use {
                file.outputStream().use { output ->
                    val block = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = input.read(block)
                        if (count < 0) break
                        total += count
                        if (total > MAX_BYTES) throw InvalidVideo()
                        output.write(block, 0, count)
                    }
                    if (total == 0L) throw InvalidVideo()
                }
            }
            return mapOf("path" to file.absolutePath, "name" to name)
        } catch (e: Exception) {
            file.delete()
            throw e
        }
    }

    private fun preview(path: String): ByteArray? {
        if (Build.VERSION.SDK_INT < 27 || !File(path).isFile) return null
        val video = MediaMetadataRetriever()
        try {
            video.setDataSource(path)
            val frame = video.getScaledFrameAtTime(
                -1, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 720, 720
            ) ?: return null
            val out = ByteArrayOutputStream()
            frame.compress(Bitmap.CompressFormat.JPEG, 82, out)
            frame.recycle()
            return out.toByteArray()
        } finally {
            video.release()
        }
    }
}
