import 'dart:async';

import 'package:flutter/foundation.dart';

import 'secure_platform.dart';

class SecureStore extends ChangeNotifier {
  SecureStore({SecurePlatform? platform})
      : platform = platform ?? MethodChannelSecurePlatform();

  final SecurePlatform platform;

  SecureStateSnapshot? _snapshot;
  bool _loading = true;
  Timer? _pollTimer;

  SecureStateSnapshot? get snapshot => _snapshot;
  bool get loading => _loading;

  Future<void> refresh() async {
    try {
      _snapshot = await platform.getStatus();
      _managePolling();
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  void _managePolling() {
    final isSyncing = _snapshot?.syncing == true;
    if (isSyncing && _pollTimer == null) {
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
    } else if (!isSyncing && _pollTimer != null) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<bool> grantPhotos() async {
    final ok = await platform.requestPhotosPermission();
    await refresh();
    return ok;
  }

  Future<void> grantBattery() async {
    await platform.requestBatteryExemption();
    await refresh();
  }

  Future<String?> saveServer({
    required String deviceName,
  }) async {
    // The server URL and the upload-only token are baked into the app; the
    // only user input is the phone's name.
    final err = await platform.configureServer(deviceName: deviceName);
    await refresh();
    return err;
  }

  Future<void> setSchedule({int? nightHour, bool? wifiOnly}) async {
    final cur = _snapshot;
    if (cur == null) return;
    await platform.updateSchedule(
      nightHour: nightHour ?? cur.nightHour,
      wifiOnly: wifiOnly ?? cur.wifiOnly,
    );
    await refresh();
  }

  Future<void> syncNow() async {
    await platform.triggerSyncNow();
    await refresh();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }
}
