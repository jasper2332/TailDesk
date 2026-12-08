package com.carriez.flutter_hbb

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import java.net.Inet4Address

internal object TailnetNetwork {
    private const val TAILSCALE_PACKAGE = "com.tailscale.ipn"

    fun open(context: Context): Boolean {
        val intent = context.packageManager.getLaunchIntentForPackage(TAILSCALE_PACKAGE)
            ?: return false
        return try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    @Suppress("DEPRECATION")
    fun ipv4(context: Context): String {
        try {
            context.packageManager.getApplicationInfo(TAILSCALE_PACKAGE, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            return ""
        }
        val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return ""
        val networks = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            listOfNotNull(connectivity.activeNetwork)
        } else {
            connectivity.allNetworks.toList()
        }
        for (network in networks) {
            val capabilities = connectivity.getNetworkCapabilities(network) ?: continue
            if (!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
            val properties = connectivity.getLinkProperties(network) ?: continue
            for (link in properties.linkAddresses) {
                val address = link.address as? Inet4Address ?: continue
                val bytes = address.address
                if ((bytes[0].toInt() and 0xff) == 100 &&
                    (bytes[1].toInt() and 0xff) in 64..127) {
                    return address.hostAddress.orEmpty()
                }
            }
        }
        return ""
    }
}
