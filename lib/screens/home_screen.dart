import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../core/secure_store.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store});

  final SecureStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  SecureStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      store.refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return UiScaffold(
      scrollable: false,
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final s = store.status;
          if (store.loading || s == null) {
            return const Center(
              child: UiProgressRing(null, size: 52, stroke: 4),
            );
          }

          if (!s.allGranted) {
            return Center(
              child: UiButton(
                'Grant access',
                size: UiSize.lg,
                onPressed: store.requestNextPermission,
              ),
            );
          }

          return Center(
            child: UiColumn(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              gap: UiSpace.lg,
              children: [
                const UiProgressRing(null, size: 56, stroke: 4),
                Text('Secured', style: context.text.titleLarge),
              ],
            ),
          );
        },
      ),
    );
  }
}
