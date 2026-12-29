import 'package:flutter_test/flutter_test.dart';
import 'package:secure/core/secure_platform.dart';
import 'package:secure/core/secure_store.dart';
import 'package:secure/main.dart';

class FakeSecurePlatform implements SecurePlatform {
  SecureStateSnapshot state = const SecureStateSnapshot(
    photosGranted: false,
    batteryUnrestricted: false,
    configured: false,
    serverUrl: '',
    deviceId: 'phone-test-1',
    deviceName: '',
    deviceModel: 'Pixel 8',
    wifiOnly: false,
    nightHour: 2,
    syncing: false,
    totalPhotos: 42,
    syncedPhotos: 0,
    lastSyncAt: 0,
    lastUploadedCount: 0,
    lastError: null,
  );

  @override
  Future<SecureStateSnapshot> getStatus() async => state;

  @override
  Future<bool> requestPhotosPermission() async {
    state = _copy(photosGranted: true);
    return true;
  }

  @override
  Future<void> requestBatteryExemption() async {
    state = _copy(batteryUnrestricted: true);
  }

  @override
  Future<String?> configureServer({required String deviceName}) async {
    if (deviceName.trim().isEmpty) return 'Give this mobile a name.';
    state = _copy(configured: true, deviceName: deviceName, syncedPhotos: 42, lastSyncAt: 1766970000000);
    return null;
  }

  SecureStateSnapshot _copy({
    bool? photosGranted,
    bool? batteryUnrestricted,
    bool? configured,
    String? deviceName,
    int? syncedPhotos,
    int? lastSyncAt,
    String? lastError,
  }) =>
      SecureStateSnapshot(
        photosGranted: photosGranted ?? state.photosGranted,
        batteryUnrestricted: batteryUnrestricted ?? state.batteryUnrestricted,
        configured: configured ?? state.configured,
        serverUrl: 'https://upload.itsash.in',
        deviceId: state.deviceId,
        deviceName: deviceName ?? state.deviceName,
        deviceModel: state.deviceModel,
        wifiOnly: state.wifiOnly,
        nightHour: 2,
        syncing: state.syncing,
        totalPhotos: state.totalPhotos,
        syncedPhotos: syncedPhotos ?? state.syncedPhotos,
        lastSyncAt: lastSyncAt ?? state.lastSyncAt,
        lastUploadedCount: state.lastUploadedCount,
        lastError: lastError ?? state.lastError,
      );

  @override
  Future<void> updateSchedule({
    required int nightHour,
    required bool wifiOnly,
  }) async {}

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
  // The secured home runs an infinite shield animation, so pumps are timed
  // instead of pumpAndSettle (which never settles there).
  testWidgets('Name + permissions flow reaches the secured home', (tester) async {
    final fake = FakeSecurePlatform();
    final store = SecureStore(platform: fake);
    await store.refresh();

    await tester.pumpWidget(SecureApp(store: store));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Almost there'), findsOneWidget);
    expect(find.text('All device photos & videos'), findsOneWidget);
    expect(find.text('Unrestricted background service'), findsOneWidget);

    await store.grantPhotos();
    await store.grantBattery();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Name this mobile'), findsOneWidget);

    await store.saveServer(deviceName: 'Ash Pixel');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Your device is secured'), findsOneWidget);
    expect(find.textContaining('42 of 42 photos · last run '), findsOneWidget);
    expect(find.textContaining('· tap to back up now'), findsOneWidget);
  });
}
