import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../core/media_scan_controller.dart';
import '../core/secure_platform.dart';
import '../core/secure_store.dart';
import '../ui/media_scan/media_scan_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store});

  final SecureStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _nameCtrl = TextEditingController();
  bool _savingName = false;
  String? _setupError;
  bool _seededName = false;
  MediaScanController? _scanController;
  late final AnimationController _shield =
      AnimationController(vsync: this, duration: const Duration(seconds: 6))
        ..repeat();

  SecureStore get store => widget.store;

  MediaScanController _scanControllerFor() {
    final c = _scanController;
    if (c != null) return c;
    return _scanController = MediaScanController(platform: store.platform);
  }

  void _openMediaScan() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaScanScreen(controller: _scanControllerFor()),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shield.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) store.refresh();
  }

  Future<void> _saveName(SecureStateSnapshot s) async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _setupError = 'Give this mobile a name.');
      return;
    }
    setState(() {
      _savingName = true;
      _setupError = null;
    });
    final err = await store.saveServer(deviceName: name);
    if (!mounted) return;
    setState(() {
      _savingName = false;
      _setupError = err;
    });
    if (err == null) {
      context.showToast('Backup service armed', status: UiStatus.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.snapshot;
        if (store.loading || s == null) {
          return const UiScaffold(body: Center(child: UiSpinner()));
        }

        if (!s.isReady) {
          return _SetupView(
            snapshot: s,
            nameCtrl: _nameCtrl,
            seededName: _seededName,
            onSeedName: () {
              if (_seededName) return;
              _seededName = true;
              _nameCtrl.text = s.deviceName.isNotEmpty ? s.deviceName : s.deviceModel;
            },
            saving: _savingName,
            error: _setupError,
            onSave: () => _saveName(s),
            onAllowPhotos: () => store.grantPhotos(),
            onAllowBattery: () => store.grantBattery(),
          );
        }

        return _SecuredView(
          snapshot: s,
          store: store,
          shield: _shield,
          onOpenScan: _openMediaScan,
        );
      },
    );
  }
}

// ─────────────────── setup: name + permissions, no token ───────────────────

class _SetupView extends StatelessWidget {
  const _SetupView({
    required this.snapshot,
    required this.nameCtrl,
    required this.seededName,
    required this.onSeedName,
    required this.saving,
    required this.error,
    required this.onSave,
    required this.onAllowPhotos,
    required this.onAllowBattery,
  });

  final SecureStateSnapshot snapshot;
  final TextEditingController nameCtrl;
  final bool seededName;
  final VoidCallback onSeedName;
  final bool saving;
  final String? error;
  final VoidCallback onSave;
  final VoidCallback onAllowPhotos;
  final VoidCallback onAllowBattery;

  @override
  Widget build(BuildContext context) {
    if (!seededName) onSeedName();

    return UiScaffold(
      appBar: const UiAppBar(title: 'Secure'),
      scrollable: true,
      maxWidth: 540,
      body: UiColumn(
        gap: UiSpace.lg,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          UiCard(
            child: UiColumn(
              gap: UiSpace.sm,
              children: [
                const UiIconBox(Icons.verified_user_outlined, size: 44),
                Text('Almost there', style: context.text.titleLarge),
                Text(
                  'Secure copies every photo on this phone to your private '
                  'server each night at 2 AM. No account, no token: name this '
                  'mobile and allow the permissions.',
                  style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
                ),
              ],
            ),
          ),
          UiListGroup(
            header: 'Allowed',
            children: [
              UiListTile(
                'All device photos & videos',
                subtitle: snapshot.photosGranted
                    ? 'Granted'
                    : 'Needed to copy them at night',
                icon: Icons.photo_library_outlined,
                iconStatus: snapshot.photosGranted ? UiStatus.success : UiStatus.accent,
                trailing: snapshot.photosGranted
                    ? const UiStatusPill('Granted', status: UiStatus.success)
                    : UiButton('Allow', size: UiSize.sm, onPressed: onAllowPhotos),
                onTap: snapshot.photosGranted ? null : onAllowPhotos,
              ),
              UiListTile(
                'Unrestricted background service',
                subtitle: snapshot.batteryUnrestricted
                    ? 'Granted'
                    : 'So the 2 AM run is never skipped',
                icon: Icons.nights_stay_outlined,
                iconStatus: snapshot.batteryUnrestricted ? UiStatus.success : UiStatus.accent,
                trailing: snapshot.batteryUnrestricted
                    ? const UiStatusPill('Granted', status: UiStatus.success)
                    : UiButton('Allow', size: UiSize.sm, onPressed: onAllowBattery),
                onTap: snapshot.batteryUnrestricted ? null : onAllowBattery,
              ),
            ],
          ),
          UiCard(
            child: UiColumn(
              gap: UiSpace.md,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Name this mobile', style: context.text.titleMedium),
                UiTextField(
                  label: 'Mobile name',
                  hint: snapshot.deviceModel,
                  controller: nameCtrl,
                  prefixIcon: Icons.smartphone_rounded,
                ),
                if (error != null) UiAlert(error!, status: UiStatus.danger),
                UiButton(
                  'Save & start backing up',
                  expand: true,
                  loading: saving,
                  icon: Icons.check_circle_outline_rounded,
                  onPressed: onSave,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────── main screen: animated shield, tap to back up ─────────────

class _SecuredView extends StatelessWidget {
  const _SecuredView({
    required this.snapshot,
    required this.store,
    required this.shield,
    required this.onOpenScan,
  });

  final SecureStateSnapshot snapshot;
  final SecureStore store;
  final Animation<double> shield;
  final VoidCallback onOpenScan;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final lastRun = snapshot.lastSyncAt > 0
        ? UiFormat.relativeTime(DateTime.fromMillisecondsSinceEpoch(snapshot.lastSyncAt))
        : 'scheduled for 2 AM';

    return UiScaffold.slivers(
      gap: UiSpace.lg,
      appBar: UiAppBar(
        title: 'Secure',
        actions: [
          UiIconButton(
            Icons.manage_search_rounded,
            tooltip: 'Hidden media scan',
            onPressed: onOpenScan,
          ),
        ],
      ),
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Column(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: snapshot.syncing ? null : store.syncNow,
                  child: Center(
                    child: _SecuredAnimation(shield: shield, syncing: snapshot.syncing),
                  ),
                ),
              ),
              Text(
                snapshot.syncing ? 'Backing up…' : 'Your device is secured',
                style: context.text.headlineSmall,
              ),
              const SizedBox(height: UiSpace.xs),
              Text(
                '${snapshot.syncedPhotos} of ${snapshot.totalPhotos} photos · last run $lastRun'
                '${snapshot.syncing ? '' : ' · tap to back up now'}',
                style: context.text.bodySmall?.copyWith(color: colors.textMuted),
              ),
              if (snapshot.lastError != null && snapshot.lastError!.isNotEmpty) ...[
                const SizedBox(height: UiSpace.md),
                UiAlert(
                  snapshot.lastError!,
                  title: 'Last run issue',
                  status: UiStatus.warning,
                ),
              ],
              const SizedBox(height: UiSpace.lg),
            ],
          ),
        ),
      ],
    );
  }
}

/// Google-style animated core: a pulsing success ring behind the shield with
/// slow, always-on color drift (Google blue → green → yellow → red cycle),
/// steady except while backing up.
class _SecuredAnimation extends StatelessWidget {
  const _SecuredAnimation({required this.shield, required this.syncing});

  final Animation<double> shield;
  final bool syncing;

  // Google's four brand hues.
  static const _ring = [
    Color(0xFF4285F4), // blue
    Color(0xFF34A853), // green
    Color(0xFFFBBC05), // yellow
    Color(0xFFEA4335), // red
  ];

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: shield,
      builder: (context, _) {
        final t = shield.value;
        // Which hue segment and how far into it (one full color cycle per lap).
        final p = (t * _ring.length) % 1.0;
        final i = (t * _ring.length).floor() % _ring.length;
        final c = Color.lerp(_ring[i], _ring[(i + 1) % _ring.length], p)!;
        // Slow breathe so the mark feels alive without stealing attention.
        final breathe = 0.5 + 0.5 * math.sin(t * 2 * math.pi);
        final size = 190 + 14 * breathe;
        return SizedBox(
          width: 240,
          height: 240,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Soft halo.
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [c.withValues(alpha: 0.16), c.withValues(alpha: 0.0)],
                  ),
                ),
              ),
              // Progress ring: full circle when synced, sweeping while syncing.
              SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  value: syncing ? p : 1,
                  strokeWidth: 5,
                  strokeCap: StrokeCap.round,
                  color: c,
                  backgroundColor: c.withValues(alpha: 0.15),
                ),
              ),
              // Shield core.
              Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.withValues(alpha: 0.12),
                ),
                child: Icon(
                  Icons.verified_user_rounded,
                  size: 64,
                  color: c,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
