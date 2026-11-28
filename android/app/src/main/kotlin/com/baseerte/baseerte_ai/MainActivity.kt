package com.baseerte.baseerte_ai

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var downTime = 0L
    private var longPressSent = false
    private val handler = Handler(Looper.getMainLooper())
    private var downPending = false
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
                        if (event.eventTime - downTime >= LONG_PRESS_MS) {
                            channel?.invokeMethod("volumeUpLong", null)
                        } else {
                            channel?.invokeMethod("volumeUpShort", null)
                        }
                    }
                }
            }
            return true
        }
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
            if (event.action == KeyEvent.ACTION_UP) {
                if (downPending) {
                    handler.removeCallbacks(sendDownShort)
                    downPending = false
                    channel?.invokeMethod("volumeDownDouble", null)
                } else {
                    downPending = true
                    handler.postDelayed(sendDownShort, DOUBLE_PRESS_MS)
                }
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }
    override fun onDestroy() {
        handler.removeCallbacks(sendDownShort)
        channel = null
        super.onDestroy()
    }
    companion object {
        private const val LONG_PRESS_MS = 600L
        private const val DOUBLE_PRESS_MS = 400L
    }
}
