package com.voltrev.voltrev

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AudioRouteChannel(applicationContext).register(flutterEngine.dartExecutor.binaryMessenger)
    }
}
