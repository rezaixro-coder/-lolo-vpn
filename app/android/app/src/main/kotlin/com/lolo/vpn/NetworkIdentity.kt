package com.lolo.vpn

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import java.net.Inet6Address

/**
 * Names the network as Android describes it, for what the core remembers
 * per network (the protocol that did best, the WARP check, the Guardian
 * route): apps may not read the route table, and a mobile network's
 * addresses change with each connection. Mobile data is named by its
 * operator (MCC and MNC, readable without a permission); a Wi-Fi or an
 * Ethernet by its gateway, DNS servers, search domains, and IPv6 prefix.
 * Nothing here identifies the device. "" when Android says too little.
 */
fun networkIdentity(context: Context, network: Network): String = try {
    val connectivity = context.getSystemService(ConnectivityManager::class.java)
    val caps = connectivity.getNetworkCapabilities(network)
    val link = connectivity.getLinkProperties(network)
    val gateways = link?.routes
        ?.filter { it.isDefaultRoute }
        ?.mapNotNull { it.gateway?.hostAddress }
        ?.filter { it != "0.0.0.0" && it != "::" }
        ?.sorted()?.joinToString(",") ?: ""
    val dns = link?.dnsServers?.mapNotNull { it.hostAddress }?.sorted()?.joinToString(",") ?: ""
    val prefix = link?.linkAddresses
        ?.map { it.address }
        ?.filterIsInstance<Inet6Address>()
        ?.firstOrNull { !it.isLinkLocalAddress && !it.isLoopbackAddress && !it.isSiteLocalAddress }
        ?.address?.take(8)?.joinToString("") { "%02x".format(it) } ?: ""
    val local = "gw=$gateways dns=$dns domains=${link?.domains ?: ""} v6=$prefix"
    when {
        caps == null -> ""
        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> {
            val operator = mobileOperator(context)
            if (operator.isNotEmpty()) "mobile $operator" else "mobile $local"
        }
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi $local"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet $local"
        else -> "other $local"
    }
} catch (e: Exception) {
    ""
}

/** The mobile data operator's MCC and MNC, of the SIM that carries data. */
private fun mobileOperator(context: Context): String = try {
    var telephony = context.getSystemService(TelephonyManager::class.java)
    val data = SubscriptionManager.getDefaultDataSubscriptionId()
    if (data != SubscriptionManager.INVALID_SUBSCRIPTION_ID && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        telephony = telephony?.createForSubscriptionId(data)
    }
    telephony?.networkOperator ?: ""
} catch (e: Exception) {
    ""
}
