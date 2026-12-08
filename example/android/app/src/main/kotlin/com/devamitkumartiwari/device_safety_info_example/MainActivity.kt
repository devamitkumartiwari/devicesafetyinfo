package com.devamitkumartiwari.device_safety_info_example

import com.devamitkumartiwari.device_safety_info.features.env.DsiEnv
import com.devamitkumartiwari.device_safety_info.features.env.DsiEnvException
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Env demo "Native access": reads a secret with DsiEnv (no Dart involved) and returns
        // only a fingerprint, so the demo can compare it with Dart's read.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "device_safety_info_example/env")
            .setMethodCallHandler { call, result ->
                if (call.method != "fingerprint") return@setMethodCallHandler result.notImplemented()
                val key = call.argument<String>("key") ?: return@setMethodCallHandler result.error("args", "key", null)
                try {
                    val bytes = DsiEnv.secret(applicationContext, key)
                    try {
                        result.success(fingerprint(bytes))
                    } finally {
                        bytes.fill(0)
                    }
                } catch (e: DsiEnvException) {
                    result.error("env", e.message, e.code)
                }
            }
    }

    /** FNV-1a, 32 bit, as 8 hex digits (matches the Dart demo). */
    private fun fingerprint(bytes: ByteArray): String {
        var h = 0x811c9dc5L
        for (b in bytes) {
            h = ((h xor (b.toLong() and 0xFF)) * 0x01000193L) and 0xFFFFFFFFL
        }
        return "%08x".format(h)
    }
}
