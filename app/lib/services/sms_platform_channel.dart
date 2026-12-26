import 'dart:async';

import 'package:flutter/services.dart';

import '../database/payment_verification_models.dart';

/// Abstraction over Android's native SMS MethodChannel / EventChannel so
/// [PaymentVerificationService] can be tested deterministically without platform channels.
abstract class SmsPlatformSource {
  Future<bool> hasPermission();
  Future<bool> requestPermission();
  Future<List<SmsMessageData>> readInboxMessages({int sinceMs = 0, int limit = 500});
  Stream<SmsMessageData> get incomingSmsStream;
}

class MethodChannelSmsPlatformSource implements SmsPlatformSource {
  static const MethodChannel _methodChannel =
      MethodChannel('com.yenesuq.inventory/sms');
  static const EventChannel _eventChannel =
      EventChannel('com.yenesuq.inventory/sms_incoming');

  Stream<SmsMessageData>? _cachedStream;

  @override
  Future<bool> hasPermission() async {
    try {
      final granted = await _methodChannel.invokeMethod<bool>('hasPermission');
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> requestPermission() async {
    try {
      final granted = await _methodChannel.invokeMethod<bool>('requestPermission');
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<SmsMessageData>> readInboxMessages({
    int sinceMs = 0,
    int limit = 500,
  }) async {
    try {
      final raw = await _methodChannel.invokeListMethod<dynamic>(
        'readInboxMessages',
        <String, dynamic>{
          'sinceMs': sinceMs,
          'limit': limit,
        },
      );
      if (raw == null) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map(SmsMessageData.fromMap)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Stream<SmsMessageData> get incomingSmsStream {
    _cachedStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map<dynamic, dynamic>)
        .map((event) => SmsMessageData.fromMap(event as Map<dynamic, dynamic>));
    return _cachedStream!;
  }
}
