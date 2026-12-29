import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import 'core/secure_store.dart';
import 'screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final store = SecureStore()..refresh();
  runApp(SecureApp(store: store));
}

class SecureApp extends StatelessWidget {
  const SecureApp({super.key, required this.store});

  final SecureStore store;

  @override
  Widget build(BuildContext context) {
    return UiApp(
      title: 'Secure',
      home: HomeScreen(store: store),
    );
  }
}
