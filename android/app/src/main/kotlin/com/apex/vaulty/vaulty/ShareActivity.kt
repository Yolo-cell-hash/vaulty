package com.apex.vaulty.vaulty

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import android.widget.Toast
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

/**
 * "Vaulty" in another app's share sheet. Takes photos, PDFs and text, leaves
 * them in [ShareInbox], and opens Vaulty, which adds them once it's unlocked.
 *
 * It's separate from MainActivity on purpose. A share opens inside the sending
 * app's own task, where MainActivity would start a second copy of the whole app
 * over the same vault. And any app can start this one, so it can't show, read or
 * change anything in the vault.
 */
class ShareActivity : Activity() {
    companion object {
        private const val TAG = "VaultyShare"

        // The iPhone's limits are the same (ios/Shared/ShareBox.swift), and
        // test/share_inbox_test.dart holds all of them to the app's.
        const val MAX_FILES = 10
        const val MAX_PDF_BYTES = 25 * 1024 * 1024
        const val MAX_TOTAL_BYTES = 30 * 1024 * 1024
        const val MAX_TEXT = 20000
        const val PHOTO_SIDE = 1600
        const val PHOTO_QUALITY = 80

        /** The largest original photo read, before it's made smaller. */
        private const val MAX_SOURCE_BYTES = 40 * 1024 * 1024
        private const val MAX_NAME = 120
    }

    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_share)
        val shared = intent
        // The files can only be read while this activity is open, so it stays
        // until they're safely in the inbox.
        io.execute {
            val message = try {
                receive(shared)
            } catch (e: Exception) {
                Log.w(TAG, "share not taken: ${e.javaClass.simpleName}")
                R.string.share_failed
            } catch (e: OutOfMemoryError) {
                R.string.share_failed
            }
            main.post { done(message) }
        }
    }

    override fun onDestroy() {
        io.shutdown()
        super.onDestroy()
    }

    private fun done(message: Int?) {
        if (message != null) {
            Toast.makeText(applicationContext, message, Toast.LENGTH_LONG).show()
        } else if (!isDestroyed && !isOverVaulty()) {
            // As if its icon was tapped: the app that's already open, or a new one.
            packageManager.getLaunchIntentForPackage(packageName)?.let(::startActivity)
        }
        finish()
    }

    /**
     * Shared from Vaulty itself, an invite say, this opens on top of it, and
     * only has to close. Starting it from here would open a second Vaulty.
     */
    private fun isOverVaulty(): Boolean = getSystemService(ActivityManager::class.java).appTasks.any {
        try {
            @Suppress("DEPRECATION") // taskId needs Android 10.
            it.taskInfo.id == taskId && it.taskInfo.baseActivity?.className == MainActivity::class.java.name
        } catch (e: IllegalArgumentException) {
            false // Closed in the meantime.
        }
    }

    /** Null once it's in the inbox, or what to tell the person. */
    private fun receive(intent: Intent): Int? {
        if (ShareInbox.isFull(this)) return R.string.share_full

        val streams = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(stream(intent))
            Intent.ACTION_SEND_MULTIPLE -> streams(intent)
            else -> return R.string.share_unsupported
        }
        val refused = linkedSetOf<String>()
        if (streams.size > MAX_FILES) refused += "tooMany"

        val files = JSONArray()
        val bodies = mutableListOf<ByteArray>()
        val text = StringBuilder(words(intent))
        for (uri in streams.take(MAX_FILES)) {
            val file = when (val found = open(uri)) {
                is Found.File -> found
                is Found.Words -> {
                    if (text.isNotEmpty()) text.append("\n\n")
                    text.append(found.text)
                    continue
                }
                is Found.Refused -> {
                    refused += found.why
                    continue
                }
            }
            if (bodies.sumOf { it.size } + file.bytes.size > MAX_TOTAL_BYTES) {
                refused += "tooMany"
                continue
            }
            files.put(JSONObject().put("type", file.type).put("name", file.name).put("size", file.bytes.size))
            bodies += file.bytes
        }

        val words = text.toString().trim().take(MAX_TEXT)
        if (files.length() == 0 && words.isEmpty()) {
            return when {
                "pdfTooBig" in refused -> R.string.share_too_big
                "unreadable" in refused -> R.string.share_unreadable
                else -> R.string.share_unsupported
            }
        }
        val header = JSONObject()
            .put("version", 1)
            .put("text", words)
            .put("files", files)
            .put("refused", JSONArray(refused.toList()))
            .toString()
            .toByteArray()
        val size = ByteBuffer.allocate(4).putInt(header.size).array()
        ShareInbox.put(this, listOf(size, header) + bodies)
        return null
    }

    @Suppress("DEPRECATION")
    private fun stream(intent: Intent): Uri? = intent.getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> =
        intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty().filterNotNull()

    /** The text shared, under its subject when there's one it doesn't repeat. */
    private fun words(intent: Intent): String {
        val text = (
            intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                ?: intent.getCharSequenceArrayListExtra(Intent.EXTRA_TEXT)?.joinToString("\n")
            ).orEmpty().trim()
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty().trim()
        return when {
            subject.isEmpty() || text.contains(subject) -> text
            text.isEmpty() -> subject
            else -> "$subject\n$text"
        }
    }

    private sealed class Found {
        class File(val type: String, val name: String?, val bytes: ByteArray) : Found()
        class Words(val text: String) : Found()
        class Refused(val why: String) : Found()
    }

    /** Goes by what's in the file, never by what the other app calls it. */
    private fun open(uri: Uri): Found {
        if (!isFromAnotherApp(uri)) return Found.Refused("unreadable")
        val bytes = try {
            read(uri) ?: return Found.Refused("unreadable")
        } catch (e: Exception) {
            Log.w(TAG, "shared file not read: ${e.javaClass.simpleName}")
            return Found.Refused("unreadable")
        }
        if (isPdf(bytes)) {
            return if (bytes.size > MAX_PDF_BYTES) Found.Refused("pdfTooBig")
            else Found.File("application/pdf", name(uri), bytes)
        }
        photo(bytes)?.let { return Found.File("image/jpeg", name(uri), it) }
        val type = contentResolver.getType(uri).orEmpty()
        if (type == "text/plain") return Found.Words(bytes.decodeToString().take(MAX_TEXT))
        // Called a PDF or a photo, but there's none in it.
        val damaged = type == "application/pdf" || type.startsWith("image/")
        return Found.Refused(if (damaged) "unreadable" else "unsupported")
    }

    /**
     * Only files another app offers. A path, or an address in Vaulty itself,
     * would have this app open its own private files for whoever asked.
     */
    private fun isFromAnotherApp(uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        // "10@authority" names another user's copy of a provider.
        val authority = uri.authority?.substringAfterLast('@') ?: return false
        return packageManager.resolveContentProvider(authority, 0)?.packageName != packageName
    }

    /**
     * Null when it's larger than anything that could be kept. Of a PDF over
     * [MAX_PDF_BYTES], only enough to tell that it is one.
     */
    private fun read(uri: Uri): ByteArray? {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        var pdf: Boolean? = null
        contentResolver.openInputStream(uri)?.use { input ->
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                if (out.size() + n > MAX_SOURCE_BYTES) return null
                out.write(buffer, 0, n)
                if (pdf == null && out.size() >= 1024) pdf = isPdf(out.toByteArray())
                if (pdf == true && out.size() > MAX_PDF_BYTES) break
            }
        } ?: return null
        return out.toByteArray()
    }

    private fun name(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) it.getString(0).take(MAX_NAME) else null
        }
    } catch (e: Exception) {
        null
    }

    /** Readers accept a little junk before the header, so the app does too. */
    private fun isPdf(bytes: ByteArray): Boolean {
        val header = "%PDF-".toByteArray()
        val last = minOf(bytes.size, 1024) - header.size
        return (0..last).any { at -> header.indices.all { bytes[at + it] == header[it] } }
    }

    /**
     * The photo as the app stores one: upright, no side over [PHOTO_SIDE], and
     * without the place and time a camera writes into it. Null if it isn't one.
     */
    private fun photo(bytes: ByteArray): ByteArray? {
        val bitmap = (if (Build.VERSION.SDK_INT >= 28) decode(bytes) else decodeOld(bytes)) ?: return null
        // JPEG has no transparency, and would turn it black.
        val solid = if (!bitmap.hasAlpha()) bitmap else
            Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888).also {
                Canvas(it).apply {
                    drawColor(Color.WHITE)
                    drawBitmap(bitmap, 0f, 0f, null)
                }
                bitmap.recycle()
            }
        val out = ByteArrayOutputStream()
        val written = solid.compress(Bitmap.CompressFormat.JPEG, PHOTO_QUALITY, out)
        solid.recycle()
        return if (written) out.toByteArray() else null
    }

    @androidx.annotation.RequiresApi(28)
    private fun decode(bytes: ByteArray): Bitmap? = try {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val scale = PHOTO_SIDE.toDouble() / max(info.size.width, info.size.height)
            if (scale < 1) {
                decoder.setTargetSize(
                    max(1, (info.size.width * scale).roundToInt()),
                    max(1, (info.size.height * scale).roundToInt()),
                )
            }
        }
    } catch (e: java.io.IOException) {
        null
    }

    /** Before Android 9: no ImageDecoder, which turns photos upright itself. */
    private fun decodeOld(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        val longest = max(options.outWidth, options.outHeight)
        if (longest <= 0) return null
        options.inJustDecodeBounds = false
        options.inSampleSize = Integer.highestOneBit(max(1, longest / PHOTO_SIDE))
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        val turn = Matrix()
        val scale = PHOTO_SIDE.toFloat() / max(bitmap.width, bitmap.height)
        if (scale < 1) turn.postScale(scale, scale)
        val orientation = try {
            ExifInterface(ByteArrayInputStream(bytes))
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        } catch (e: java.io.IOException) {
            ExifInterface.ORIENTATION_NORMAL
        }
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> turn.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> turn.postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> turn.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> turn.apply { postRotate(90f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_90 -> turn.postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> turn.apply { postRotate(270f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_270 -> turn.postRotate(270f)
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, turn, true)
    }
}
