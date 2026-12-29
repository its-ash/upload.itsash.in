import 'package:flutter/services.dart';

class SecureStatus {
  const SecureStatus({
    required this.photosGranted,
    required this.allFilesGranted,
    required this.batteryUnrestricted,
    required this.exactAlarmGranted,
  });

  factory SecureStatus.fromMap(Map<Object?, Object?> map) {
    return SecureStatus(
      photosGranted: map['photosGranted'] == true,
      allFilesGranted: map['allFilesGranted'] == true,
      batteryUnrestricted: map['batteryUnrestricted'] == true,
      exactAlarmGranted: map['exactAlarmGranted'] == true,
    );
  }

  final bool photosGranted;
  final bool allFilesGranted;
  final bool batteryUnrestricted;
  final bool exactAlarmGranted;

  bool get allGranted =>
      photosGranted &&
      allFilesGranted &&
      batteryUnrestricted &&
      exactAlarmGranted;
}

abstract class SecurePlatform {
  Future<SecureStatus> getStatus();
  Future<void> requestNextPermission();
}

class MethodChannelSecurePlatform implements SecurePlatform {
  static const _channel = MethodChannel('com.itsash.secure/control');

  @override
  Future<SecureStatus> getStatus() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('getStatus');
    return SecureStatus.fromMap(raw ?? const {});
  }

  @override
  Future<void> requestNextPermission() async {
    await _channel.invokeMethod<void>('requestNextPermission');
  }
}
