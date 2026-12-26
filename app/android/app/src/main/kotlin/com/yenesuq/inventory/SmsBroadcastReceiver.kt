package com.yenesuq.inventory

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony

/**
 * Listens for incoming SMS messages and forwards complete (re-assembled multi-part)
 * messages directly to the active Flutter EventChannel sink for immediate offline parsing.
 */
class SmsBroadcastReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (messages.isEmpty()) return

        // Group multi-part PDUs by originating address so long Ethiopian bank SMS
        // arrive as a single combined body.
        val grouped = LinkedHashMap<String, Pair<Long, StringBuilder>>()
        for (sms in messages) {
            val address = sms.displayOriginatingAddress ?: sms.originatingAddress ?: ""
            val body = sms.displayMessageBody ?: sms.messageBody ?: ""
            val ts = if (sms.timestampMillis > 0L) sms.timestampMillis else System.currentTimeMillis()
            val entry = grouped[address]
            if (entry == null) {
                grouped[address] = Pair(ts, StringBuilder(body))
            } else {
                entry.second.append(body)
            }
        }

        for ((address, pair) in grouped) {
            SmsBridge.emitIncomingSms(
                address = address,
                dateMs = pair.first,
                body = pair.second.toString(),
            )
        }
    }
}
