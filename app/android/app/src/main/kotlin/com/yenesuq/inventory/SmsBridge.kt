package com.yenesuq.inventory

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Zero-dependency native Android bridge for offline SMS reading and real-time
 * incoming SMS listening.
 */
class SmsBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {

    companion object {
        const val METHOD_CHANNEL = "com.yenesuq.inventory/sms"
        const val EVENT_CHANNEL = "com.yenesuq.inventory/sms_incoming"
        const val SMS_PERMISSION_REQUEST_CODE = 42091

        private val mainHandler = Handler(Looper.getMainLooper())
        @Volatile
        private var eventSink: EventChannel.EventSink? = null

        fun emitIncomingSms(address: String, dateMs: Long, body: String) {
            val sink = eventSink ?: return
            val payload = mapOf(
                "address" to address,
                "dateMs" to dateMs,
                "body" to body,
            )
            mainHandler.post {
                try {
                    sink.success(payload)
                } catch (_: Throwable) {
                    // Ignore if engine is detaching
                }
            }
        }
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(this)
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    fun hasSmsPermissions(): Boolean {
        val readGranted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.READ_SMS,
        ) == PackageManager.PERMISSION_GRANTED
        val receiveGranted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECEIVE_SMS,
        ) == PackageManager.PERMISSION_GRANTED
        return readGranted && receiveGranted
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != SMS_PERMISSION_REQUEST_CODE) return false
        val result = pendingPermissionResult
        pendingPermissionResult = null
        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        result?.success(granted || hasSmsPermissions())
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasPermission" -> {
                result.success(hasSmsPermissions())
            }
            "requestPermission" -> {
                if (hasSmsPermissions()) {
                    result.success(true)
                    return
                }
                pendingPermissionResult?.success(false)
                pendingPermissionResult = result
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(
                        Manifest.permission.READ_SMS,
                        Manifest.permission.RECEIVE_SMS,
                    ),
                    SMS_PERMISSION_REQUEST_CODE,
                )
            }
            "readInboxMessages" -> {
                if (!hasSmsPermissions()) {
                    result.success(emptyList<Map<String, Any>>())
                    return
                }
                val sinceMs = (call.argument<Number>("sinceMs"))?.toLong() ?: 0L
                val limit = (call.argument<Number>("limit"))?.toInt() ?: 500
                Thread {
                    try {
                        val list = queryInbox(sinceMs, limit)
                        mainHandler.post { result.success(list) }
                    } catch (e: Throwable) {
                        mainHandler.post {
                            result.error("SMS_READ_ERROR", e.message ?: "Failed to read SMS inbox", null)
                        }
                    }
                }.start()
            }
            else -> result.notImplemented()
        }
    }

    private fun queryInbox(sinceMs: Long, limit: Int): List<Map<String, Any>> {
        val results = ArrayList<Map<String, Any>>()
        val uri = Uri.parse("content://sms/inbox")
        val projection = arrayOf("_id", "address", "date", "body")
        val selection = if (sinceMs > 0L) "date >= ?" else null
        val selectionArgs = if (sinceMs > 0L) arrayOf(sinceMs.toString()) else null
        val sortOrder = "date DESC"

        activity.contentResolver.query(uri, projection, selection, selectionArgs, sortOrder)?.use { cursor ->
            val idIdx = cursor.getColumnIndex("_id")
            val addrIdx = cursor.getColumnIndex("address")
            val dateIdx = cursor.getColumnIndex("date")
            val bodyIdx = cursor.getColumnIndex("body")

            var count = 0
            while (cursor.moveToNext() && count < limit) {
                val id = if (idIdx >= 0) cursor.getString(idIdx) ?: "" else ""
                val address = if (addrIdx >= 0) cursor.getString(addrIdx) ?: "" else ""
                val dateMs = if (dateIdx >= 0) cursor.getLong(dateIdx) else 0L
                val body = if (bodyIdx >= 0) cursor.getString(bodyIdx) ?: "" else ""
                results.add(
                    mapOf(
                        "id" to id,
                        "address" to address,
                        "dateMs" to dateMs,
                        "body" to body,
                    ),
                )
                count++
            }
        }
        return results
    }
}
