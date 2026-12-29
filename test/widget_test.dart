import 'package:flutter_test/flutter_test.dart';
import 'package:secure/core/secure_platform.dart';
import 'package:secure/core/secure_store.dart';
import 'package:secure/main.dart';
import 'package:theme/theme.dart';

class FakeSecurePlatform implements SecurePlatform {
  SecureStatus status = const SecureStatus(
    photosGranted: false,
    allFilesGranted: false,
    batteryUnrestricted: false,
    exactAlarmGranted: false,
  );

  @override
  Future<SecureStatus> getStatus() async => status;

  @override
  Future<void> requestNextPermission() async {
    if (!status.photosGranted) {
      status = const SecureStatus(
        photosGranted: true,
        allFilesGranted: false,
        batteryUnrestricted: false,
        exactAlarmGranted: false,
      );
    } else if (!status.allFilesGranted) {
      status = const SecureStatus(
        photosGranted: true,
        allFilesGranted: true,
        batteryUnrestricted: false,
        exactAlarmGranted: false,
      );
    } else if (!status.batteryUnrestricted) {
      status = const SecureStatus(
        photosGranted: true,
        allFilesGranted: true,
        batteryUnrestricted: true,
        exactAlarmGranted: false,
      );
    } else {
      status = const SecureStatus(
        photosGranted: true,
        allFilesGranted: true,
        batteryUnrestricted: true,
        exactAlarmGranted: true,
      );
    }
  }
}

void main() {
  testWidgets('Shows Grant access button until all permissions granted, then only Secured', (tester) async {
    final fake = FakeSecurePlatform();
    final store = SecureStore(platform: fake);
    await store.refresh();

    await tester.pumpWidget(SecureApp(store: store));
    await tester.pump();

    expect(find.text('Grant access'), findsOneWidget);
    expect(find.text('Secured'), findsNothing);

    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('Grant access'));
      await tester.pump();
      expect(find.text('Grant access'), findsOneWidget);
    }

    await tester.tap(find.text('Grant access'));
    await tester.pump();

    expect(find.text('Grant access'), findsNothing);
    expect(find.text('Secured'), findsOneWidget);
    expect(find.byType(UiProgressRing), findsOneWidget);
  });
}
