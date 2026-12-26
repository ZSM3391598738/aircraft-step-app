package com.jc.aircraft_step_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 原生桥：WiFi 状态读取 / 网络绑定 / 蓝牙权限申请
 *
 * WiFi 部分存在的意义：安卓在连上「没有互联网」的热点后，
 * 会默认把流量切回移动数据，导致与 ESP32-C3 的 TCP 连接断掉。
 * 用 bindProcessToNetwork 把本进程钉死在 WiFi 上，才能稳定通信。
 *
 * 蓝牙部分：BLE 扫描需要运行时权限（Android 12+ 是「附近的设备」，
 * 11 及以下是定位权限）。放在这里而不是引入 permission_handler，
 * 是因为那个插件带 Windows 原生代码，会牵动已通过的电脑端构建。
 */
class MainActivity : FlutterActivity() {

    private val channelName = "jc/wifi"
    private val blePermRequestCode = 4201
    private var pendingBlePermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getWifiInfo" -> result.success(getWifiInfo())
                    "bindToWifi" -> result.success(bindToWifi())
                    "unbindNetwork" -> result.success(unbindNetwork())
                    "ensureBlePermissions" -> ensureBlePermissions(result)
                    "openAppSettings" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "openWifiSettings" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_WIFI_SETTINGS)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ── 蓝牙权限 ─────────────────────────────────────────────

    private fun requiredBlePermissions(): Array<String> {
        // Android 12+：附近设备权限（声明了 neverForLocation，不需要定位）
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return arrayOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT
            )
        }
        // Android 6-11：扫描结果需要定位权限才能拿到
        return arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun ensureBlePermissions(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.success(mapOf("granted" to true, "permanent" to false))
            return
        }
        val perms = requiredBlePermissions()
        val missing = perms.filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(mapOf("granted" to true, "permanent" to false))
            return
        }
        if (pendingBlePermResult != null) {
            // 上一次请求还没回调，不覆盖，让调用方稍后再试
            result.success(mapOf("granted" to false, "permanent" to false, "busy" to true))
            return
        }
        pendingBlePermResult = result
        requestPermissions(missing.toTypedArray(), blePermRequestCode)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != blePermRequestCode) return
        val r = pendingBlePermResult ?: return
        pendingBlePermResult = null

        var allGranted = grantResults.isNotEmpty()
        for (g in grantResults) {
            if (g != PackageManager.PERMISSION_GRANTED) {
                allGranted = false
                break
            }
        }

        // 判断是否被「永久拒绝」（不再弹窗）：未授权且系统不再允许展示说明
        var permanent = false
        if (!allGranted && permissions.isNotEmpty()) {
            permanent = permissions.all { p ->
                checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED &&
                    !shouldShowRequestPermissionRationale(p)
            }
        }
        r.success(mapOf("granted" to allGranted, "permanent" to permanent))
    }

    // ── WiFi ────────────────────────────────────────────────

    private fun getWifiInfo(): Map<String, Any> {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        val isWifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val hasInternet =
            caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true

        var ssid = ""
        if (isWifi) {
            try {
                val wm = applicationContext
                    .getSystemService(Context.WIFI_SERVICE) as WifiManager
                @Suppress("DEPRECATION")
                val raw = wm.connectionInfo.ssid
                if (raw != null && raw != "<unknown ssid>") {
                    ssid = raw.trim('"')
                }
            } catch (e: Exception) {
                ssid = ""
            }
        }
        return mapOf(
            "ssid" to ssid,
            "isWifi" to isWifi,
            "hasInternet" to hasInternet
        )
    }

    private fun bindToWifi(): Boolean {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                return cm.bindProcessToNetwork(network)
            }
        }
        return false
    }

    private fun unbindNetwork(): Boolean {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        return cm.bindProcessToNetwork(null)
    }
}
