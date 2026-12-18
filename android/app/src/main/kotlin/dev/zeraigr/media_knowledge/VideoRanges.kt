package dev.zeraigr.media_knowledge

import android.media.MediaDataSource
import java.io.DataInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

// The signed URL permits GET. Keep a window for adjacent reads and reuse the
// MP4 index at the end of the file across seeks to different keyframes.
internal class VideoRanges(private val source: URL) : MediaDataSource() {
    private val window = ByteArray(256 * 1024)
    private var tail = ByteArray(0)
    private var start = 0L
    private var count = 0
    private var length = -1L
    private var requests = 0

    @Synchronized
    override fun getSize(): Long {
        if (length < 0) load(0)
        return length
    }

    @Synchronized
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (position < 0 || (length >= 0 && position >= length)) return -1
        if (tail.isNotEmpty() && position >= length - tail.size) {
            val index = (position - (length - tail.size)).toInt()
            val n = minOf(size, tail.size - index)
            tail.copyInto(buffer, offset, index, index + n)
            return n
        }
        if (position < start || position >= start + count) load(position)
        val index = (position - start).toInt()
        val n = minOf(size, count - index)
        window.copyInto(buffer, offset, index, index + n)
        return n
    }

    private fun load(position: Long) {
        // Bound traffic even for a malformed index. Never accept a whole-file fallback.
        if (++requests > 48) throw IOException("Preview read limit")
        val connection = source.openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 5000
            connection.readTimeout = 6000
            connection.setRequestProperty("Accept-Encoding", "identity")
            connection.setRequestProperty("Range", "bytes=$position-${position + window.size - 1}")
            if (connection.responseCode != HttpURLConnection.HTTP_PARTIAL) {
                throw IOException("Expected partial video")
            }
            val range = connection.getHeaderField("Content-Range").orEmpty()
            val total = range.substringAfterLast('/').toLongOrNull() ?: throw IOException("Missing length")
            val n = minOf(total - position, window.size.toLong()).toInt()
            if (n <= 0 || range != "bytes $position-${position + n - 1}/$total" ||
                (length >= 0 && length != total)) throw IOException("Invalid video range")
            DataInputStream(connection.inputStream).use { it.readFully(window, 0, n) }
            length = total
            start = position
            count = n
            if (position + n == total && n > tail.size) tail = window.copyOf(n)
        } finally {
            connection.disconnect()
        }
    }

    override fun close() = Unit
}
