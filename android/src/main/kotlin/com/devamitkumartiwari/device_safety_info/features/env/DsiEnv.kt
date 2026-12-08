package com.devamitkumartiwari.device_safety_info.features.env

import android.content.Context

/**
 * Secure env values for Kotlin code, such as an SDK you initialise in `Application.onCreate`.
 * The value is decrypted by the same native code and guard as the Dart side, and never passes
 * through Dart.
 *
 * ```kotlin
 * val key: ByteArray = DsiEnv.secret(context, "MAPS_KEY")
 * try { MapsSdk.init(String(key)) } finally { key.fill(0) }
 * ```
 *
 * Builds whose key is released by a server (`remote: kek_file`) must be opened from Dart first
 * (`AppEnv.init(remote: ...)`); `biometric: true` keys can only be read from Dart, which shows
 * the prompt. Values can't be used in `AndroidManifest.xml` placeholders: those are plain text
 * in the APK by design.
 */
object DsiEnv {
    /** No guard checks. Local debugging only. */
    const val GUARD_NONE = 0

    /** Refuses on hooking and debugger signals (the default). */
    const val GUARD_STANDARD = 0x1E7

    /** Also refuses on root files, root mounts and patched libc. */
    const val GUARD_STRICT = GUARD_STANDARD or 0x8 or 0x200 or 0x400

    private val loaded: Boolean by lazy {
        try {
            System.loadLibrary("dsi")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }
    }

    /** Whether this app was built with secure env. */
    @JvmStatic
    fun isAvailable(): Boolean = info() and DsiEnvCodes.INFO_CONFIGURED != 0

    /** The secret [name]. Zero the array after use. */
    @JvmStatic
    @JvmOverloads
    fun secret(context: Context, name: String, guard: Int = GUARD_STANDARD): ByteArray =
        read(context, name, guard)

    /** The value of the non-secret [name] as text. */
    @JvmStatic
    @JvmOverloads
    fun string(context: Context, name: String, guard: Int = GUARD_STANDARD): String {
        val value = read(context, name, guard, wantSecret = false)
        return String(value, Charsets.UTF_8)
    }

    private fun info(): Int =
        if (!loaded) 0 else try {
            nativeInfo()
        } catch (_: UnsatisfiedLinkError) {
            0
        }

    @Synchronized
    private fun read(context: Context, name: String, guard: Int, wantSecret: Boolean = true): ByteArray {
        val info = info()
        DsiEnvCodes.checkOpenable(info)
        if (info and DsiEnvCodes.INFO_OPEN == 0) {
            val binding =
                if (info and DsiEnvCodes.INFO_BOUND != 0) context.packageName.toByteArray() else ByteArray(0)
            val fired = IntArray(1)
            DsiEnvCodes.check(nativeOpen(guard, binding, fired), fired[0])
        }
        val meta = IntArray(3)
        val value = nativeGet(name.toByteArray(Charsets.UTF_8), meta)
        DsiEnvCodes.check(meta[0], meta[2], name)
        if (!wantSecret && meta[1] and DsiEnvCodes.FLAG_SECRET != 0) {
            value?.fill(0)
            throw DsiEnvException(
                DsiEnvCodes.SECRET_AS_STRING,
                "$name is secret: read it with DsiEnv.secret() and zero the array after use.",
            )
        }
        return value ?: throw DsiEnvException(DsiEnvCodes.INVALID, "No value for $name.")
    }

    @JvmStatic private external fun nativeInfo(): Int

    @JvmStatic private external fun nativeOpen(guard: Int, binding: ByteArray, firedOut: IntArray): Int

    @JvmStatic private external fun nativeGet(name: ByteArray, meta: IntArray): ByteArray?
}

/** A secure env read failed; [code] is one of the `DSI_ENV_*` results (see `src/dsi_env.h`). */
class DsiEnvException(val code: Int, message: String) : Exception(message)

/** Result codes and their messages; pure, so it is unit-tested on the JVM. */
object DsiEnvCodes {
    const val OK = 0
    const val NOT_CONFIGURED = -1
    const val GUARD_REFUSED = -2
    const val INTEGRITY = -3
    const val NOT_FOUND = -4
    const val NOT_OPEN = -5
    const val INVALID = -6
    const val REMOTE_REQUIRED = -7
    const val LOCKED = -11
    const val SECRET_AS_STRING = -100

    const val INFO_CONFIGURED = 1
    const val INFO_BOUND = 2
    const val INFO_OPEN = 4
    const val INFO_REMOTE = 8

    const val FLAG_SECRET = 1

    /** Throws when the env can't be opened from Kotlin at all. */
    fun checkOpenable(info: Int) {
        if (info and INFO_CONFIGURED == 0) {
            throw DsiEnvException(
                NOT_CONFIGURED,
                "Secure env isn't set up: add hooks.user_defines.device_safety_info.secure_env " +
                    "to the app's pubspec.yaml and rebuild.",
            )
        }
        if (info and INFO_REMOTE != 0 && info and INFO_OPEN == 0) {
            throw DsiEnvException(
                REMOTE_REQUIRED,
                "This build's key is released by your server: open it from Dart first " +
                    "(AppEnv.init(remote: ...)).",
            )
        }
    }

    /** Throws for an error [code] (a length or 0 is fine). */
    fun check(code: Int, fired: Int, name: String? = null) {
        if (code >= 0) return
        throw DsiEnvException(code, message(code, fired, name))
    }

    fun message(code: Int, fired: Int, name: String? = null): String = when (code) {
        GUARD_REFUSED -> "Secure config was not decrypted: the app environment looks " +
            "compromised (signals 0x${Integer.toHexString(fired)})."
        INTEGRITY -> "Secure config failed its integrity check (modified app or data, or a " +
            "bind_app_id mismatch)."
        NOT_FOUND -> "No secure env key ${name ?: ""}.".replace("key .", "key.")
        NOT_OPEN -> "Secure config is closed (a guard check fired, or it was closed)."
        REMOTE_REQUIRED -> "This build's key is released by your server: open it from Dart first."
        LOCKED -> "${name ?: "This key"} needs biometric confirmation: read it from Dart " +
            "(AppEnv.secret shows the prompt)."
        NOT_CONFIGURED -> "Secure env isn't set up."
        else -> "Secure env read failed (code $code)."
    }
}
