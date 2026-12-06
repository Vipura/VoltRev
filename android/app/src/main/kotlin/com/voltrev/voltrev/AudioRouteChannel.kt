package com.voltrev.voltrev

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Minimal Android-only MethodChannel reporting the active media output audio
 * route(s) via AudioManager.getAudioDevicesForAttributes (API 33+), falling
 * back to getDevices(GET_DEVICES_OUTPUTS) on API 23-32. Never toggles Wi-Fi
 * or Bluetooth.
 */
class AudioRouteChannel(private val context: Context) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL_NAME = "com.voltrev/audio_route"
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getActiveOutputRoutes" -> result.success(queryActiveOutputs())
            else -> result.notImplemented()
        }
    }

    private fun queryActiveOutputs(): List<Map<String, Any>> {
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return emptyList()

        val devices: List<AudioDeviceInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            audioManager.getAudioDevicesForAttributes(attrs)
        } else {
            audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
        }

        return devices.map { device ->
            mapOf(
                "type" to device.type,
                "productName" to (device.productName?.toString() ?: "Audio Output")
            )
        }
    }
}
