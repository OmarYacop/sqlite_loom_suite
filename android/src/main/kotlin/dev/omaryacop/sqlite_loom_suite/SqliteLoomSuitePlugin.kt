package dev.omaryacop.sqlite_loom_suite

import android.content.ContentResolver
import android.content.Context
import android.content.pm.PackageManager
import android.content.pm.PermissionInfo
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Flutter bridge to the Android ContentProvider broker contract. */
class SqliteLoomSuitePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var resolver: ContentResolver
    private lateinit var applicationContext: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        resolver = binding.applicationContext.contentResolver
        applicationContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "dev.omaryacop/sqlite_loom_suite")
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "postInvalidation" -> result.success(null)
            "inspectAndroidBroker" -> inspectAndroidBroker(call, result)
            "brokerCall" -> brokerCall(call, result)
            else -> result.notImplemented()
        }
    }

    private fun inspectAndroidBroker(call: MethodCall, result: MethodChannel.Result) {
        val authority = call.argument<String>("authority")
        if (authority.isNullOrBlank()) {
            result.error("invalid_configuration", "Missing broker authority", null)
            return
        }
        val manager = applicationContext.packageManager
        val provider = manager.resolveContentProvider(authority, PackageManager.GET_META_DATA)
        if (provider == null) {
            result.success(mapOf("found" to false))
            return
        }
        val readPermission = provider.readPermission
        val writePermission = provider.writePermission
        val permission = readPermission?.takeIf { it == writePermission }
        val signatureProtected = if (permission == null) {
            false
        } else {
            try {
                val info = manager.getPermissionInfo(permission, 0)
                (info.protectionLevel and PermissionInfo.PROTECTION_MASK_BASE) ==
                    PermissionInfo.PROTECTION_SIGNATURE
            } catch (_: PackageManager.NameNotFoundException) {
                false
            }
        }
        result.success(
            mapOf(
                "found" to true,
                "exported" to provider.exported,
                "readPermission" to readPermission,
                "writePermission" to writePermission,
                "signatureProtected" to signatureProtected,
                "grantUriPermissions" to provider.grantUriPermissions,
                "packageName" to provider.packageName,
            ),
        )
    }

    private fun brokerCall(call: MethodCall, result: MethodChannel.Result) {
        val authority = call.argument<String>("authority")
        val method = call.argument<String>("method")
        val arguments = call.argument<Map<String, Any?>>("arguments")
        if (authority.isNullOrBlank() || method.isNullOrBlank() || arguments == null) {
            result.error("invalid_configuration", "Missing broker authority, method, or arguments", null)
            return
        }
        try {
            val response = resolver.call(
                Uri.Builder().scheme("content").authority(authority).build(),
                method,
                null,
                mapToBundle(arguments),
            )
            result.success(bundleToMap(response ?: Bundle.EMPTY))
        } catch (error: SecurityException) {
            result.error("unauthorized", "The host rejected the caller", null)
        } catch (error: IllegalArgumentException) {
            result.error("host_unavailable", "No suite host is registered for this authority", null)
        } catch (error: Exception) {
            result.error("host_unavailable", "The suite host could not complete the request", null)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    private fun mapToBundle(values: Map<String, Any?>): Bundle = Bundle().apply {
        for ((key, value) in values) putValue(key, value)
    }

    private fun Bundle.putValue(key: String, value: Any?) {
        when (value) {
            null -> putString(key, null)
            is String -> putString(key, value)
            is Int -> putInt(key, value)
            is Long -> putLong(key, value)
            is Double -> putDouble(key, value)
            is Boolean -> putBoolean(key, value)
            is Map<*, *> -> putBundle(key, mapToBundle(value.entries.associate { it.key.toString() to it.value }))
            is List<*> -> if (value.all { it is String }) {
                putStringArrayList(key, ArrayList(value.filterIsInstance<String>()))
            } else {
                putParcelableArrayList(
                    key,
                    ArrayList(value.mapIndexed { index, item ->
                        Bundle().apply { putValue(index.toString(), item) }
                    }),
                )
            }
            else -> throw IllegalArgumentException("Unsupported broker argument type")
        }
    }

    private fun bundleToMap(bundle: Bundle): Map<String, Any?> = bundle.keySet().associateWith { key ->
        when (val value = bundle.get(key)) {
            is Bundle -> bundleToMap(value)
            is ArrayList<*> -> value.map { item ->
                if (item is Bundle) {
                    if (item.size() == 1 && item.keySet().single().toIntOrNull() != null) {
                        val onlyKey = item.keySet().single()
                        item.get(onlyKey)
                    } else {
                        bundleToMap(item)
                    }
                } else {
                    item
                }
            }
            else -> value
        }
    }
}
