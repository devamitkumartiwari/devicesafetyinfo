package com.devamitkumartiwari.device_safety_info.features.clipboard

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.PersistableBundle
import java.util.UUID

/**
 * Wraps ClipboardManager with a "sensitive" copy (hides the system clipboard preview UI on
 * API 33+ via ClipDescription.EXTRA_IS_SENSITIVE) and an optional auto-clear timer.
 *
 * The auto-clear only removes this plugin's own clip. Each copy carries a random token in its
 * description extras; when the user copies something else (here or in another app), the
 * pending clear is cancelled so their clipboard is left alone. Android 10+ hides the clipboard
 * from apps in the background, so when the timer fires there and the clip can't be checked,
 * it's cleared anyway: leaving a password or OTP behind is the worse failure.
 */
class ClipboardProtectionManager(private val context: Context) {

    private val clipboardManager: ClipboardManager
        get() = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    private var ownToken: String? = null
    private var autoClearRunnable: Runnable? = null
    private var autoClearHandler: Handler? = null
    private var watching = false

    private val changeWatcher = ClipboardManager.OnPrimaryClipChangedListener {
        if (ownClip() == false) cancelPendingAutoClear()
    }

    fun copyToClipboard(text: String, sensitive: Boolean, autoClearMillis: Long?, mainHandler: Handler) {
        cancelPendingAutoClear()
        val token = UUID.randomUUID().toString()
        val clip = ClipData.newPlainText(LABEL, text)
        clip.description.extras = PersistableBundle().apply {
            putString(EXTRA_TOKEN, token)
            if (sensitive && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        ownToken = token
        clipboardManager.setPrimaryClip(clip)
        if (autoClearMillis != null) {
            val runnable = Runnable {
                autoClearRunnable = null
                autoClearHandler = null
                stopWatching()
                if (ownClip() != false) clearClipboard()
            }
            autoClearRunnable = runnable
            autoClearHandler = mainHandler
            startWatching()
            mainHandler.postDelayed(runnable, autoClearMillis)
        }
    }

    /** Clears the clipboard, whatever is on it (the explicit `clear()` API). */
    fun clearClipboard() {
        cancelPendingAutoClear()
        ownToken = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            clipboardManager.clearPrimaryClip()
        } else {
            clipboardManager.setPrimaryClip(ClipData.newPlainText("", ""))
        }
    }

    fun addChangeListener(listener: ClipboardManager.OnPrimaryClipChangedListener) {
        clipboardManager.addPrimaryClipChangedListener(listener)
    }

    fun removeChangeListener(listener: ClipboardManager.OnPrimaryClipChangedListener) {
        clipboardManager.removePrimaryClipChangedListener(listener)
    }

    /**
     * `true` when the current clip is the one this manager copied last, `false` when it's
     * someone else's, `null` when the clipboard can't be read (background on Android 10+, or
     * empty). Reads only the description, which doesn't trigger the "pasted" notice.
     */
    private fun ownClip(): Boolean? {
        val description = try {
            clipboardManager.primaryClipDescription
        } catch (_: Exception) {
            null
        } ?: return null
        return isOwn(description.extras?.getString(EXTRA_TOKEN), ownToken)
    }

    private fun startWatching() {
        if (watching) return
        clipboardManager.addPrimaryClipChangedListener(changeWatcher)
        watching = true
    }

    private fun stopWatching() {
        if (!watching) return
        clipboardManager.removePrimaryClipChangedListener(changeWatcher)
        watching = false
    }

    private fun cancelPendingAutoClear() {
        autoClearRunnable?.let { autoClearHandler?.removeCallbacks(it) }
        autoClearRunnable = null
        autoClearHandler = null
        stopWatching()
    }

    companion object {
        private const val LABEL = "device_safety_info"
        private const val EXTRA_TOKEN = "com.devamitkumartiwari.device_safety_info.CLIP_TOKEN"

        /** Whether a clip carrying [clipToken] is the one copied with [ownToken]. Pure, for tests. */
        fun isOwn(clipToken: String?, ownToken: String?): Boolean =
            ownToken != null && clipToken == ownToken
    }
}
