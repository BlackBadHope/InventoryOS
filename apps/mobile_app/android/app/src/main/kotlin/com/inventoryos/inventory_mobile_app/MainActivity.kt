package com.inventoryos.inventory_mobile_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var hardwareBridgePlugin: HardwareBridgePlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hardwareBridgePlugin?.detach()
        hardwareBridgePlugin = HardwareBridgePlugin(applicationContext).also { plugin ->
            plugin.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        hardwareBridgePlugin?.detach()
        hardwareBridgePlugin = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        hardwareBridgePlugin?.detach()
        hardwareBridgePlugin = null
        super.onDestroy()
    }
}
