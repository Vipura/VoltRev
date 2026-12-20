package com.voltrev.voltrev

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val BLE_PERMISSIONS_CHANNEL = "com.voltrev/ble_permissions"
        private const val BLE_PERMISSION_REQUEST_CODE = 42019
    }

    private var pendingBlePermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AudioRouteChannel(applicationContext).register(messenger)
        MethodChannel(messenger, BLE_PERMISSIONS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "ensureBlePermissions" -> handleEnsureBlePermissions(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun requiredBlePermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT,
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
    }

    private fun handleEnsureBlePermissions(result: MethodChannel.Result) {
        val missing = requiredBlePermissions().filter { perm ->
            ContextCompat.checkSelfPermission(this, perm) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        pendingBlePermissionResult?.success(false)
        pendingBlePermissionResult = result
        ActivityCompat.requestPermissions(this, missing.toTypedArray(), BLE_PERMISSION_REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == BLE_PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingBlePermissionResult?.success(granted)
            pendingBlePermissionResult = null
        }
    }
}
