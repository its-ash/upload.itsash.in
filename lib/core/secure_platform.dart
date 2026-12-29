import 'dart:convert';

import 'package:flutter/services.dart';

/// One photo/video that a media scan found hidden, trashed, app-hidden,
/// unindexed or stored under a wrong extension.
class DiscoveredMedia {
  const DiscoveredMedia({
    required this.path,
    required this.kind,
    required this.signatureExt,
    required this.sizeBytes,
    required this.dateModifiedMs,
    required this.reason,
    this.sourceApp,
    required this.folder,
    required this.inMediaStore,
  });

  factory DiscoveredMedia.fromMap(Map<Object?, Object?> map) {
    final sourceApp = (map['sourceApp'] as String?)?.trim();
    return DiscoveredMedia(
      path: (map['path'] as String?) ?? '',
      kind: (map['kind'] as String?) == 'video' ? 'video' : 'image',
      signatureExt: (map['signatureExt'] as String?) ?? '',
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      dateModifiedMs: (map['dateModifiedMs'] as num?)?.toInt() ?? 0,
      reason: switch (map['reason'] as String?) {
        'trashed' => MediaReason.trashed,
        'app_hidden' => MediaReason.appHidden,
        'renamed' => MediaReason.renamed,
        'unindexed' => MediaReason.unindexed,
        _ => MediaReason.hidden,
      },
      sourceApp: (sourceApp == null || sourceApp.isEmpty) ? null : sourceApp,
      folder: (map['folder'] as String?) ?? '',
      inMediaStore: map['inMediaStore'] == true,
    );
  }

  final String path;

  /// `'image'` or `'video'`, decided from the bytes, never from the name.
  final String kind;

  /// Real extension from signature matching: `jpg`, `png`, `mp4`, ...
  final String signatureExt;
  final int sizeBytes;
  final int dateModifiedMs;
  final MediaReason reason;
  final String? sourceApp;
  final String folder;
  final bool inMediaStore;

  String get name {
    final slash = path.lastIndexOf('/');
    return slash < 0 ? path : path.substring(slash + 1);
  }
}

/// Why the scan flagged a file.
enum MediaReason {
  /// Dot-folder, `.nomedia` subtree, or a dot-prefixed file: the gallery has
  /// never been shown it (vault-style hides).
  hidden,

  /// A trash folder (`LOST.DIR`, `.Trash`, recycle bins) or a MediaStore
  /// `pending`/`trashed` name: deleted, but still on disk.
  trashed,

  /// Inside another app's private `Android/data` / `Android/obb` tree.
  appHidden,

  /// The bytes are a photo/video, but the extension says something else, is
  /// wrong, or is missing (`.bin`, `.dat`, `.cache`, extension-less).
  renamed,

  /// Looks normal, but the MediaStore index does not know the file.
  unindexed,
}

/// Result of one media scan pass.
class MediaScanResult {
  const MediaScanResult({required this.items, this.error});

  final List<DiscoveredMedia> items;
  final String? error;

  Iterable<DiscoveredMedia> byReason(MediaReason reason) =>
      items.where((m) => m.reason == reason);
}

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

  // ── Hidden / deleted media scan ──

  /// True when the app may read every shared-storage file (All files access
  /// on Android 11+, legacy READ_EXTERNAL_STORAGE before that).
  Future<bool> getMediaScanAccess();

  /// Opens the system page that grants All files access.
  Future<void> requestMediaScanAccess();

  /// Walks shared storage and reports hidden, trashed, app-hidden,
  /// renamed-extension and unindexed photos and videos.
  Future<MediaScanResult> startMediaScan();

  /// Copies the given scan results back into the gallery. Returns how many
  /// files were recovered (`-1` on engine error).
  Future<int> recoverMedia(List<String> paths);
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

  @override
  Future<bool> getMediaScanAccess() async {
    return await _channel.invokeMethod<bool>('getMediaScanAccess') ?? false;
  }

  @override
  Future<void> requestMediaScanAccess() async {
    await _channel.invokeMethod<void>('requestMediaScanAccess');
  }

  @override
  Future<MediaScanResult> startMediaScan() async {
    final raw = await _channel.invokeMethod<String>('startMediaScan');
    if (raw == null || raw.isEmpty) return const MediaScanResult(items: []);
    return MediaScanResultParser.parse(raw);
  }

  @override
  Future<int> recoverMedia(List<String> paths) async {
    return await _channel.invokeMethod<int>('recoverMedia', {
      'paths': paths,
    }) ?? 0;
  }
}

/// Decodes the Kotlin engine's JSON scan output without pulling a JSON
/// dependency into the app: the payload is small and flat.
class MediaScanResultParser {
  const MediaScanResultParser._();

  static MediaScanResult parse(String raw) {
    try {
      final decoded = const JsonDecoder().convert(raw);
      if (decoded is! Map<String, dynamic>) {
        return const MediaScanResult(items: []);
      }
      final error = decoded['error'] as String?;
      final list = decoded['items'];
      if (error != null && (list == null)) {
        return MediaScanResult(items: const [], error: error);
      }
      final items = <DiscoveredMedia>[
        if (list is List)
          for (final entry in list)
            if (entry is Map) DiscoveredMedia.fromMap(Map<Object?, Object?>.from(entry)),
      ];
      return MediaScanResult(items: items, error: error);
    } on FormatException {
      return const MediaScanResult(items: [], error: 'Scan result could not be read.');
    }
  }
}
