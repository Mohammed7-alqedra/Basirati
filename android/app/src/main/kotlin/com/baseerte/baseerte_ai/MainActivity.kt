package com.baseerte.baseerte_ai

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Sends Volume Up presses to Flutter:
 *  - short press -> "volumeUpShort" (room number)
 *  - two quick short presses -> "volumeUpDouble" (find an empty chair)
 *  - long press  -> "volumeUpLong"  (say the objects in front of the user)
 * and Volume Down (Jordanian money):
 *  - one press    -> "volumeDownShort"  (say each piece)
 *  - two presses  -> "volumeDownDouble" (say the total)
 * The volume itself does not change while the app is open.
 */
class MainActivity : FlutterActivity() {

    private var channel: MethodChannel? = null
    private var downTime = 0L
    private var longPressSent = false
    private val handler = Handler(Looper.getMainLooper())
    private var downPending = false   // first Volume Down press waiting for a second one
    private var upPending = false     // first short Volume Up press waiting for a second one
    private val sendUpShort = Runnable {
        upPending = false
        channel?.invokeMethod("volumeUpShort", null)
    }
    private val sendDownShort = Runnable {
        downPending = false
        channel?.invokeMethod("volumeDownShort", null)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "basirati/keys")
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
            when (event.action) {
                KeyEvent.ACTION_DOWN -> {
                    if (event.repeatCount == 0) {
                        downTime = event.eventTime
                        longPressSent = false
                    } else if (!longPressSent && event.eventTime - downTime >= LONG_PRESS_MS) {
                        longPressSent = true
                        channel?.invokeMethod("volumeUpLong", null)
                    }
                }
                KeyEvent.ACTION_UP -> {
                    if (!longPressSent) {
                        // Some phones (e.g. Samsung) send no repeat events for the
                        // volume keys, so the press length is also checked here.
                        if (event.eventTime - downTime >= LONG_PRESS_MS) {
                            channel?.invokeMethod("volumeUpLong", null)
                        } else if (upPending) {
                            // second short press in time -> double
                            handler.removeCallbacks(sendUpShort)
                            upPending = false
                            channel?.invokeMethod("volumeUpDouble", null)
                        } else {
                            // wait a little: if no second press comes, it is a single short press
                            upPending = true
                            handler.postDelayed(sendUpShort, DOUBLE_PRESS_MS)
                        }
                    }
                }
            }
            return true   // consume the key so the volume does not change
        }
        // Volume Down (added): one press -> "volumeDownShort", two quick presses -> "volumeDownDouble"
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
            if (event.action == KeyEvent.ACTION_UP) {
                if (downPending) {
                    // second press in time -> double
                    handler.removeCallbacks(sendDownShort)
                    downPending = false
                    channel?.invokeMethod("volumeDownDouble", null)
                } else {
                    // wait a little: if no second press comes, it is a single press
                    downPending = true
                    handler.postDelayed(sendDownShort, DOUBLE_PRESS_MS)
                }
            }
            return true   // consume the key so the volume does not change
        }
        return super.dispatchKeyEvent(event)
    }

    companion object {
        private const val LONG_PRESS_MS = 600L
        private const val DOUBLE_PRESS_MS = 400L
    }
}

