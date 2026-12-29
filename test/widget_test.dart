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
    hasToken: false,
    deviceId: 'phone-test-1',
    deviceName: 'Pixel 8',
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
    state = SecureStateSnapshot(
      photosGranted: true,
      batteryUnrestricted: state.batteryUnrestricted,
      configured: state.configured,
      serverUrl: state.serverUrl,
      hasToken: state.hasToken,
      deviceId: state.deviceId,
      deviceName: state.deviceName,
      deviceModel: state.deviceModel,
      wifiOnly: state.wifiOnly,
      nightHour: state.nightHour,
      syncing: state.syncing,
      totalPhotos: state.totalPhotos,
      syncedPhotos: state.syncedPhotos,
      lastSyncAt: state.lastSyncAt,
      lastUploadedCount: state.lastUploadedCount,
      lastError: state.lastError,
    );
    return true;
  }

  @override
  Future<void> requestBatteryExemption() async {
    state = SecureStateSnapshot(
      photosGranted: state.photosGranted,
      batteryUnrestricted: true,
      configured: state.configured,
      serverUrl: state.serverUrl,
      hasToken: state.hasToken,
      deviceId: state.deviceId,
      deviceName: state.deviceName,
      deviceModel: state.deviceModel,
      wifiOnly: state.wifiOnly,
      nightHour: state.nightHour,
      syncing: state.syncing,
      totalPhotos: state.totalPhotos,
      syncedPhotos: state.syncedPhotos,
      lastSyncAt: state.lastSyncAt,
      lastUploadedCount: state.lastUploadedCount,
      lastError: state.lastError,
    );
  }

  @override
  Future<String?> configureServer({
    required String serverUrl,
    required String token,
    required String deviceName,
  }) async {
    state = SecureStateSnapshot(
      photosGranted: state.photosGranted,
      batteryUnrestricted: state.batteryUnrestricted,
      configured: true,
      serverUrl: serverUrl,
      hasToken: true,
      deviceId: state.deviceId,
      deviceName: deviceName,
      deviceModel: state.deviceModel,
      wifiOnly: state.wifiOnly,
      nightHour: state.nightHour,
      syncing: false,
      totalPhotos: 42,
      syncedPhotos: 42,
      lastSyncAt: 1766970000000,
      lastUploadedCount: 42,
      lastError: null,
    );
    return null;
  }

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
  testWidgets('Permission checklist progresses to active backup state', (tester) async {
    final fake = FakeSecurePlatform();
    final store = SecureStore(platform: fake);
    await store.refresh();

    await tester.pumpWidget(SecureApp(store: store));
    await tester.pumpAndSettle();

    expect(find.text('Grant permissions to activate'), findsOneWidget);
    expect(find.text('All device photos'), findsOneWidget);
    expect(find.text('Unrestricted background service'), findsOneWidget);

    await store.grantPhotos();
    await store.grantBattery();
    await tester.pumpAndSettle();

    expect(find.text('Connect backup server'), findsOneWidget);

    await store.saveServer(
      serverUrl: 'https://secure-api.itsash.in',
      token: 'secret-token-1234',
      deviceName: 'Ash Pixel',
    );
    await tester.pumpAndSettle();

    expect(find.text('Nightly photo backup is active'), findsOneWidget);
    expect(find.text('42 of 42 photos'), findsOneWidget);
  });
}
