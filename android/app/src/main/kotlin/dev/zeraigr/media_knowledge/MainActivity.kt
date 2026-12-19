package dev.zeraigr.media_knowledge

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.app.Activity
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.provider.Settings
import android.util.Rational
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.media.MediaMetadataRetriever
import android.os.Build
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var links: MethodChannel? = null
    private var pendingLink: String? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == Intent.ACTION_VIEW && intent.data?.scheme == "mediaknowledge") {
            pendingLink = intent.dataString
            links?.invokeMethod("incoming", null)
        }
    }

    private var videoResult: MethodChannel.Result? = null
    private var videoChannel: MethodChannel? = null

    override fun onPictureInPictureModeChanged(active: Boolean, config: Configuration) {
        super.onPictureInPictureModeChanged(active, config)
        videoChannel?.invokeMethod("pipChanged", active)
    }

    private companion object {
        const val PICK_VIDEO = 4381
        const val MAX_BYTES = 1L shl 30
        var cleaned = false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (intent.action == Intent.ACTION_VIEW) pendingLink = intent.dataString
        links = MethodChannel(messenger, "media_knowledge/links")
        links?.setMethodCallHandler { call, result ->
            when (call.method) {
                "take" -> {
                    result.success(pendingLink)
                    pendingLink = null
                }
                "share" -> {
                    val text = call.arguments as? String
                    if (text == null) {
                        result.error("invalid", null, null)
                    } else {
                        try {
                            startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, text)
                            }, "Поделиться"))
                            result.success(null)
                        } catch (_: Exception) {
                            result.error("unavailable", null, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        videoChannel = MethodChannel(messenger, "media_knowledge/video")
        videoChannel?.setMethodCallHandler { call, result ->
            when {
                call.method == "pipAvailable" -> result.success(
                    Build.VERSION.SDK_INT >= 26 &&
                        packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                )
                call.method == "pip" -> result.success(Build.VERSION.SDK_INT >= 26 && runCatching {
                    enterPictureInPictureMode(
                        PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9)).build()
                    )
                }.getOrDefault(false))
                call.method == "castSettings" -> result.success(runCatching {
                    startActivity(Intent(Settings.ACTION_CAST_SETTINGS))
                    true
                }.getOrDefault(false))
                call.method == "fullscreen" -> {
                    val controller = WindowCompat.getInsetsController(window, window.decorView)
                    val bars = WindowInsetsCompat.Type.systemBars()
                    if (call.arguments == true) {
                        controller.systemBarsBehavior =
                            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                        controller.hide(bars)
                    } else {
                        controller.show(bars)
                        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
                    }
                    result.success(null)
                }
                call.method != "pick" -> result.notImplemented()
                videoResult != null -> result.error("busy", null, null)
                else -> {
                    videoResult = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
                                "video/mp4", "audio/mpeg", "audio/mp3", "audio/mp4",
                                "audio/x-m4a", "audio/wav", "audio/x-wav"
                            ))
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
            if (call.method == "strip" && path != null) {
                result.success(runCatching { filmstrip(path) }.getOrNull())
            } else if (call.method != "preview" || path == null) {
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
        // The form still needs this file while the user edits the draft.
        // Keep it out of both evictable cache and device backups.
        val directory = File(noBackupFilesDir, "video-picks")
        if (!directory.isDirectory && !directory.mkdirs()) throw StorageFull()
        if (!cleaned) {
            // Leftovers from a killed process have no surviving editor.
            directory.listFiles()?.forEach { it.delete() }
            File(cacheDir, "video-picks").listFiles()?.forEach { it.delete() }
            cleaned = true
        }
        var name = "Запись"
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
        var extension = name.substringAfterLast('.', "").lowercase()
        if (extension !in setOf("mp4", "mp3", "m4a", "wav")) {
            extension = when (contentResolver.getType(uri)) {
                "video/mp4" -> "mp4"
                "audio/mp3", "audio/mpeg" -> "mp3"
                "audio/mp4", "audio/x-m4a" -> "m4a"
                "audio/wav", "audio/x-wav" -> "wav"
                else -> throw InvalidVideo()
            }
            name += ".$extension"
        }
        // The provider controls the display name. Never use it as a local path.
        val file = File.createTempFile("clip-", ".$extension", directory)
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

    private fun MediaMetadataRetriever.openSource(path: String) {
        if (path.startsWith("https://storage.yandexcloud.net/")) {
            setDataSource(VideoRanges(java.net.URL(path)))
        } else {
            if (!File(path).isFile) throw IOException("Missing local video")
            setDataSource(path)
        }
    }

    // Sample one small frame at a time on the background method channel.
    private fun filmstrip(path: String): ByteArray? {
        if (Build.VERSION.SDK_INT < 27) return null
        val video = MediaMetadataRetriever()
        val strip = Bitmap.createBitmap(800, 100, Bitmap.Config.RGB_565)
        try {
            video.openSource(path)
            val duration = video.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: return null
            val canvas = Canvas(strip)
            for (i in 0 until 8) {
                val frame = video.getScaledFrameAtTime(
                    duration * 1000 * (2 * i + 1) / 16,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 240, 240
                ) ?: return null
                val side = minOf(frame.width, frame.height)
                val x = (frame.width - side) / 2
                val y = (frame.height - side) / 2
                canvas.drawBitmap(frame, Rect(x, y, x + side, y + side),
                    Rect(i * 100, 0, (i + 1) * 100, 100), null)
                frame.recycle()
            }
            val out = ByteArrayOutputStream()
            strip.compress(Bitmap.CompressFormat.JPEG, 82, out)
            return out.toByteArray()
        } finally {
            strip.recycle()
            video.release()
        }
    }

    private fun preview(path: String): ByteArray? {
        if (Build.VERSION.SDK_INT < 27) return null
        val video = MediaMetadataRetriever()
        try {
            video.openSource(path)
            val frame = video.getScaledFrameAtTime(
                1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 720, 720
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
