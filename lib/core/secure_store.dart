import 'package:flutter/foundation.dart';

import 'secure_platform.dart';

class SecureStore extends ChangeNotifier {
  SecureStore({SecurePlatform? platform})
      : platform = platform ?? MethodChannelSecurePlatform();

  final SecurePlatform platform;

  SecureStatus? _status;
  bool _loading = true;

  SecureStatus? get status => _status;
  bool get loading => _loading;

  Future<void> refresh() async {
    try {
      _status = await platform.getStatus();
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> requestNextPermission() async {
    await platform.requestNextPermission();
    await refresh();
  }
}
