import 'package:flutter_test/flutter_test.dart';
import 'package:secure/core/media_scan_controller.dart';
import 'package:secure/core/secure_platform.dart';

DiscoveredMedia m({
  required String path,
  String kind = 'image',
  String signatureExt = 'jpg',
  int sizeBytes = 1024,
  int dateModifiedMs = 1700000000000,
  MediaReason reason = MediaReason.hidden,
  String? sourceApp,
  String folder = 'SomeFolder',
  bool inMediaStore = false,
}) =>
    DiscoveredMedia(
      path: path,
      kind: kind,
      signatureExt: signatureExt,
      sizeBytes: sizeBytes,
      dateModifiedMs: dateModifiedMs,
      reason: reason,
      sourceApp: sourceApp,
      folder: folder,
      inMediaStore: inMediaStore,
    );

/// Scan platform double that replays a canned result and records calls.
class SpyScanPlatform extends FakeSecurePlatform {
  SpyScanPlatform({this.result, this.access = true});

  MediaScanResult? result;
  bool access;
  int scanCalls = 0;
  List<String>? lastRecovered;

  @override
  Future<bool> getMediaScanAccess() async => access;

  @override
  Future<MediaScanResult> startMediaScan() async {
    scanCalls++;
    return result ?? const MediaScanResult(items: []);
  }

  @override
  Future<int> recoverMedia(List<String> paths) async {
    lastRecovered = paths;
    return paths.length;
  }
}

/// Base class with no-op scan methods for composing doubles.
class FakeSecurePlatform implements SecurePlatform {
  SecureStateSnapshot state = const SecureStateSnapshot(
    photosGranted: true,
    batteryUnrestricted: true,
    configured: true,
    serverUrl: 'https://x',
    hasToken: true,
    deviceId: 'd1',
    deviceName: 'Phone',
    deviceModel: 'Pixel',
    wifiOnly: false,
    nightHour: 2,
    syncing: false,
    totalPhotos: 0,
    syncedPhotos: 0,
    lastSyncAt: 0,
    lastUploadedCount: 0,
    lastError: null,
  );

  @override
  Future<SecureStateSnapshot> getStatus() async => state;

  @override
  Future<bool> requestPhotosPermission() async => true;

  @override
  Future<void> requestBatteryExemption() async {}

  @override
  Future<String?> configureServer({
    required String serverUrl,
    required String token,
    required String deviceName,
  }) async =>
      null;

  @override
  Future<void> updateSchedule({required int nightHour, required bool wifiOnly}) async {}

  @override
  Future<void> triggerSyncNow() async {}

  @override
  Future<bool> getMediaScanAccess() async => true;

  @override
  Future<void> requestMediaScanAccess() async {}

  @override
  Future<MediaScanResult> startMediaScan() async => const MediaScanResult(items: []);

  @override
  Future<int> recoverMedia(List<String> paths) async => paths.length;
}

void main() {
  group('DiscoveredMedia.fromMap', () {
    test('maps the Kotlin JSON payload', () {
      final m = DiscoveredMedia.fromMap({
        'path': '/storage/emulated/0/Android/data/com.vault/.h/IMG_1',
        'kind': 'video',
        'signatureExt': 'mp4',
        'sizeBytes': 2048,
        'dateModifiedMs': 1700000000000,
        'reason': 'app_hidden',
        'sourceApp': 'com.vault',
        'folder': '.h',
        'inMediaStore': false,
      });
      expect(m.kind, 'video');
      expect(m.signatureExt, 'mp4');
      expect(m.reason, MediaReason.appHidden);
      expect(m.sourceApp, 'com.vault');
      expect(m.inMediaStore, isFalse);
      expect(m.name, 'IMG_1');
    });

    test('defaults and reason fallback map to hidden', () {
      final m = DiscoveredMedia.fromMap(const {
        'path': '/x/y/noextension',
      });
      expect(m.kind, 'image');
      expect(m.reason, MediaReason.hidden);
      expect(m.sourceApp, isNull);
      expect(m.signatureExt, isEmpty);
    });
  });

  group('MediaScanResultParser', () {
    test('parses the raw JSON from the engine', () {
      final r = MediaScanResultParser.parse('{"items":['
          '{"path":"/a/h.jpg","kind":"image","signatureExt":"jpg","sizeBytes":10,'
          '"dateModifiedMs":5,"reason":"hidden","sourceApp":null,"folder":"h",'
          '"inMediaStore":false},'
          '{"path":"/a/bin.dat","kind":"video","signatureExt":"mp4","sizeBytes":99,'
          '"dateModifiedMs":6,"reason":"renamed","sourceApp":"WhatsApp","folder":"a",'
          '"inMediaStore":false}]}');
      expect(r.items, hasLength(2));
      expect(r.error, isNull);
      expect(r.items[1].reason, MediaReason.renamed);
      expect(r.items[1].kind, 'video');
    });

    test('surfaces engine errors', () {
      final r = MediaScanResultParser.parse('{"error":"no access","items":[]}');
      expect(r.error, 'no access');
    });

    test('garbage input gives a friendly error', () {
      final r = MediaScanResultParser.parse('not-json');
      expect(r.error, isNotNull);
      expect(r.items, isEmpty);
    });
  });

  group('MediaScanController', () {
    test('scan sorts newest first and counts by reason', () async {
      final platform = SpyScanPlatform(
        result: MediaScanResult(items: [
          m(path: '/a/old.jpg', dateModifiedMs: 1000, reason: MediaReason.hidden),
          m(path: '/b/new.mp4', kind: 'video', signatureExt: 'mp4', dateModifiedMs: 5000, reason: MediaReason.trashed, inMediaStore: false),
          m(path: '/c/mid.png', dateModifiedMs: 3000, reason: MediaReason.renamed),
        ]),
      );
      final c = MediaScanController(platform: platform);
      await c.scan();

      expect(platform.scanCalls, 1);
      expect(c.items.map((e) => e.path).toList(), ['/b/new.mp4', '/c/mid.png', '/a/old.jpg']);
      expect(c.countByReason(MediaReason.trashed), 1);
      expect(c.countByReason(MediaReason.hidden), 1);
      expect(c.countByReason(MediaReason.renamed), 1);
      expect(c.videoCount, 1);
      expect(c.imageCount, 2);
      expect(c.totalBytes(), 3072);
    });

    test('filters combine and All resets', () async {
      final platform = SpyScanPlatform(
        result: MediaScanResult(items: [
          m(path: '/a/h.jpg', reason: MediaReason.hidden, dateModifiedMs: 1),
          m(path: '/b/t.mp4', kind: 'video', signatureExt: 'mp4', reason: MediaReason.trashed, dateModifiedMs: 2),
          m(path: '/c/r.bin', reason: MediaReason.renamed, dateModifiedMs: 3),
        ]),
      );
      final c = MediaScanController(platform: platform);
      await c.scan();
      expect(c.visible, hasLength(3)); // starts with All

      c.setFilters({ScanFilter.hidden, ScanFilter.trashed});
      // Items stay sorted newest first after filtering.
      expect(c.visible.map((e) => e.path), ['/b/t.mp4', '/a/h.jpg']);

      c.setFilters({ScanFilter.videos});
      expect(c.visible.map((e) => e.path), ['/b/t.mp4']);

      c.setFilters({ScanFilter.all});
      expect(c.visible, hasLength(3));
    });

    test('selection tracks paths and select-all-visible only touches filters', () async {
      final platform = SpyScanPlatform(
        result: MediaScanResult(items: [
          m(path: '/a.jpg', reason: MediaReason.hidden, dateModifiedMs: 1),
          m(path: '/b.jpg', reason: MediaReason.trashed, dateModifiedMs: 2),
        ]),
      );
      final c = MediaScanController(platform: platform);
      await c.scan();

      c.setFilters({ScanFilter.hidden});
      expect(c.visible.map((e) => e.path), ['/a.jpg']);
      c.selectAllVisible();
      expect(c.selectedCount, 1);
      expect(
        c.isSelected(c.items.firstWhere((e) => e.path == '/a.jpg')),
        isTrue,
      );

      c.setFilters({ScanFilter.all});
      expect(c.selectedCount, 1);

      c.clearSelection();
      expect(c.selectedCount, 0);
    });

    test('recoverSelected drops recovered items and reports count', () async {
      final platform = SpyScanPlatform(
        result: MediaScanResult(items: [
          m(path: '/a.jpg', reason: MediaReason.trashed, dateModifiedMs: 1),
          m(path: '/b.jpg', reason: MediaReason.hidden, dateModifiedMs: 2),
        ]),
      );
      final c = MediaScanController(platform: platform);
      await c.scan();
      c.selectAllVisible();
      final n = await c.recoverSelected();

      expect(platform.lastRecovered, unorderedEquals(['/a.jpg', '/b.jpg']));
      expect(n, 2);
      expect(c.items, isEmpty);
      expect(c.recovered, 2);
      expect(c.selectedCount, 0);
    });

    test('recoverSelected with nothing selected is a no-op', () async {
      final platform = SpyScanPlatform();
      final c = MediaScanController(platform: platform);
      await c.scan();
      final n = await c.recoverSelected();
      expect(n, isNull);
      expect(platform.lastRecovered, isNull);
    });
  });
}
