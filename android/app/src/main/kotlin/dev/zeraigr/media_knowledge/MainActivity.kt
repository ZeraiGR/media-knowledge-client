package dev.zeraigr.media_knowledge

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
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
