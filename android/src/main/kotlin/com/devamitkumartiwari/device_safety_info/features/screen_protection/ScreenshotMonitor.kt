package com.devamitkumartiwari.device_safety_info.features.screen_protection

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.MediaStore
import com.devamitkumartiwari.device_safety_info.core.Disposable
import com.devamitkumartiwari.device_safety_info.core.PluginHost
import com.devamitkumartiwari.device_safety_info.generated.PigeonEventSink
import com.devamitkumartiwari.device_safety_info.generated.ScreenshotTakenStreamHandler
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Reports screenshots: Activity.ScreenCaptureCallback on Android 14+, otherwise a MediaStore
 * observer that matches "screenshot" in new image paths.
 *
 * The Android 14 callback belongs to an activity, so it's moved to each newly attached
 * activity (recreation, late attach). The MediaStore path needs the app to hold
 * READ_MEDIA_IMAGES (13) / READ_EXTERNAL_STORAGE (12 and lower); without it the stream reports
 * `permission_denied` instead of staying silent.
 */
class ScreenshotMonitor(private val host: PluginHost) : ScreenshotTakenStreamHandler(), Disposable {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var sink: PigeonEventSink<Long>? = null
    private var contentObserver: ContentObserver? = null
    private var api34Callback: Any? = null // Activity.ScreenCaptureCallback
    private var api34Activity: Activity? = null
    private var api34Executor: ExecutorService? = null

    private val useApi34 get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE

    override fun onListen(p0: Any?, sink: PigeonEventSink<Long>) {
        this.sink = sink
        try {
            if (useApi34) registerApi34() else startObserver()
        } catch (e: SecurityException) {
            sink.error("permission_denied", e.message, null)
        }
    }

    override fun onCancel(p0: Any?) = dispose()

    /** Moves the Android 14 callback to the newly attached activity while listening. */
    fun onActivityAttached() {
        if (sink == null || !useApi34) return
        try {
            registerApi34()
        } catch (e: SecurityException) {
            sink?.error("permission_denied", e.message, null)
        }
    }

    fun onActivityDetached() {
        if (useApi34) unregisterApi34()
    }

    private fun emit() {
        mainHandler.post { sink?.success(System.currentTimeMillis()) }
    }

    @Suppress("NewApi")
    private fun registerApi34() {
        val act = host.activity ?: return
        if (api34Activity === act) return
        unregisterApi34()
        val executor = api34Executor ?: Executors.newSingleThreadExecutor().also { api34Executor = it }
        val callback = Activity.ScreenCaptureCallback { emit() }
        act.registerScreenCaptureCallback(executor, callback)
        api34Callback = callback
        api34Activity = act
    }

    @Suppress("NewApi")
    private fun unregisterApi34() {
        val act = api34Activity
        (api34Callback as? Activity.ScreenCaptureCallback)?.let {
            try {
                act?.unregisterScreenCaptureCallback(it)
            } catch (_: Exception) {
            }
        }
        api34Callback = null
        api34Activity = null
    }

    private fun startObserver() {
        val ctx = host.context ?: return
        val observer = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                uri?.let { checkIfScreenshot(it) }
            }
        }
        ctx.contentResolver.registerContentObserver(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, observer,
        )
        contentObserver = observer
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        if (ctx.checkPermission(permission, Process.myPid(), Process.myUid()) != PackageManager.PERMISSION_GRANTED) {
            // Keep observing: detection starts working if the app is granted the permission later.
            sink?.error("permission_denied", "Screenshot detection below Android 14 needs $permission", null)
        }
    }

    private fun checkIfScreenshot(uri: Uri) {
        try {
            val projection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                arrayOf(MediaStore.Images.Media.RELATIVE_PATH)
            } else {
                @Suppress("DEPRECATION")
                arrayOf(MediaStore.Images.Media.DATA)
            }
            host.context?.contentResolver?.query(uri, projection, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val path = cursor.getString(0) ?: return
                    if (path.contains("screenshot", ignoreCase = true)) emit()
                }
            }
        } catch (_: Exception) {
        }
    }

    override fun dispose() {
        contentObserver?.let { host.context?.contentResolver?.unregisterContentObserver(it) }
        contentObserver = null
        if (useApi34) unregisterApi34()
        api34Executor?.shutdown()
        api34Executor = null
        sink = null
    }
}
