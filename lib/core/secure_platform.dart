import 'package:flutter/services.dart';

class SecureStateSnapshot {
  const SecureStateSnapshot({
    required this.photosGranted,
    required this.batteryUnrestricted,
    required this.configured,
    required this.serverUrl,
    required this.hasToken,
    required this.deviceId,
    required this.deviceName,
    required this.deviceModel,
    required this.wifiOnly,
    required this.nightHour,
    required this.syncing,
    required this.totalPhotos,
    required this.syncedPhotos,
    required this.lastSyncAt,
    required this.lastUploadedCount,
    required this.lastError,
  });

  factory SecureStateSnapshot.fromMap(Map<Object?, Object?> map) {
    return SecureStateSnapshot(
      photosGranted: map['photosGranted'] == true,
      batteryUnrestricted: map['batteryUnrestricted'] == true,
      configured: map['configured'] == true,
      serverUrl: (map['serverUrl'] as String?) ?? '',
      hasToken: map['hasToken'] == true,
      deviceId: (map['deviceId'] as String?) ?? '',
      deviceName: (map['deviceName'] as String?) ?? '',
      deviceModel: (map['deviceModel'] as String?) ?? 'Android',
      wifiOnly: map['wifiOnly'] == true,
      nightHour: (map['nightHour'] as int?) ?? 2,
      syncing: map['syncing'] == true,
      totalPhotos: (map['totalPhotos'] as int?) ?? 0,
      syncedPhotos: (map['syncedPhotos'] as int?) ?? 0,
      lastSyncAt: (map['lastSyncAt'] as int?) ?? 0,
      lastUploadedCount: (map['lastUploadedCount'] as int?) ?? 0,
      lastError: map['lastError'] as String?,
    );
  }

  final bool photosGranted;
  final bool batteryUnrestricted;
  final bool configured;
  final String serverUrl;
  final bool hasToken;
  final String deviceId;
  final String deviceName;
  final String deviceModel;
  final bool wifiOnly;
  final int nightHour;
  final bool syncing;
  final int totalPhotos;
  final int syncedPhotos;
  final int lastSyncAt;
  final int lastUploadedCount;
  final String? lastError;

  bool get allPermissionsGranted => photosGranted && batteryUnrestricted;
  bool get isReady => allPermissionsGranted && configured;
}

abstract class SecurePlatform {
  Future<SecureStateSnapshot> getStatus();
  Future<bool> requestPhotosPermission();
  Future<void> requestBatteryExemption();
  Future<String?> configureServer({
    required String serverUrl,
    required String token,
    required String deviceName,
  });
  Future<void> updateSchedule({required int nightHour, required bool wifiOnly});
  Future<void> triggerSyncNow();
}

class MethodChannelSecurePlatform implements SecurePlatform {
  static const _channel = MethodChannel('com.itsash.secure/control');

  @override
  Future<SecureStateSnapshot> getStatus() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('getStatus');
    return SecureStateSnapshot.fromMap(raw ?? const {});
  }

  @override
  Future<bool> requestPhotosPermission() async {
    final granted = await _channel.invokeMethod<bool>('requestPhotosPermission');
    return granted ?? false;
  }

  @override
  Future<void> requestBatteryExemption() async {
    await _channel.invokeMethod<void>('requestBatteryExemption');
  }

  @override
  Future<String?> configureServer({
    required String serverUrl,
    required String token,
    required String deviceName,
  }) async {
    return _channel.invokeMethod<String>('configureServer', {
      'serverUrl': serverUrl,
      'token': token,
      'deviceName': deviceName,
    });
  }

  @override
  Future<void> updateSchedule({
    required int nightHour,
    required bool wifiOnly,
  }) async {
    await _channel.invokeMethod<void>('updateSchedule', {
      'nightHour': nightHour,
      'wifiOnly': wifiOnly,
    });
  }

  @override
  Future<void> triggerSyncNow() async {
    await _channel.invokeMethod<void>('triggerSyncNow');
  }
}
