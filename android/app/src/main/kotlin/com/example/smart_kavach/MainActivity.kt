package com.example.smart_kavach

import android.media.AudioManager
import android.media.ToneGenerator
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var toneGenerator: ToneGenerator? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smartkavach/alarm")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "playSirenBeep" -> {
                        playTone(ToneGenerator.TONE_SUP_ERROR, 380)
                        result.success(true)
                    }
                    "playPeerAlert" -> {
                        playTone(ToneGenerator.TONE_PROP_BEEP2, 650)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun playTone(toneType: Int, durationMs: Int) {
        try {
            if (toneGenerator == null) {
                toneGenerator = ToneGenerator(AudioManager.STREAM_ALARM, 100)
            }
            toneGenerator?.startTone(toneType, durationMs)
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        try {
            toneGenerator?.release()
            toneGenerator = null
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
