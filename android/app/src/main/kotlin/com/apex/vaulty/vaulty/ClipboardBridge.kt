package com.apex.vaulty.vaulty

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Copies for lib/services/private_clipboard.dart: marked as sensitive, so
 * Android 13's preview and the keyboard show dots, and for a secret, cleared
 * again after the time Dart gives. Older versions take no notice of the mark,
 * so a copy answers whether the keyboard may show it.
 *
 * Android only lets the app in front see what's on the clipboard. So when the
 * time is up while another app is open, the secret goes as soon as Vaulty is
 * back in front: clearing it unseen could throw away something copied since.
 */
class ClipboardBridge(context: Context) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "vaulty/clipboard"

        /** ClipDescription.EXTRA_IS_SENSITIVE, which only has a name since Android 13. */
        private const val SENSITIVE = "android.content.extra.IS_SENSITIVE"

        /** When a secret has to go, in milliseconds since 1970. */
        private const val CLEAR_AT = "com.apex.vaulty.CLEAR_AT"
    }

    private val clipboard = context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private val handler = Handler(Looper.getMainLooper())
    private val clear = Runnable { clearIfDue() }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "copy") return result.notImplemented()
        val text = call.argument<String>("text") ?: return result.error("ARGUMENT", "Text is required", null)
        val seconds = call.argument<Int>("seconds")
        try {
            val clip = ClipData.newPlainText("Vaulty", text)
            clip.description.extras = PersistableBundle().apply {
                putBoolean(SENSITIVE, true)
                if (seconds != null) putLong(CLEAR_AT, System.currentTimeMillis() + seconds * 1000L)
            }
            clipboard.setPrimaryClip(clip)
        } catch (e: RuntimeException) {
            // Some phones refuse a copy now and then. Dart tries the plain way.
            return result.error("CLIPBOARD", e.message, null)
        }
        clearIfDue()
        result.success(Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU)
    }

    /** Clears a secret of ours whose time is up, or comes back when it is. */
    fun clearIfDue() {
        handler.removeCallbacks(clear)
        try {
            // The description only: reading the text would tell the person that Vaulty pasted it.
            val at = clipboard.primaryClipDescription?.extras?.getLong(CLEAR_AT) ?: 0L
            if (at == 0L) return
            val left = at - System.currentTimeMillis()
            if (left > 0) {
                handler.postDelayed(clear, left)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                clipboard.clearPrimaryClip()
            } else {
                clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
            }
        } catch (e: RuntimeException) {
            // Not ours to see right now. The next time Vaulty is in front tries again.
        }
    }
}
