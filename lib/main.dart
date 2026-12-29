import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import 'core/secure_store.dart';
import 'screens/home_screen.dart';

/// Root widget, exposed separately from `main()` so widget tests can pump it
/// with an injected [SecureStore].
class SecureApp extends StatelessWidget {
  const SecureApp({super.key, required this.store});

  final SecureStore store;

  @override
  Widget build(BuildContext context) {
    return UiApp(
      title: 'Secure',
      // Auto (system) theme and the phone's default (medium) text size:
      // nothing is saved and no appearance control exists in the app.
      themeMode: ThemeMode.system,
      home: HomeScreen(store: store),
    );
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final store = SecureStore()..refresh();
  runApp(SecureApp(store: store));
}
