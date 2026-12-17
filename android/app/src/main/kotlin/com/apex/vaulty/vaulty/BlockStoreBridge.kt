package com.apex.vaulty.vaulty

import android.content.Context
import android.util.Log
import com.google.android.gms.auth.blockstore.Blockstore
import com.google.android.gms.auth.blockstore.DeleteBytesRequest
import com.google.android.gms.auth.blockstore.RetrieveBytesRequest
import com.google.android.gms.auth.blockstore.StoreBytesData
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Android keychain copy of a vault key (KEYS.md), for
 * lib/services/vault_keys.dart: Google's Block Store, which Google backs up end
 * to end encrypted with the phone's screen lock and restores on a new phone or
 * after a reinstall.
 *
 * A copy is only ever written with cloud backup on, and only when Block Store
 * says that backup will be end-to-end encrypted (Android 9+ with a screen
 * lock). Without that, `save` writes nothing and returns false: KEYS.md allows
 * this copy only where Google can't read it. Writing without cloud backup would
 * also delete an earlier backed-up copy, so it's never done.
 *
 * Values are raw key bytes; Dart checks their length. Nothing is logged but
 * failures, and never a value.
 */
class BlockStoreBridge(context: Context) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "vaulty/blockstore"
        private const val TAG = "VaultyBlockStore"

        /** Block Store's own limit per entry. A vault key is 32 bytes. */
        private const val MAX_BYTES = 4096
    }

    private val appContext = context.applicationContext

    // Made on first use, so a build with accounts off never touches Block Store.
    private val client by lazy { Blockstore.getClient(appContext) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val key = call.argument<String>("key")
        if (key.isNullOrEmpty()) return result.error("ARGUMENT", "A key is required", null)
        when (call.method) {
            "save" -> save(key, call.argument<ByteArray>("bytes"), result)
            "read" -> read(key, result)
            "delete" -> delete(key, result)
            else -> result.notImplemented()
        }
    }

    private fun save(key: String, bytes: ByteArray?, result: MethodChannel.Result) {
        if (bytes == null || bytes.isEmpty() || bytes.size > MAX_BYTES) {
            return result.error("ARGUMENT", "Bytes must be 1 to $MAX_BYTES long", null)
        }
        client.isEndToEndEncryptionAvailable()
            .addOnSuccessListener { e2ee ->
                if (!e2ee) return@addOnSuccessListener result.success(false)
                val data = StoreBytesData.Builder()
                    .setKey(key)
                    .setBytes(bytes)
                    .setShouldBackupToCloud(true)
                    .build()
                client.storeBytes(data)
                    .addOnSuccessListener { result.success(true) }
                    .addOnFailureListener { fail("save", it, result) }
            }
            .addOnFailureListener { fail("save", it, result) }
    }

    private fun read(key: String, result: MethodChannel.Result) {
        val request = RetrieveBytesRequest.Builder().setKeys(listOf(key)).build()
        client.retrieveBytes(request)
            .addOnSuccessListener { response -> result.success(response.blockstoreDataMap[key]?.bytes) }
            .addOnFailureListener { fail("read", it, result) }
    }

    private fun delete(key: String, result: MethodChannel.Result) {
        val request = DeleteBytesRequest.Builder().setKeys(listOf(key)).build()
        client.deleteBytes(request)
            .addOnSuccessListener { found -> result.success(found) }
            .addOnFailureListener { fail("delete", it, result) }
    }

    private fun fail(what: String, e: Exception, result: MethodChannel.Result) {
        Log.w(TAG, "Block Store $what failed: ${e.javaClass.simpleName}")
        result.error("BLOCKSTORE", "Block Store $what failed", null)
    }
}
