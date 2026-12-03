package com.inventoryos.inventory_mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android Hardware Bridge for InventoryOS.
 *
 * Exposes safe, permission-guarded access to:
 * - Hardware capabilities probe
 * - Wi-Fi SSID / BSSID telemetry (Android 12+ NetworkCapabilities + WifiInfo)
 * - GPS / Network / Passive location fix
 * - BLE GATT Mesh advertising, scanning, GATT server & client frame transport
 * - Bonded Bluetooth thermal printer enumeration & RFCOMM SPP ESC/POS/ZPL printing
 *
 * Never throws uncaught SecurityException or crashes the Flutter UI thread.
 */
class HardwareBridgePlugin(
    private val context: Context,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL_NAME = "com.inventoryos/hardware_bridge"
        const val BLE_EVENTS_CHANNEL_NAME = "com.inventoryos/hardware_ble_events"

        val DEFAULT_GATT_SERVICE_UUID: UUID =
            UUID.fromString("7a9e0001-494f-5359-4e43-000000000001")
        val DEFAULT_GATT_DELTA_CHAR_UUID: UUID =
            UUID.fromString("7a9e0002-494f-5359-4e43-000000000001")
        val DEFAULT_GATT_UPGRADE_CHAR_UUID: UUID =
            UUID.fromString("7a9e0003-494f-5359-4e43-000000000001")
        val CCCD_UUID: UUID =
            UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        val SPP_PRINTER_UUID: UUID =
            UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    }

    private var methodChannel: MethodChannel? = null
    private var bleEventChannel: EventChannel? = null

    @Volatile
    private var bleEventSink: EventChannel.EventSink? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor: ExecutorService = Executors.newCachedThreadPool()

    // BLE runtime state
    private var activeAdvertiser: BluetoothLeAdvertiser? = null
    private var activeAdvertiseCallback: AdvertiseCallback? = null
    private var activeScanner: BluetoothLeScanner? = null
    private var activeScanCallback: ScanCallback? = null
    private var activeScanServiceUuid: UUID = DEFAULT_GATT_SERVICE_UUID
    private var activeGattServer: BluetoothGattServer? = null
    private var deltaServerCharacteristic: BluetoothGattCharacteristic? = null
    private var upgradeServerCharacteristic: BluetoothGattCharacteristic? = null

    @Volatile
    private var wifiUpgradePayloadBytes: ByteArray = ByteArray(0)

    private val connectedServerDevices = ConcurrentHashMap<String, BluetoothDevice>()
    private val activeClientGatts = ConcurrentHashMap<String, BluetoothGatt>()

    fun attach(messenger: BinaryMessenger) {
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
        bleEventChannel = EventChannel(messenger, BLE_EVENTS_CHANNEL_NAME).also {
            it.setStreamHandler(this)
        }
    }

    fun detach() {
        runCatching { stopBleScanInternal() }
        runCatching { stopBleAdvertisingInternal() }
        closeAllClientGatts()
        bleEventSink = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        bleEventChannel?.setStreamHandler(null)
        bleEventChannel = null
        ioExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        bleEventSink = events
    }

    override fun onCancel(arguments: Any?) {
        bleEventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getHardwareCapabilities" -> handleGetHardwareCapabilities(result)
                "readWifiContext" -> handleReadWifiContext(result)
                "readGpsLocation" -> handleReadGpsLocation(call, result)
                "bleStartAdvertising" -> handleBleStartAdvertising(call, result)
                "bleStopAdvertising" -> handleBleStopAdvertising(result)
                "bleStartScan" -> handleBleStartScan(call, result)
                "bleStopScan" -> handleBleStopScan(result)
                "bleSendFrame" -> handleBleSendFrame(call, result)
                "listBondedPrinters" -> handleListBondedPrinters(result)
                "printRawBytes" -> handlePrintRawBytes(call, result)
                else -> result.notImplemented()
            }
        } catch (se: SecurityException) {
            postResult(
                result,
                errorMap("PERMISSION_DENIED", se.message ?: "Required Android permission is missing"),
            )
        } catch (t: Throwable) {
            postResult(
                result,
                errorMap("NATIVE_BRIDGE_ERROR", t.message ?: t.javaClass.simpleName),
            )
        }
    }

    // -------------------------------------------------------------------------
    // 1. Hardware Capabilities
    // -------------------------------------------------------------------------

    private fun handleGetHardwareCapabilities(result: MethodChannel.Result) {
        val pm = context.packageManager
        val hasWifi = pm.hasSystemFeature(PackageManager.FEATURE_WIFI)
        val hasGps = pm.hasSystemFeature(PackageManager.FEATURE_LOCATION_GPS) ||
            pm.hasSystemFeature(PackageManager.FEATURE_LOCATION_NETWORK)
        val hasBleFeature = pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)
        val hasBtClassic = pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH)

        val btAdapter = getBluetoothAdapterSafe()
        val btEnabled = runCatching { btAdapter?.isEnabled == true }.getOrDefault(false)
        val blePeripheralSupported = hasBleFeature && btAdapter != null &&
            runCatching { btAdapter.isMultipleAdvertisementSupported }.getOrDefault(false)

        val payload = hashMapOf<String, Any?>(
            "ok" to true,
            "platform" to "android",
            "sdkInt" to Build.VERSION.SDK_INT,
            "wifi" to hasWifi,
            "gps" to hasGps,
            "bleCentral" to (hasBleFeature && btAdapter != null),
            "blePeripheral" to blePeripheralSupported,
            "bluetoothClassicPrinter" to (hasBtClassic && btAdapter != null),
            "bluetoothEnabled" to btEnabled,
            "permissions" to hashMapOf<String, Any?>(
                "location" to hasLocationPermission(),
                "bluetoothScan" to hasBluetoothScanPermission(),
                "bluetoothConnect" to hasBluetoothConnectPermission(),
                "bluetoothAdvertise" to hasBluetoothAdvertisePermission(),
            ),
        )
        postResult(result, payload)
    }

    // -------------------------------------------------------------------------
    // 2. Wi-Fi SSID / BSSID Telemetry
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    private fun handleReadWifiContext(result: MethodChannel.Result) {
        val nowIso = utcNowIso()
        val locationGranted = hasLocationPermission()
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager

        if (cm == null && wm == null) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "ssid" to null,
                    "bssid" to null,
                    "connected" to false,
                    "permissionGranted" to locationGranted,
                    "errorCode" to "WIFI_UNAVAILABLE",
                    "errorMessage" to "Wi-Fi system service is unavailable",
                    "observedAtIso" to nowIso,
                ),
            )
            return
        }

        var connectedToWifi = false
        var wifiInfo: WifiInfo? = null

        try {
            if (cm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val activeNetwork = cm.activeNetwork
                val caps = activeNetwork?.let { cm.getNetworkCapabilities(it) }
                if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    connectedToWifi = true
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        wifiInfo = caps.transportInfo as? WifiInfo
                    }
                }
            }
        } catch (_: SecurityException) {
            // Fall through gracefully with permissionGranted flag
        }

        if (wifiInfo == null && wm != null) {
            try {
                @Suppress("DEPRECATION")
                val fallbackInfo = wm.connectionInfo
                if (fallbackInfo != null && fallbackInfo.networkId != -1) {
                    connectedToWifi = true
                    wifiInfo = fallbackInfo
                }
            } catch (_: SecurityException) {
                // Ignore if ACCESS_WIFI_STATE or location restricted
            }
        }

        val rawSsid = runCatching { wifiInfo?.ssid }.getOrNull()
        val cleanedSsid = sanitizeSsid(rawSsid)
        val rawBssid = runCatching { wifiInfo?.bssid }.getOrNull()
        val cleanedBssid = if (rawBssid.isNullOrBlank() || rawBssid == "02:00:00:00:00:00") {
            null
        } else {
            rawBssid
        }

        val errorCode: String? = when {
            cleanedSsid != null -> null
            !locationGranted -> "PERMISSION_DENIED"
            !connectedToWifi -> "WIFI_DISCONNECTED"
            else -> "SSID_UNAVAILABLE"
        }

        postResult(
            result,
            hashMapOf<String, Any?>(
                "ok" to (cleanedSsid != null),
                "ssid" to cleanedSsid,
                "bssid" to cleanedBssid,
                "connected" to connectedToWifi,
                "permissionGranted" to locationGranted,
                "errorCode" to errorCode,
                "errorMessage" to when (errorCode) {
                    "PERMISSION_DENIED" -> "Location permission is required to read Wi-Fi SSID on Android"
                    "WIFI_DISCONNECTED" -> "Device is not connected to a Wi-Fi network"
                    "SSID_UNAVAILABLE" -> "Wi-Fi SSID unavailable (<unknown ssid>)"
                    else -> null
                },
                "observedAtIso" to nowIso,
            ),
        )
    }

    private fun sanitizeSsid(raw: String?): String? {
        if (raw == null) return null
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val unquoted = if (trimmed.length >= 2 && trimmed.startsWith("\"") && trimmed.endsWith("\"")) {
            trimmed.substring(1, trimmed.length - 1).trim()
        } else {
            trimmed
        }
        if (unquoted.isEmpty() ||
            unquoted.equals("<unknown ssid>", ignoreCase = true) ||
            unquoted.equals("0x", ignoreCase = true)
        ) {
            return null
        }
        return unquoted
    }

    // -------------------------------------------------------------------------
    // 3. GPS / Network Location Fix
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    private fun handleReadGpsLocation(call: MethodCall, result: MethodChannel.Result) {
        val nowIso = utcNowIso()
        if (!hasLocationPermission()) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "PERMISSION_DENIED",
                    "errorMessage" to "Location permission is not granted",
                    "observedAtIso" to nowIso,
                ),
            )
            return
        }

        val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (lm == null) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "GPS_UNAVAILABLE",
                    "errorMessage" to "LocationManager is unavailable",
                    "observedAtIso" to nowIso,
                ),
            )
            return
        }

        val requestFresh = call.argument<Boolean>("requestFresh") == true
        val bestLastKnown = findBestLastKnownLocation(lm)

        val ageMs = bestLastKnown?.let { System.currentTimeMillis() - it.time } ?: Long.MAX_VALUE
        val isRecentEnough = bestLastKnown != null && ageMs in 0..60_000L

        if (!requestFresh || isRecentEnough) {
            if (bestLastKnown != null) {
                postResult(result, locationToMap(bestLastKnown))
                return
            }
            if (!requestFresh) {
                postResult(
                    result,
                    hashMapOf<String, Any?>(
                        "ok" to false,
                        "errorCode" to "LOCATION_UNAVAILABLE",
                        "errorMessage" to "No last-known GPS or network location fix available",
                        "observedAtIso" to nowIso,
                    ),
                )
                return
            }
        }

        // Request a bounded fresh fix on API 30+ (falls back to bestLastKnown after 2.5s)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val provider = pickFreshLocationProvider(lm)
            if (provider != null) {
                val responded = AtomicBoolean(false)
                val cancelSignal = CancellationSignal()
                val timeoutRunnable = Runnable {
                    if (responded.compareAndSet(false, true)) {
                        runCatching { cancelSignal.cancel() }
                        if (bestLastKnown != null) {
                            postResult(result, locationToMap(bestLastKnown))
                        } else {
                            postResult(
                                result,
                                hashMapOf<String, Any?>(
                                    "ok" to false,
                                    "errorCode" to "LOCATION_TIMEOUT",
                                    "errorMessage" to "Timed out waiting for fresh location fix",
                                    "observedAtIso" to utcNowIso(),
                                ),
                            )
                        }
                    }
                }
                mainHandler.postDelayed(timeoutRunnable, 2500L)
                try {
                    lm.getCurrentLocation(provider, cancelSignal, ioExecutor) { freshLoc ->
                        if (responded.compareAndSet(false, true)) {
                            mainHandler.removeCallbacks(timeoutRunnable)
                            val chosen = freshLoc ?: bestLastKnown
                            if (chosen != null) {
                                postResult(result, locationToMap(chosen))
                            } else {
                                postResult(
                                    result,
                                    hashMapOf<String, Any?>(
                                        "ok" to false,
                                        "errorCode" to "LOCATION_UNAVAILABLE",
                                        "errorMessage" to "Unable to obtain fresh GPS fix",
                                        "observedAtIso" to utcNowIso(),
                                    ),
                                )
                            }
                        }
                    }
                    return
                } catch (se: SecurityException) {
                    mainHandler.removeCallbacks(timeoutRunnable)
                    if (responded.compareAndSet(false, true)) {
                        postResult(
                            result,
                            errorMap("PERMISSION_DENIED", se.message ?: "Location permission denied"),
                        )
                    }
                    return
                }
            }
        }

        if (bestLastKnown != null) {
            postResult(result, locationToMap(bestLastKnown))
        } else {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "LOCATION_UNAVAILABLE",
                    "errorMessage" to "No GPS or network location fix available",
                    "observedAtIso" to nowIso,
                ),
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun findBestLastKnownLocation(lm: LocationManager): Location? {
        val candidates = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            candidates.add(LocationManager.FUSED_PROVIDER)
        }
        candidates.add(LocationManager.GPS_PROVIDER)
        candidates.add(LocationManager.NETWORK_PROVIDER)
        candidates.add(LocationManager.PASSIVE_PROVIDER)

        var best: Location? = null
        for (provider in candidates) {
            val loc = runCatching { lm.getLastKnownLocation(provider) }.getOrNull() ?: continue
            if (best == null) {
                best = loc
            } else {
                val timeDelta = loc.time - best.time
                val isSignificantlyNewer = timeDelta > 120_000L
                val isSignificantlyOlder = timeDelta < -120_000L
                val isMoreAccurate = loc.hasAccuracy() &&
                    (!best.hasAccuracy() || loc.accuracy < best.accuracy)
                if (isSignificantlyNewer || (!isSignificantlyOlder && isMoreAccurate)) {
                    best = loc
                }
            }
        }
        return best
    }

    private fun pickFreshLocationProvider(lm: LocationManager): String? {
        val ordered = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ordered.add(LocationManager.FUSED_PROVIDER)
        }
        ordered.add(LocationManager.GPS_PROVIDER)
        ordered.add(LocationManager.NETWORK_PROVIDER)
        for (provider in ordered) {
            val enabled = runCatching { lm.isProviderEnabled(provider) }.getOrDefault(false)
            if (enabled) return provider
        }
        return null
    }

    private fun locationToMap(loc: Location): HashMap<String, Any?> {
        val observedMillis = if (loc.time > 0L) loc.time else System.currentTimeMillis()
        return hashMapOf(
            "ok" to true,
            "latitude" to loc.latitude,
            "longitude" to loc.longitude,
            "accuracyMeters" to (if (loc.hasAccuracy()) loc.accuracy.toDouble() else 50.0),
            "provider" to (loc.provider ?: "unknown"),
            "observedAtIso" to formatUtcIso(observedMillis),
        )
    }

    // -------------------------------------------------------------------------
    // 4. BLE GATT Mesh (Advertising, GATT Server, Scanning, Client Frame TX)
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    private fun handleBleStartAdvertising(call: MethodCall, result: MethodChannel.Result) {
        if (!hasBluetoothAdvertisePermission() || !hasBluetoothConnectPermission()) {
            postResult(
                result,
                errorMap(
                    "PERMISSION_DENIED",
                    "BLUETOOTH_ADVERTISE and BLUETOOTH_CONNECT permissions are required",
                ),
            )
            return
        }

        val btManager = getBluetoothManagerSafe()
        val adapter = btManager?.adapter
        if (adapter == null || !adapter.isEnabled) {
            postResult(
                result,
                errorMap("BLUETOOTH_DISABLED", "Bluetooth adapter is unavailable or disabled"),
            )
            return
        }

        val advertiser = adapter.bluetoothLeAdvertiser
        if (advertiser == null) {
            postResult(
                result,
                errorMap("BLE_ADVERTISE_UNSUPPORTED", "BLE peripheral advertising is not supported on this device"),
            )
            return
        }

        val serviceUuid = parseUuidOrDefault(
            call.argument<String>("serviceUuid"),
            DEFAULT_GATT_SERVICE_UUID,
        )
        val deltaUuid = parseUuidOrDefault(
            call.argument<String>("deltaCharacteristicUuid"),
            DEFAULT_GATT_DELTA_CHAR_UUID,
        )
        val upgradeUuid = parseUuidOrDefault(
            call.argument<String>("upgradeCharacteristicUuid"),
            DEFAULT_GATT_UPGRADE_CHAR_UUID,
        )
        val beaconBytes = call.argument<ByteArray>("beaconBytes") ?: ByteArray(0)
        val wifiUpgradeJson = call.argument<String>("wifiUpgradeJson")
        wifiUpgradePayloadBytes = wifiUpgradeJson?.toByteArray(Charsets.UTF_8) ?: ByteArray(0)

        stopBleAdvertisingInternal()

        val gattServer = startGattServerInternal(btManager, serviceUuid, deltaUuid, upgradeUuid)

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .build()

        val parcelUuid = ParcelUuid(serviceUuid)
        // Put 128-bit Service UUID in primary advertise packet, and compact beacon in scan response
        // so legacy 31-byte BLE 4.2 advertising limits are strictly respected.
        val advertiseData = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addServiceUuid(parcelUuid)
            .build()

        val scanResponseBuilder = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
        if (beaconBytes.isNotEmpty() && beaconBytes.size <= 24) {
            scanResponseBuilder.addServiceData(parcelUuid, beaconBytes)
        }
        val scanResponse = scanResponseBuilder.build()

        val responded = AtomicBoolean(false)
        val callback = object : AdvertiseCallback() {
            override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                if (responded.compareAndSet(false, true)) {
                    postResult(
                        result,
                        hashMapOf<String, Any?>(
                            "ok" to true,
                            "advertising" to true,
                            "gattServerRunning" to (gattServer != null),
                            "serviceUuid" to serviceUuid.toString(),
                        ),
                    )
                }
            }

            override fun onStartFailure(errorCode: Int) {
                if (responded.compareAndSet(false, true)) {
                    postResult(
                        result,
                        errorMap(
                            "BLE_ADVERTISE_FAILED",
                            "BLE advertising failed with errorCode=$errorCode",
                        ),
                    )
                }
            }
        }

        activeAdvertiser = advertiser
        activeAdvertiseCallback = callback
        advertiser.startAdvertising(settings, advertiseData, scanResponse, callback)
    }

    @SuppressLint("MissingPermission")
    private fun startGattServerInternal(
        btManager: BluetoothManager,
        serviceUuid: UUID,
        deltaUuid: UUID,
        upgradeUuid: UUID,
    ): BluetoothGattServer? {
        if (!hasBluetoothConnectPermission()) return null

        val serverCallback = object : BluetoothGattServerCallback() {
            override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
                val peerId = device.address ?: return
                if (newState == BluetoothProfile.STATE_CONNECTED) {
                    connectedServerDevices[peerId] = device
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    connectedServerDevices.remove(peerId)
                }
                emitBleEvent(
                    hashMapOf<String, Any?>(
                        "type" to "connectionState",
                        "peerId" to peerId,
                        "connected" to (newState == BluetoothProfile.STATE_CONNECTED),
                        "role" to "peripheral",
                        "timestampIso" to utcNowIso(),
                    ),
                )
            }

            override fun onCharacteristicReadRequest(
                device: BluetoothDevice,
                requestId: Int,
                offset: Int,
                characteristic: BluetoothGattCharacteristic,
            ) {
                val payload = if (characteristic.uuid == upgradeUuid) {
                    wifiUpgradePayloadBytes
                } else {
                    ByteArray(0)
                }
                val slice = if (offset >= payload.size) {
                    ByteArray(0)
                } else {
                    payload.copyOfRange(offset, payload.size)
                }
                runCatching {
                    activeGattServer?.sendResponse(
                        device,
                        requestId,
                        BluetoothGatt.GATT_SUCCESS,
                        offset,
                        slice,
                    )
                }
            }

            override fun onCharacteristicWriteRequest(
                device: BluetoothDevice,
                requestId: Int,
                characteristic: BluetoothGattCharacteristic,
                preparedWrite: Boolean,
                responseNeeded: Boolean,
                offset: Int,
                value: ByteArray?,
            ) {
                val peerId = device.address ?: "unknown-peer"
                connectedServerDevices[peerId] = device
                if (value != null && value.isNotEmpty() && characteristic.uuid == deltaUuid) {
                    emitBleEvent(
                        hashMapOf<String, Any?>(
                            "type" to "frame",
                            "peerId" to peerId,
                            "frameBytes" to value.copyOf(),
                            "direction" to "incoming",
                            "timestampIso" to utcNowIso(),
                        ),
                    )
                }
                if (responseNeeded) {
                    runCatching {
                        activeGattServer?.sendResponse(
                            device,
                            requestId,
                            BluetoothGatt.GATT_SUCCESS,
                            offset,
                            value,
                        )
                    }
                }
            }

            override fun onDescriptorWriteRequest(
                device: BluetoothDevice,
                requestId: Int,
                descriptor: BluetoothGattDescriptor,
                preparedWrite: Boolean,
                responseNeeded: Boolean,
                offset: Int,
                value: ByteArray?,
            ) {
                if (responseNeeded) {
                    runCatching {
                        activeGattServer?.sendResponse(
                            device,
                            requestId,
                            BluetoothGatt.GATT_SUCCESS,
                            offset,
                            value,
                        )
                    }
                }
            }
        }

        val server = runCatching { btManager.openGattServer(context, serverCallback) }.getOrNull()
            ?: return null

        val service = BluetoothGattService(serviceUuid, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        val deltaChar = BluetoothGattCharacteristic(
            deltaUuid,
            BluetoothGattCharacteristic.PROPERTY_READ or
                BluetoothGattCharacteristic.PROPERTY_WRITE or
                BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE or
                BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ or
                BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        val cccd = BluetoothGattDescriptor(
            CCCD_UUID,
            BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE,
        )
        deltaChar.addDescriptor(cccd)

        val upgradeChar = BluetoothGattCharacteristic(
            upgradeUuid,
            BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_READ,
        )

        service.addCharacteristic(deltaChar)
        service.addCharacteristic(upgradeChar)
        runCatching { server.addService(service) }

        activeGattServer = server
        deltaServerCharacteristic = deltaChar
        upgradeServerCharacteristic = upgradeChar
        return server
    }

    private fun handleBleStopAdvertising(result: MethodChannel.Result) {
        stopBleAdvertisingInternal()
        postResult(result, hashMapOf<String, Any?>("ok" to true, "advertising" to false))
    }

    @SuppressLint("MissingPermission")
    private fun stopBleAdvertisingInternal() {
        val cb = activeAdvertiseCallback
        val adv = activeAdvertiser
        activeAdvertiseCallback = null
        activeAdvertiser = null
        if (cb != null && adv != null && hasBluetoothAdvertisePermission()) {
            runCatching { adv.stopAdvertising(cb) }
        }
        val srv = activeGattServer
        activeGattServer = null
        deltaServerCharacteristic = null
        upgradeServerCharacteristic = null
        connectedServerDevices.clear()
        if (srv != null && hasBluetoothConnectPermission()) {
            runCatching { srv.close() }
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleBleStartScan(call: MethodCall, result: MethodChannel.Result) {
        if (!hasBluetoothScanPermission()) {
            postResult(
                result,
                errorMap("PERMISSION_DENIED", "BLUETOOTH_SCAN (or location on API <= 30) permission is required"),
            )
            return
        }

        val adapter = getBluetoothAdapterSafe()
        if (adapter == null || !adapter.isEnabled) {
            postResult(
                result,
                errorMap("BLUETOOTH_DISABLED", "Bluetooth adapter is unavailable or disabled"),
            )
            return
        }

        val scanner = adapter.bluetoothLeScanner
        if (scanner == null) {
            postResult(
                result,
                errorMap("BLE_SCAN_UNSUPPORTED", "BluetoothLeScanner is unavailable"),
            )
            return
        }

        val serviceUuid = parseUuidOrDefault(
            call.argument<String>("serviceUuid"),
            DEFAULT_GATT_SERVICE_UUID,
        )
        activeScanServiceUuid = serviceUuid

        stopBleScanInternal()

        val filter = ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(serviceUuid))
            .build()
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()

        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, scanResult: ScanResult) {
                emitScanResult(scanResult)
            }

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                for (item in results) {
                    emitScanResult(item)
                }
            }

            override fun onScanFailed(errorCode: Int) {
                emitBleEvent(
                    hashMapOf<String, Any?>(
                        "type" to "scanError",
                        "errorCode" to "BLE_SCAN_FAILED_$errorCode",
                        "timestampIso" to utcNowIso(),
                    ),
                )
            }
        }

        activeScanner = scanner
        activeScanCallback = callback
        scanner.startScan(listOf(filter), settings, callback)
        postResult(
            result,
            hashMapOf<String, Any?>(
                "ok" to true,
                "scanning" to true,
                "serviceUuid" to serviceUuid.toString(),
            ),
        )
    }

    @SuppressLint("MissingPermission")
    private fun emitScanResult(scanResult: ScanResult) {
        val device = scanResult.device ?: return
        val peerId = device.address ?: return
        val record = scanResult.scanRecord
        val beaconBytes = record?.getServiceData(ParcelUuid(activeScanServiceUuid))
        val deviceName = record?.deviceName ?: if (hasBluetoothConnectPermission()) {
            runCatching { device.name }.getOrNull()
        } else {
            null
        }
        emitBleEvent(
            hashMapOf<String, Any?>(
                "type" to "beacon",
                "peerId" to peerId,
                "displayName" to deviceName,
                "rssi" to scanResult.rssi,
                "serviceUuid" to activeScanServiceUuid.toString(),
                "beaconBytes" to (beaconBytes ?: ByteArray(0)),
                "timestampIso" to utcNowIso(),
            ),
        )
    }

    private fun handleBleStopScan(result: MethodChannel.Result) {
        stopBleScanInternal()
        postResult(result, hashMapOf<String, Any?>("ok" to true, "scanning" to false))
    }

    @SuppressLint("MissingPermission")
    private fun stopBleScanInternal() {
        val cb = activeScanCallback
        val scanner = activeScanner
        activeScanCallback = null
        activeScanner = null
        if (cb != null && scanner != null && hasBluetoothScanPermission()) {
            runCatching { scanner.stopScan(cb) }
        }
    }

    @SuppressLint("MissingPermission")
    private fun handleBleSendFrame(call: MethodCall, result: MethodChannel.Result) {
        if (!hasBluetoothConnectPermission()) {
            postResult(
                result,
                errorMap("PERMISSION_DENIED", "BLUETOOTH_CONNECT permission is required to send BLE frames"),
            )
            return
        }

        val peerId = call.argument<String>("peerId")?.trim().orEmpty()
        val frameBytes = call.argument<ByteArray>("frameBytes")
        if (peerId.isEmpty() || frameBytes == null || frameBytes.isEmpty()) {
            postResult(
                result,
                errorMap("INVALID_ARGUMENT", "peerId and non-empty frameBytes are required"),
            )
            return
        }

        val serviceUuid = parseUuidOrDefault(
            call.argument<String>("serviceUuid"),
            DEFAULT_GATT_SERVICE_UUID,
        )
        val deltaUuid = parseUuidOrDefault(
            call.argument<String>("characteristicUuid"),
            DEFAULT_GATT_DELTA_CHAR_UUID,
        )

        // Fast path 1: peer is connected to our local GATT Server -> notify characteristic
        val server = activeGattServer
        val serverChar = deltaServerCharacteristic
        val serverDevice = connectedServerDevices[peerId]
        if (server != null && serverChar != null && serverDevice != null) {
            val notified = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    server.notifyCharacteristicChanged(serverDevice, serverChar, false, frameBytes) ==
                        BluetoothStatusCodesCompat.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    serverChar.value = frameBytes
                    @Suppress("DEPRECATION")
                    server.notifyCharacteristicChanged(serverDevice, serverChar, false)
                }
            } catch (t: Throwable) {
                postResult(result, errorMap("BLE_NOTIFY_FAILED", t.message ?: "Notify failed"))
                return
            }
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to notified,
                    "peerId" to peerId,
                    "bytesSent" to if (notified) frameBytes.size else 0,
                    "path" to "gatt_server_notify",
                    if (!notified) "errorCode" to "BLE_NOTIFY_FAILED" else "errorCode" to null,
                ),
            )
            return
        }

        // Path 2: GATT Client write to remote peer
        val adapter = getBluetoothAdapterSafe()
        if (adapter == null || !adapter.isEnabled) {
            postResult(
                result,
                errorMap("BLUETOOTH_DISABLED", "Bluetooth adapter is unavailable or disabled"),
            )
            return
        }

        if (!BluetoothAdapter.checkBluetoothAddress(peerId)) {
            postResult(
                result,
                errorMap("INVALID_PEER_ADDRESS", "Peer address '$peerId' is not a valid Bluetooth MAC address"),
            )
            return
        }

        val existingGatt = activeClientGatts[peerId]
        if (existingGatt != null) {
            val char = existingGatt.getService(serviceUuid)?.getCharacteristic(deltaUuid)
            if (char != null) {
                val ok = writeGattCharacteristicCompat(existingGatt, char, frameBytes)
                postResult(
                    result,
                    hashMapOf<String, Any?>(
                        "ok" to ok,
                        "peerId" to peerId,
                        "bytesSent" to if (ok) frameBytes.size else 0,
                        "path" to "gatt_client_reuse",
                        "errorCode" to if (ok) null else "BLE_WRITE_FAILED",
                    ),
                )
                return
            }
        }

        val remoteDevice = adapter.getRemoteDevice(peerId)
        val responded = AtomicBoolean(false)
        val timeoutRunnable = Runnable {
            if (responded.compareAndSet(false, true)) {
                postResult(
                    result,
                    errorMap("BLE_CONNECT_TIMEOUT", "Timed out connecting GATT client to $peerId"),
                )
            }
        }
        mainHandler.postDelayed(timeoutRunnable, 6000L)

        val gattCallback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                    activeClientGatts[peerId] = gatt
                    runCatching { gatt.discoverServices() }
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    activeClientGatts.remove(peerId)
                    runCatching { gatt.close() }
                    if (responded.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        postResult(
                            result,
                            errorMap("BLE_DISCONNECTED", "Peer $peerId disconnected (status=$status)"),
                        )
                    }
                }
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    if (responded.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        postResult(result, errorMap("BLE_DISCOVERY_FAILED", "GATT discovery failed status=$status"))
                    }
                    return
                }
                val char = gatt.getService(serviceUuid)?.getCharacteristic(deltaUuid)
                if (char == null) {
                    if (responded.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        postResult(result, errorMap("BLE_CHAR_NOT_FOUND", "Delta characteristic not found on $peerId"))
                    }
                    return
                }
                // Subscribe to notifications for bidirectional replies
                runCatching {
                    gatt.setCharacteristicNotification(char, true)
                    val cccd = char.getDescriptor(CCCD_UUID)
                    if (cccd != null) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                        } else {
                            @Suppress("DEPRECATION")
                            cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                            @Suppress("DEPRECATION")
                            gatt.writeDescriptor(cccd)
                        }
                    }
                }
                val wrote = writeGattCharacteristicCompat(gatt, char, frameBytes)
                if (responded.compareAndSet(false, true)) {
                    mainHandler.removeCallbacks(timeoutRunnable)
                    postResult(
                        result,
                        hashMapOf<String, Any?>(
                            "ok" to wrote,
                            "peerId" to peerId,
                            "bytesSent" to if (wrote) frameBytes.size else 0,
                            "path" to "gatt_client_connect",
                            "errorCode" to if (wrote) null else "BLE_WRITE_FAILED",
                        ),
                    )
                }
            }

            @Suppress("DEPRECATION")
            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
            ) {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    val data = characteristic.value ?: return
                    if (data.isNotEmpty()) {
                        emitBleEvent(
                            hashMapOf<String, Any?>(
                                "type" to "frame",
                                "peerId" to peerId,
                                "frameBytes" to data.copyOf(),
                                "direction" to "incoming",
                                "timestampIso" to utcNowIso(),
                            ),
                        )
                    }
                }
            }

            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                value: ByteArray,
            ) {
                if (value.isNotEmpty()) {
                    emitBleEvent(
                        hashMapOf<String, Any?>(
                            "type" to "frame",
                            "peerId" to peerId,
                            "frameBytes" to value.copyOf(),
                            "direction" to "incoming",
                            "timestampIso" to utcNowIso(),
                        ),
                    )
                }
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            remoteDevice.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
        } else {
            remoteDevice.connectGatt(context, false, gattCallback)
        }
    }

    @SuppressLint("MissingPermission")
    private fun writeGattCharacteristicCompat(
        gatt: BluetoothGatt,
        characteristic: BluetoothGattCharacteristic,
        payload: ByteArray,
    ): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                gatt.writeCharacteristic(
                    characteristic,
                    payload,
                    BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT,
                ) == BluetoothStatusCodesCompat.SUCCESS
            } else {
                @Suppress("DEPRECATION")
                characteristic.value = payload
                @Suppress("DEPRECATION")
                characteristic.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                @Suppress("DEPRECATION")
                gatt.writeCharacteristic(characteristic)
            }
        } catch (_: Throwable) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun closeAllClientGatts() {
        if (!hasBluetoothConnectPermission()) {
            activeClientGatts.clear()
            return
        }
        for ((_, gatt) in activeClientGatts) {
            runCatching { gatt.disconnect() }
            runCatching { gatt.close() }
        }
        activeClientGatts.clear()
    }

    // -------------------------------------------------------------------------
    // 5. Bonded Bluetooth Printers & Classic SPP ESC/POS / ZPL Printing
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    private fun handleListBondedPrinters(result: MethodChannel.Result) {
        if (!hasBluetoothConnectPermission()) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "PERMISSION_DENIED",
                    "errorMessage" to "BLUETOOTH_CONNECT permission is required to list paired Bluetooth printers",
                    "printers" to emptyList<Map<String, Any?>>(),
                ),
            )
            return
        }

        val adapter = getBluetoothAdapterSafe()
        if (adapter == null) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "BLUETOOTH_UNAVAILABLE",
                    "errorMessage" to "Bluetooth adapter is unavailable on this device",
                    "printers" to emptyList<Map<String, Any?>>(),
                ),
            )
            return
        }

        if (!adapter.isEnabled) {
            postResult(
                result,
                hashMapOf<String, Any?>(
                    "ok" to false,
                    "errorCode" to "BLUETOOTH_DISABLED",
                    "errorMessage" to "Bluetooth is turned off",
                    "printers" to emptyList<Map<String, Any?>>(),
                ),
            )
            return
        }

        val bonded = runCatching { adapter.bondedDevices }.getOrNull().orEmpty()
        val printers = bonded.map { device ->
            val deviceType = when (runCatching { device.type }.getOrDefault(BluetoothDevice.DEVICE_TYPE_UNKNOWN)) {
                BluetoothDevice.DEVICE_TYPE_CLASSIC -> "classic"
                BluetoothDevice.DEVICE_TYPE_LE -> "le"
                BluetoothDevice.DEVICE_TYPE_DUAL -> "dual"
                else -> "unknown"
            }
            hashMapOf<String, Any?>(
                "name" to (runCatching { device.name }.getOrNull()?.takeIf { it.isNotBlank() } ?: device.address),
                "address" to device.address,
                "type" to deviceType,
            )
        }.sortedBy { (it["name"] as? String)?.lowercase(Locale.ROOT) ?: "" }

        postResult(
            result,
            hashMapOf<String, Any?>(
                "ok" to true,
                "printers" to printers,
            ),
        )
    }

    @SuppressLint("MissingPermission")
    private fun handlePrintRawBytes(call: MethodCall, result: MethodChannel.Result) {
        if (!hasBluetoothConnectPermission()) {
            postResult(
                result,
                errorMap("PERMISSION_DENIED", "BLUETOOTH_CONNECT permission is required to print via Bluetooth"),
            )
            return
        }

        val address = call.argument<String>("address")?.trim().orEmpty()
        val bytes = call.argument<ByteArray>("bytes")
        if (address.isEmpty() || !BluetoothAdapter.checkBluetoothAddress(address)) {
            postResult(
                result,
                errorMap("INVALID_PRINTER_ADDRESS", "Valid Bluetooth MAC address is required"),
            )
            return
        }
        if (bytes == null || bytes.isEmpty()) {
            postResult(
                result,
                errorMap("EMPTY_PRINT_PAYLOAD", "Print payload bytes must be non-empty"),
            )
            return
        }

        val adapter = getBluetoothAdapterSafe()
        if (adapter == null || !adapter.isEnabled) {
            postResult(
                result,
                errorMap("BLUETOOTH_DISABLED", "Bluetooth adapter is unavailable or disabled"),
            )
            return
        }

        // Stream ESC/POS or ZPL bytes over RFCOMM SPP on dedicated IO thread — never block UI thread.
        ioExecutor.execute {
            var socket: BluetoothSocket? = null
            try {
                if (hasBluetoothScanPermission()) {
                    runCatching {
                        if (adapter.isDiscovering) {
                            adapter.cancelDiscovery()
                        }
                    }
                }
                val device = adapter.getRemoteDevice(address)
                socket = device.createRfcommSocketToServiceRecord(SPP_PRINTER_UUID)
                socket.connect()
                val out = socket.outputStream
                out.write(bytes)
                out.flush()
                postResult(
                    result,
                    hashMapOf<String, Any?>(
                        "ok" to true,
                        "address" to address,
                        "bytesWritten" to bytes.size,
                    ),
                )
            } catch (se: SecurityException) {
                postResult(
                    result,
                    errorMap("PERMISSION_DENIED", se.message ?: "Bluetooth permission denied while printing"),
                )
            } catch (io: IOException) {
                postResult(
                    result,
                    errorMap("PRINTER_IO_ERROR", io.message ?: "Failed to connect or write to Bluetooth printer"),
                )
            } catch (t: Throwable) {
                postResult(
                    result,
                    errorMap("PRINTER_ERROR", t.message ?: t.javaClass.simpleName),
                )
            } finally {
                runCatching { socket?.close() }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    private fun getBluetoothManagerSafe(): BluetoothManager? =
        runCatching { context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager }.getOrNull()

    private fun getBluetoothAdapterSafe(): BluetoothAdapter? =
        runCatching { getBluetoothManagerSafe()?.adapter }.getOrNull()

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private fun hasLocationPermission(): Boolean =
        hasPermission(Manifest.permission.ACCESS_FINE_LOCATION) ||
            hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)

    private fun hasBluetoothScanPermission(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            hasPermission(Manifest.permission.BLUETOOTH_SCAN)
        } else {
            hasLocationPermission()
        }

    private fun hasBluetoothConnectPermission(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            hasPermission(Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            true
        }

    private fun hasBluetoothAdvertisePermission(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            hasPermission(Manifest.permission.BLUETOOTH_ADVERTISE)
        } else {
            true
        }

    private fun parseUuidOrDefault(raw: String?, fallback: UUID): UUID {
        if (raw.isNullOrBlank()) return fallback
        return runCatching { UUID.fromString(raw.trim()) }.getOrDefault(fallback)
    }

    private fun postResult(result: MethodChannel.Result, payload: Any?) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            result.success(payload)
        } else {
            mainHandler.post { result.success(payload) }
        }
    }

    private fun emitBleEvent(event: Map<String, Any?>) {
        val sink = bleEventSink ?: return
        if (Looper.myLooper() == Looper.getMainLooper()) {
            runCatching { sink.success(event) }
        } else {
            mainHandler.post {
                runCatching { bleEventSink?.success(event) }
            }
        }
    }

    private fun errorMap(code: String, message: String): HashMap<String, Any?> =
        hashMapOf(
            "ok" to false,
            "errorCode" to code,
            "errorMessage" to message,
        )

    private fun utcNowIso(): String = formatUtcIso(System.currentTimeMillis())

    private fun formatUtcIso(epochMs: Long): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date(epochMs))
    }

    private object BluetoothStatusCodesCompat {
        const val SUCCESS = 0
    }
}
