package com.apex.vaulty.vaulty

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FragmentActivity is required by local_auth for the biometric prompt.
class MainActivity : FlutterFragmentActivity() {
    private var calendar: CalendarBridge? = null
    private var clipboard: ClipboardBridge? = null
    private var share: ShareBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val bridge = CalendarBridge(this)
        calendar = bridge
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CalendarBridge.CHANNEL).setMethodCallHandler(bridge)
        // Only used once someone signs in, which accounts keep off by default.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BlockStoreBridge.CHANNEL)
            .setMethodCallHandler(BlockStoreBridge(this))
        val shares = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ShareBridge.CHANNEL)
        share = ShareBridge(this, shares).also(shares::setMethodCallHandler)
        val copies = ClipboardBridge(this)
        clipboard = copies
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ClipboardBridge.CHANNEL).setMethodCallHandler(copies)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        share?.close()
        share = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Only now may Vaulty look at the clipboard.
        if (hasFocus) clipboard?.clearIfDue()
    }

    @Deprecated("Still how a FragmentActivity hears back from requestPermissions")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        calendar?.onPermissionResult(requestCode)
    }
}
