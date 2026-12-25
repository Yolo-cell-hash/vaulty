package com.apex.vaulty.vaulty

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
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
    private const val VERSION: Byte = 1
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128
    private const val KEY_BYTES = 32
    private const val WRAPPED_BYTES = KEY_BYTES + TAG_BITS / 8
    private const val HEADER_BYTES = 1 + IV_BYTES + WRAPPED_BYTES + IV_BYTES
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

    fun put(context: Context, contents: ByteArray) {
        val key = ByteArray(KEY_BYTES).also(SecureRandom()::nextBytes)
        // The Keystore picks its own nonce, and encrypts only the small key:
        // running a whole PDF through it takes seconds on some phones.
        val wrap = Cipher.getInstance(ALGORITHM).apply { init(Cipher.ENCRYPT_MODE, wrappingKey()) }
        val wrapped = wrap.doFinal(key)
        val seal = Cipher.getInstance(ALGORITHM).apply { init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES")) }
        val sealed = seal.doFinal(contents)
        key.fill(0)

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
                it.write(seal.iv)
                it.write(sealed)
                it.fd.sync()
            }
            if (!partial.renameTo(File(dir, id + EXTENSION))) throw IOException("Share not saved")
        } finally {
            partial.delete()
        }
        Handler(Looper.getMainLooper()).post { onArrived?.invoke() }
    }

    /** It will never open: damaged, or its key is gone. */
    class Broken : Exception()

    /** Throws [Broken], or anything else when it only can't be read right now. */
    fun read(context: Context, id: String): ByteArray = try {
        open(file(context, id).readBytes())
    } catch (e: AEADBadTagException) {
        throw Broken()
    }

    private fun open(bytes: ByteArray): ByteArray {
        if (bytes.size <= HEADER_BYTES || bytes[0] != VERSION) throw Broken()
        var at = 1
        fun next(size: Int) = bytes.copyOfRange(at, at + size).also { at += size }
        val wrapIv = next(IV_BYTES)
        val wrapped = next(WRAPPED_BYTES)
        val iv = next(IV_BYTES)
        val key = Cipher.getInstance(ALGORITHM)
            .apply { init(Cipher.DECRYPT_MODE, wrappingKey(), GCMParameterSpec(TAG_BITS, wrapIv)) }
            .doFinal(wrapped)
        return Cipher.getInstance(ALGORITHM)
            .apply { init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, iv)) }
            .doFinal(bytes, at, bytes.size - at)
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
