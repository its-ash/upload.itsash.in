import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../core/media_scan_controller.dart';
import '../core/secure_platform.dart';
import '../core/secure_store.dart';
import '../ui/media_scan/media_scan_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store});

  final SecureStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _urlCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _savingServer = false;
  String? _serverError;
  bool _seededFields = false;
  MediaScanController? _scanController;

  SecureStore get store => widget.store;

  MediaScanController _scanControllerFor() {
    final c = _scanController;
    if (c != null) return c;
    final created = MediaScanController(platform: store.platform);
    _scanController = created;
    return created;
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
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      store.refresh();
    }
  }

  void _seedFieldsIfNeeded(SecureStateSnapshot s) {
    if (_seededFields) return;
    _seededFields = true;
    _urlCtrl.text = s.serverUrl;
    _nameCtrl.text = s.deviceName.isNotEmpty ? s.deviceName : s.deviceModel;
  }

  Future<void> _connectServer(SecureStateSnapshot s) async {
    final url = _urlCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    final name = _nameCtrl.text.trim();

    if (url.isEmpty || (!url.startsWith('http://') && !url.startsWith('https://'))) {
      setState(() => _serverError = 'Enter a valid http:// or https:// server URL.');
      return;
    }
    if (token.isEmpty && !s.hasToken) {
      setState(() => _serverError = 'Enter your server access token.');
      return;
    }

    setState(() {
      _savingServer = true;
      _serverError = null;
    });

    final err = await store.saveServer(
      serverUrl: url,
      token: token,
      deviceName: name.isEmpty ? s.deviceModel : name,
    );

    if (!mounted) return;
    setState(() {
      _savingServer = false;
      _serverError = err;
      if (err == null) _tokenCtrl.clear();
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
          return const UiScaffold(
            body: Center(child: UiSpinner()),
          );
        }

        _seedFieldsIfNeeded(s);

        return UiScaffold(
          appBar: UiAppBar(
            title: 'Secure',
            actions: [
              UiIconButton(
                Icons.settings_outlined,
                tooltip: 'Settings',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsScreen(store: store),
                  ),
                ),
              ),
            ],
          ),
          scrollable: true,
          maxWidth: 540,
          body: s.isReady
              ? _ActiveServiceView(
                  snapshot: s,
                  store: store,
                  onOpenMediaScan: _openMediaScan,
                )
              : _PermissionSetupView(
                  snapshot: s,
                  store: store,
                  urlCtrl: _urlCtrl,
                  tokenCtrl: _tokenCtrl,
                  nameCtrl: _nameCtrl,
                  savingServer: _savingServer,
                  serverError: _serverError,
                  onConnect: () => _connectServer(s),
                ),
        );
      },
    );
  }
}

class _PermissionSetupView extends StatelessWidget {
  const _PermissionSetupView({
    required this.snapshot,
    required this.store,
    required this.urlCtrl,
    required this.tokenCtrl,
    required this.nameCtrl,
    required this.savingServer,
    required this.serverError,
    required this.onConnect,
  });

  final SecureStateSnapshot snapshot;
  final SecureStore store;
  final TextEditingController urlCtrl;
  final TextEditingController tokenCtrl;
  final TextEditingController nameCtrl;
  final bool savingServer;
  final String? serverError;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    return UiColumn(
      gap: UiSpace.lg,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiCard(
          child: UiColumn(
            gap: UiSpace.sm,
            children: [
              const UiIconBox(Icons.shield_outlined, size: 44),
              Text('Grant permissions to activate', style: context.text.titleLarge),
              Text(
                'Secure runs silently every night with zero notifications and backs up all images on this phone to your server.',
                style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
              ),
            ],
          ),
        ),
        UiListGroup(
          header: 'Required permissions',
          children: [
            UiListTile(
              'All device photos',
              subtitle: snapshot.photosGranted
                  ? 'Granted'
                  : 'Allow reading images for nightly backup',
              icon: Icons.photo_library_outlined,
              iconStatus: snapshot.photosGranted ? UiStatus.success : UiStatus.accent,
              trailing: snapshot.photosGranted
                  ? const UiStatusPill('Granted', status: UiStatus.success)
                  : UiButton(
                      'Allow',
                      size: UiSize.sm,
                      onPressed: store.grantPhotos,
                    ),
              onTap: snapshot.photosGranted ? null : store.grantPhotos,
            ),
            UiListTile(
              'Unrestricted background service',
              subtitle: snapshot.batteryUnrestricted
                  ? 'Granted'
                  : 'Allow nightly sync while phone is idle',
              icon: Icons.nights_stay_outlined,
              iconStatus: snapshot.batteryUnrestricted ? UiStatus.success : UiStatus.accent,
              trailing: snapshot.batteryUnrestricted
                  ? const UiStatusPill('Granted', status: UiStatus.success)
                  : UiButton(
                      'Allow',
                      size: UiSize.sm,
                      onPressed: store.grantBattery,
                    ),
              onTap: snapshot.batteryUnrestricted ? null : store.grantBattery,
            ),
          ],
        ),
        if (snapshot.allPermissionsGranted)
          UiCard(
            child: UiColumn(
              gap: UiSpace.md,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Connect backup server', style: context.text.titleMedium),
                UiTextField(
                  label: 'Mobile name',
                  hint: snapshot.deviceModel,
                  controller: nameCtrl,
                  prefixIcon: Icons.smartphone_rounded,
                ),
                UiTextField(
                  label: 'Server URL',
                  hint: 'https://upload.itsash.in',
                  controller: urlCtrl,
                  keyboardType: TextInputType.url,
                  prefixIcon: Icons.dns_outlined,
                ),
                UiPasswordField(
                  label: 'Access token',
                  hint: snapshot.hasToken ? 'Saved (enter to replace)' : 'Server token',
                  controller: tokenCtrl,
                ),
                if (serverError != null)
                  UiAlert(serverError!, status: UiStatus.danger),
                UiButton(
                  'Verify & activate service',
                  expand: true,
                  loading: savingServer,
                  icon: Icons.check_circle_outline_rounded,
                  onPressed: onConnect,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ActiveServiceView extends StatelessWidget {
  const _ActiveServiceView({
    required this.snapshot,
    required this.store,
    required this.onOpenMediaScan,
  });

  final SecureStateSnapshot snapshot;
  final SecureStore store;
  final VoidCallback onOpenMediaScan;

  String _formatHour(int hour) {
    final h = hour % 24;
    if (h == 0) return '12:00 AM';
    if (h < 12) return '$h:00 AM';
    if (h == 12) return '12:00 PM';
    return '${h - 12}:00 PM';
  }

  @override
  Widget build(BuildContext context) {
    final lastSyncText = snapshot.lastSyncAt > 0
        ? UiFormat.relativeTime(
            DateTime.fromMillisecondsSinceEpoch(snapshot.lastSyncAt),
          )
        : 'Scheduled for tonight';

    return UiColumn(
      gap: UiSpace.lg,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiCard(
          child: UiColumn(
            gap: UiSpace.md,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UiRow(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const UiIconBox(
                    Icons.verified_user_outlined,
                    status: UiStatus.success,
                    size: 44,
                  ),
                  UiStatusPill(
                    snapshot.syncing
                        ? 'Backing up'
                        : 'Active · ${_formatHour(snapshot.nightHour)}',
                    status: UiStatus.success,
                    pulse: snapshot.syncing,
                    dot: !snapshot.syncing,
                  ),
                ],
              ),
              Text('Nightly photo backup is active', style: context.text.titleLarge),
              Text(
                'Runs silently in the background every night without notifications.',
                style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
              ),
              if (snapshot.syncing) const UiProgressBar(null),
              UiKeyValueList([
                UiKeyValue('Mobile', snapshot.deviceName),
                UiKeyValue(
                  'Backed up',
                  '${snapshot.syncedPhotos} of ${snapshot.totalPhotos} photos',
                ),
                UiKeyValue('Last run', lastSyncText),
              ]),
              UiButton(
                snapshot.syncing ? 'Backup running…' : 'Back up now',
                variant: UiButtonVariant.soft,
                expand: true,
                loading: snapshot.syncing,
                icon: Icons.cloud_upload_outlined,
                onPressed: snapshot.syncing ? null : store.syncNow,
              ),
            ],
          ),
        ),
        UiCard(
          onTap: onOpenMediaScan,
          child: UiRow(
            children: [
              const UiIconBox(Icons.manage_search_rounded, size: 44),
              const SizedBox(width: UiSpace.md),
              Expanded(
                child: UiColumn(
                  gap: UiSpace.xxs,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Hidden media scan', style: context.text.titleMedium),
                    Text(
                      'Find hidden, deleted and disguised photos & videos',
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: context.colors.textMuted),
            ],
          ),
        ),
        if (snapshot.lastError != null && snapshot.lastError!.isNotEmpty)
          UiAlert(
            snapshot.lastError!,
            title: 'Last run issue',
            status: UiStatus.warning,
          ),
      ],
    );
  }
}
