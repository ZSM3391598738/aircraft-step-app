package com.jc.aircraft_step_app

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 原生桥：WiFi 状态读取与网络绑定
 *
 * 存在的意义只有一个 —— 安卓在连上「没有互联网」的热点后，
 * 会默认把流量切回移动数据，导致与 ESP32-C3 的 TCP 连接断掉。
 * 用 bindProcessToNetwork 把本进程钉死在 WiFi 上，才能稳定通信。
 */
class MainActivity : FlutterActivity() {

    private val channelName = "jc/wifi"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getWifiInfo" -> result.success(getWifiInfo())
                    "bindToWifi" -> result.success(bindToWifi())
                    "unbindNetwork" -> result.success(unbindNetwork())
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
