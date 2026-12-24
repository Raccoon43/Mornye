package com.zarz.mornye

import android.app.Presentation
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.Gravity
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView
import androidx.car.app.AppManager
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.SurfaceCallback
import androidx.car.app.SurfaceContainer
import androidx.car.app.hardware.CarHardwareManager
import androidx.car.app.hardware.common.CarValue
import androidx.car.app.hardware.common.OnCarDataAvailableListener
import androidx.car.app.hardware.info.Speed
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.NavigationTemplate
import androidx.car.app.validation.HostValidator
import androidx.car.app.versioning.CarAppApiLevels
import androidx.core.content.ContextCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import java.io.File
import kotlin.math.abs

/**
 * Android Auto's Canvas screen: the song's motion cover on a navigation
 * surface, played only while the car reports it is parked. A sideloaded
 * build needs Android Auto's "Unknown sources" developer setting.
 */
class CanvasCarAppService : CarAppService() {
    override fun createHostValidator(): HostValidator =
        HostValidator.Builder(applicationContext)
            .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
            .build()

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen = CanvasCarScreen(carContext)
    }
}

/**
 * Video only on a successful speed reading of zero. No permission, an
 * unknown or unavailable speed, or any motion all count as driving.
 */
internal fun isCarParked(status: Int, metersPerSecond: Float?): Boolean =
    status == CarValue.STATUS_SUCCESS && metersPerSecond != null && abs(metersPerSecond) < 0.1f

/** Raw speed when the host has it; the DHU and some cars fill only the display speed. */
internal fun knownSpeed(speed: Speed): CarValue<Float> =
    speed.rawSpeedMetersPerSecond.takeIf { it.status == CarValue.STATUS_SUCCESS }
        ?: speed.displaySpeedMetersPerSecond

private const val CAR_SPEED = "com.google.android.gms.permission.CAR_SPEED"

private class CanvasCarScreen(carContext: CarContext) :
    Screen(carContext), SurfaceCallback, DefaultLifecycleObserver {
    private val main = Handler(Looper.getMainLooper())
    private val nowFile = File(carContext.cacheDir, "spotify_canvas/now")

    // While this screen is open the app looks songs up even in the background.
    private val openFile = File(carContext.cacheDir, "spotify_canvas/car")
    private var display: VirtualDisplay? = null
    private var presentation: Presentation? = null
    private var player: ExoPlayer? = null
    private var video: TextureView? = null
    private var note: TextView? = null
    private var parked = false
    private var source: String? = null
    private var watchingSpeed = false

    private val speedListener = OnCarDataAvailableListener<Speed> { speed ->
        val known = knownSpeed(speed)
        main.post {
            parked = isCarParked(known.status, known.value)
            update()
        }
    }

    // The Flutter side rewrites the file whenever the song changes.
    private val poll = object : Runnable {
        override fun run() {
            val next = runCatching { nowFile.readText().trim() }.getOrNull()?.ifEmpty { null }
            if (next != source) {
                source = next
                load()
            }
            main.postDelayed(this, 1000)
        }
    }

    init {
        lifecycle.addObserver(this)
    }

    override fun onGetTemplate(): Template {
        val speedAllowed = hasSpeedPermission()
        val action = Action.Builder()
            .setTitle(if (speedAllowed) "Mornye" else "Allow speed")
            .setOnClickListener { if (!hasSpeedPermission()) requestSpeed() }
            .build()
        return NavigationTemplate.Builder()
            .setActionStrip(ActionStrip.Builder().addAction(action).build())
            .build()
    }

    override fun onCreate(owner: LifecycleOwner) {
        carContext.getCarService(AppManager::class.java).setSurfaceCallback(this)
        if (hasSpeedPermission()) watchSpeed() else requestSpeed()
        runCatching {
            openFile.parentFile?.mkdirs()
            openFile.writeText(Process.myPid().toString())
        }
        main.post(poll)
    }

    override fun onDestroy(owner: LifecycleOwner) {
        main.removeCallbacks(poll)
        openFile.delete()
        if (watchingSpeed) {
            runCatching { carInfo().removeSpeedListener(speedListener) }
            watchingSpeed = false
        }
        release()
    }

    override fun onSurfaceAvailable(container: SurfaceContainer) {
        release()
        // Shares the process with playback: a host quirk must not stop the music.
        try {
            show(container)
        } catch (error: RuntimeException) {
            Log.w("CanvasCar", "Surface setup failed", error)
            release()
        }
    }

    private fun show(container: SurfaceContainer) {
        val surface = container.surface ?: return
        val virtual = carContext.getSystemService(DisplayManager::class.java)
            .createVirtualDisplay(
                "MornyeCanvas",
                container.width,
                container.height,
                container.dpi,
                surface,
                0,
            )
        display = virtual
        val texture = TextureView(carContext).apply { visibility = View.INVISIBLE }
        val label = TextView(carContext).apply {
            setTextColor(Color.LTGRAY)
            textSize = 20f
            gravity = Gravity.CENTER
        }
        val root = FrameLayout(carContext).apply {
            setBackgroundColor(Color.BLACK)
            // Full size until the video's size is known; a 0x0 view never gets a surface.
            addView(texture, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
            addView(label, FrameLayout.LayoutParams(-1, -1))
        }
        video = texture
        note = label
        presentation = Presentation(carContext, virtual.display).apply {
            setContentView(root)
            show()
        }
        player = ExoPlayer.Builder(carContext).build().apply {
            volume = 0f
            repeatMode = Player.REPEAT_MODE_ALL
            trackSelectionParameters = trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
                .build()
            setVideoTextureView(texture)
            addListener(object : Player.Listener {
                override fun onVideoSizeChanged(size: VideoSize) =
                    fit(texture, size, container.width, container.height)
            })
        }
        load()
    }

    override fun onSurfaceDestroyed(container: SurfaceContainer) = release()

    private fun load() {
        val p = player ?: return
        val src = source
        if (src == null) {
            p.stop()
            p.clearMediaItems()
        } else {
            p.setMediaItem(MediaItem.fromUri(src))
            p.prepare()
        }
        update()
    }

    private fun update() {
        val show = parked && source != null
        video?.visibility = if (show) View.VISIBLE else View.INVISIBLE
        note?.text = when {
            source == null -> "No motion cover for this song"
            !parked -> "Motion cover plays while parked"
            else -> ""
        }
        player?.playWhenReady = show
    }

    private fun release() {
        player?.release()
        player = null
        presentation?.dismiss()
        presentation = null
        display?.release()
        display = null
        video = null
        note = null
    }

    private fun hasSpeedPermission() =
        carContext.carAppApiLevel >= CarAppApiLevels.LEVEL_3 &&
            ContextCompat.checkSelfPermission(carContext, CAR_SPEED) ==
            PackageManager.PERMISSION_GRANTED

    private fun requestSpeed() {
        if (carContext.carAppApiLevel < CarAppApiLevels.LEVEL_3) return
        carContext.requestPermissions(listOf(CAR_SPEED)) { granted, _ ->
            if (CAR_SPEED in granted) watchSpeed()
            invalidate()
        }
    }

    private fun watchSpeed() {
        if (watchingSpeed) return
        runCatching {
            carInfo().addSpeedListener(ContextCompat.getMainExecutor(carContext), speedListener)
            watchingSpeed = true
        }
    }

    private fun carInfo() = carContext.getCarService(CarHardwareManager::class.java).carInfo
}

/** Fits the video's aspect inside the car screen, centered. */
private fun fit(view: TextureView, size: VideoSize, width: Int, height: Int) {
    if (size.width == 0 || size.height == 0) return
    val aspect = size.width * size.pixelWidthHeightRatio / size.height
    val (w, h) = if (width / height.toFloat() > aspect) {
        (height * aspect).toInt() to height
    } else {
        width to (width / aspect).toInt()
    }
    view.layoutParams = FrameLayout.LayoutParams(w, h, Gravity.CENTER)
}
