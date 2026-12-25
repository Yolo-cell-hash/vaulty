package com.apex.vaulty.vaulty

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.security.KeyStore
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executors
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Where things shared to Vaulty wait until the app can add them: it may be
 * locked, or not running. Each share is one file in the app's private folder,
 * encrypted with a key of its own, which is itself encrypted by a key that never
 * leaves the phone's Keystore.
 *
 * [ShareActivity] only puts shares in; [ShareBridge] hands them to the app. The
 * contents are laid out as lib/services/share_inbox.dart reads them.
 */
object ShareInbox {
    /** Shares kept waiting. Another app could otherwise fill the phone. */
    const val MAX_WAITING = 20

    private const val DIR = "share_inbox"
    private const val EXTENSION = ".share"
    private const val KEY_ALIAS = "vaulty_share_inbox"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val ALGORITHM = "AES/GCM/NoPadding"
    private const val VERSION: Byte = 2
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128
    private const val KEY_BYTES = 32
    private const val WRAPPED_BYTES = KEY_BYTES + TAG_BITS / 8
    private const val TAG_BYTES = TAG_BITS / 8
    private const val HEADER_BYTES = 1 + IV_BYTES + WRAPPED_BYTES

    /** Encrypted this much at a time, so a large share needs no second copy in memory. */
    private const val BLOCK_BYTES = 1024 * 1024
    private val ID = Regex("[0-9]{13}-[0-9a-f-]{36}")

    /** Told on the main thread when a share arrives while the app is open. */
    var onArrived: (() -> Unit)? = null

    private fun dir(context: Context) = File(context.noBackupFilesDir, DIR)

    /** The shares waiting, oldest first. Their names start with the time. */
    fun waiting(context: Context): List<String> =
        dir(context).listFiles().orEmpty()
            .filter { it.name.endsWith(EXTENSION) }
            .map { it.name.removeSuffix(EXTENSION) }
            .filter(ID::matches)
            .sorted()

    fun isFull(context: Context) = waiting(context).size >= MAX_WAITING

    /** [pieces] one after another make up the share. */
    fun put(context: Context, pieces: List<ByteArray>) {
        val key = ByteArray(KEY_BYTES).also(SecureRandom()::nextBytes)
        // The Keystore picks its own nonce, and encrypts only the small key:
        // running a whole PDF through it takes seconds on some phones.
        val wrap = Cipher.getInstance(ALGORITHM).apply { init(Cipher.ENCRYPT_MODE, wrappingKey()) }
        val wrapped = wrap.doFinal(key)

        val dir = dir(context)
        if (!dir.isDirectory && !dir.mkdirs()) throw IOException("No folder for shares")
        val id = "%013d-%s".format(java.util.Locale.ROOT, System.currentTimeMillis(), UUID.randomUUID())
        // Under another name until it's all there, so a half-written share is
        // never picked up.
        val partial = File(dir, "$id.partial")
        try {
            partial.outputStream().use {
                it.write(byteArrayOf(VERSION))
                it.write(wrap.iv)
                it.write(wrapped)
                seal(pieces, key, it)
                it.fd.sync()
            }
            if (!partial.renameTo(File(dir, id + EXTENSION))) throw IOException("Share not saved")
        } finally {
            partial.delete()
            key.fill(0)
        }
        Handler(Looper.getMainLooper()).post { onArrived?.invoke() }
    }

    /** It will never open: damaged, or its key is gone. */
    class Broken : Exception()

    /** Throws [Broken], or anything else when it only can't be read right now. */
    fun read(context: Context, id: String): ByteArray = try {
        open(file(context, id))
    } catch (e: AEADBadTagException) {
        throw Broken()
    }

    private fun seal(pieces: List<ByteArray>, key: ByteArray, out: OutputStream) {
        var left = pieces.sumOf { it.size }
        val block = ByteArray(BLOCK_BYTES)
        var filled = 0
        var index = 0L
        for (piece in pieces) {
            var at = 0
            while (at < piece.size) {
                val n = minOf(BLOCK_BYTES - filled, piece.size - at)
                piece.copyInto(block, filled, at, at + n)
                at += n
                filled += n
                left -= n
                if (filled == BLOCK_BYTES || left == 0) {
                    out.write(blockCipher(Cipher.ENCRYPT_MODE, key, index++, last = left == 0).doFinal(block, 0, filled))
                    filled = 0
                }
            }
        }
        block.fill(0)
    }

    private fun open(file: File): ByteArray = file.inputStream().buffered().use { stream ->
        val input = DataInputStream(stream)
        var left = file.length() - HEADER_BYTES
        if (left <= TAG_BYTES || input.readByte() != VERSION) throw Broken()
        val wrapIv = ByteArray(IV_BYTES).also(input::readFully)
        val wrapped = ByteArray(WRAPPED_BYTES).also(input::readFully)
        val key = Cipher.getInstance(ALGORITHM)
            .apply { init(Cipher.DECRYPT_MODE, wrappingKey(), GCMParameterSpec(TAG_BITS, wrapIv)) }
            .doFinal(wrapped)
        val sealedBlock = BLOCK_BYTES + TAG_BYTES
        val blocks = (left + sealedBlock - 1) / sealedBlock
        if (left - (blocks - 1) * sealedBlock <= TAG_BYTES) throw Broken()
        val contents = ByteArray((left - blocks * TAG_BYTES).toInt())
        val block = ByteArray(sealedBlock)
        var at = 0
        for (index in 0 until blocks) {
            val n = minOf(sealedBlock.toLong(), left).toInt()
            input.readFully(block, 0, n)
            left -= n
            at += blockCipher(Cipher.DECRYPT_MODE, key, index, last = left == 0L).doFinal(block, 0, n, contents, at)
        }
        contents
    }

    /**
     * Each share has a key of its own, so counting blocks never repeats a nonce.
     * The count and the mark on the last one mean that blocks moved around, or a
     * file cut short, won't open.
     */
    private fun blockCipher(mode: Int, key: ByteArray, index: Long, last: Boolean): Cipher {
        val nonce = ByteBuffer.allocate(IV_BYTES).putInt(if (last) 1 else 0).putLong(index).array()
        return Cipher.getInstance(ALGORITHM)
            .apply { init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce)) }
    }

    fun remove(context: Context, id: String) {
        file(context, id).delete()
    }

    /** Everything waiting, and the key: nothing left behind can be opened. */
    fun clear(context: Context) {
        dir(context).deleteRecursively()
        KeyStore.getInstance(KEYSTORE).apply { load(null) }.deleteEntry(KEY_ALIAS)
    }

    private fun file(context: Context, id: String): File {
        require(ID.matches(id)) { "Not a share" }
        return File(dir(context), id + EXTENSION)
    }

    @Synchronized
    private fun wrappingKey(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(KEY_BYTES * 8)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).apply { init(spec) }.generateKey()
    }
}

/** The app's side of [ShareInbox], for lib/services/share_inbox.dart. */
class ShareBridge(context: Context, private val channel: MethodChannel) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "vaulty/share"
        private const val TAG = "VaultyShare"
    }

    private val appContext = context.applicationContext
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val arrived: () -> Unit = { channel.invokeMethod("arrived", null) }

    init {
        ShareInbox.onArrived = arrived
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.arguments as? String ?: ""
        when (call.method) {
            "waiting" -> answer(result) { ShareInbox.waiting(appContext) }
            "read" -> answer(result) { ShareInbox.read(appContext, id) }
            "remove" -> answer(result) { ShareInbox.remove(appContext, id).let { null } }
            "clear" -> answer(result) { ShareInbox.clear(appContext).let { null } }
            else -> result.notImplemented()
        }
    }

    private fun answer(result: MethodChannel.Result, work: () -> Any?) = io.execute {
        try {
            val value = work()
            main.post { result.success(value) }
        } catch (e: Exception) {
            // The kind of failure only, never what was shared.
            Log.w(TAG, "share inbox: ${e.javaClass.simpleName}")
            val code = if (e is ShareInbox.Broken) "BROKEN" else "SHARE"
            main.post { result.error(code, e.javaClass.simpleName, null) }
        }
    }

    fun close() {
        // A newer screen may already be listening.
        if (ShareInbox.onArrived === arrived) ShareInbox.onArrived = null
        io.shutdown()
    }
}
