import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../core/secure_platform.dart';
import '../core/secure_store.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.store});

  final SecureStore store;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _nightHours = [
    UiOption(0, '12:00 AM'),
    UiOption(1, '1:00 AM'),
    UiOption(2, '2:00 AM'),
    UiOption(3, '3:00 AM'),
    UiOption(4, '4:00 AM'),
    UiOption(5, '5:00 AM'),
  ];

  SecureStore get store => widget.store;

  Future<void> _openServerSheet(SecureStateSnapshot s) async {
    final urlCtrl = TextEditingController(text: s.serverUrl);
    final nameCtrl = TextEditingController(
      text: s.deviceName.isNotEmpty ? s.deviceName : s.deviceModel,
    );
    final tokenCtrl = TextEditingController();
    String? errText;
    bool busy = false;

    await UiSheet.show<void>(
      context,
      title: 'Backup server',
      subtitle: 'Connect this mobile to your Secure Rust server',
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return UiColumn(
            gap: UiSpace.md,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UiTextField(
                label: 'Mobile name',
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
                hint: s.hasToken ? 'Leave blank to keep saved token' : 'Enter token',
                controller: tokenCtrl,
              ),
              if (errText != null) UiAlert(errText!, status: UiStatus.danger),
              UiButton(
                'Save & test connection',
                expand: true,
                loading: busy,
                onPressed: () async {
                  setSheetState(() {
                    busy = true;
                    errText = null;
                  });
                  final err = await store.saveServer(
                    serverUrl: urlCtrl.text.trim(),
                    token: tokenCtrl.text.trim(),
                    deviceName: nameCtrl.text.trim(),
                  );
                  if (!sheetCtx.mounted) return;
                  if (err != null) {
                    setSheetState(() {
                      busy = false;
                      errText = err;
                    });
                  } else {
                    Navigator.of(sheetCtx).pop();
                    if (mounted) {
                      context.showToast('Server settings updated', status: UiStatus.success);
                    }
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return UiScaffold(
      appBar: const UiAppBar(title: 'Settings'),
      scrollable: true,
      maxWidth: 540,
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final s = store.snapshot;
          if (s == null) return const Center(child: UiSpinner());

          return UiColumn(
            gap: UiSpace.lg,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UiListGroup(
                header: 'Server & device',
                children: [
                  UiListTile(
                    'Backup server',
                    subtitle: s.serverUrl.isEmpty ? 'Not configured' : s.serverUrl,
                    icon: Icons.dns_outlined,
                    chevron: true,
                    onTap: () => _openServerSheet(s),
                  ),
                  UiListTile(
                    'Mobile name',
                    subtitle: '${s.deviceName} (${s.deviceModel})',
                    icon: Icons.smartphone_rounded,
                    chevron: true,
                    onTap: () => _openServerSheet(s),
                  ),
                ],
              ),
              UiSection(
                title: 'Nightly schedule',
                child: UiColumn(
                  gap: UiSpace.md,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    UiSelect<int>(
                      label: 'Start time',
                      value: s.nightHour,
                      options: _nightHours,
                      prefixIcon: Icons.schedule_rounded,
                      onChanged: (v) => store.setSchedule(nightHour: v),
                    ),
                    UiListGroup(
                      children: [
                        UiSwitchTile(
                          'Wi-Fi only',
                          subtitle: 'Pause nightly backup while on mobile data',
                          icon: Icons.wifi_rounded,
                          value: s.wifiOnly,
                          onChanged: (v) => store.setSchedule(wifiOnly: v),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const UiAppearanceSection(),
              const UiUpdateSection(storeId: 'secure', repo: 'upload.itsash.in'),
            ],
          );
        },
      ),
    );
  }
}
