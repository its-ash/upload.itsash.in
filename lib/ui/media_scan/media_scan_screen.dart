import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../../core/media_scan_controller.dart';
import '../../core/secure_platform.dart';

/// Full-screen hidden / deleted media scan: access gate, progress, summary
/// cards, filter chips and the result list with select + restore.
class MediaScanScreen extends StatefulWidget {
  const MediaScanScreen({super.key, required this.controller});

  final MediaScanController controller;

  @override
  State<MediaScanScreen> createState() => _MediaScanScreenState();
}

class _MediaScanScreenState extends State<MediaScanScreen>
    with WidgetsBindingObserver {
  MediaScanController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.refreshAccess();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from the system "All files access" page re-checks.
    if (state == AppLifecycleState.resumed) c.refreshAccess();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final hasResults = c.items.isNotEmpty || c.error != null;
        return UiScaffold.slivers(
          gap: UiSpace.md,
          appBar: UiAppBar(
            title: 'Hidden media scan',
            actions: [
              UiIconButton(
                Icons.select_all_rounded,
                tooltip: c.isEveryVisibleSelected ? 'Clear selection' : 'Select all',
                onPressed: c.scanning || c.visible.isEmpty
                    ? null
                    : c.isEveryVisibleSelected
                        ? c.clearSelection
                        : c.selectAllVisible,
              ),
            ],
          ),
          bottomBar: c.selectedCount > 0
              ? UiBottomBar(
                  children: [
                    UiButton(
                      'Restore ${c.selectedCount}',
                      icon: Icons.restore_rounded,
                      loading: c.recovering,
                      onPressed: () => _confirmRestore(),
                    ),
                    UiButton(
                      'Clear',
                      variant: UiButtonVariant.soft,
                      onPressed: c.recovering ? null : c.clearSelection,
                    ),
                  ],
                )
              : null,
          slivers: [
            if (c.access == false)
              SliverToBoxAdapter(child: _AccessGate(onAllow: () => c.requestAccess()))
            else ...[
              SliverToBoxAdapter(child: _ScanCard(started: c.hasResult, onStart: c.scan)),
              if (c.scanning)
                const SliverToBoxAdapter(
                  child: UiCard(
                    child: UiColumn(
                      gap: UiSpace.md,
                      children: [
                        UiProgressBar.indeterminate(label: 'Scanning storage'),
                        Text(
                          'Walking every folder on shared storage and matching '
                          'file headers against photo / video signatures. '
                          'A large phone takes a minute or two.',
                        ),
                      ],
                    ),
                  ),
                ),
              if (c.error != null)
                SliverToBoxAdapter(
                  child: UiAlert(c.error!, title: 'Scan issue', status: UiStatus.warning),
                ),
              if (!c.scanning && hasResults) ...[
                SliverToBoxAdapter(child: _Summary(controller: c)),
                SliverToBoxAdapter(
                  child: UiFilterChips<ScanFilter>(
                    scrollable: true,
                    options: const [
                      UiChoice(ScanFilter.all, 'All'),
                      UiChoice(ScanFilter.hidden, 'Hidden'),
                      UiChoice(ScanFilter.trashed, 'Deleted'),
                      UiChoice(ScanFilter.appHidden, 'App data'),
                      UiChoice(ScanFilter.renamed, 'Renamed'),
                      UiChoice(ScanFilter.unindexed, 'Unindexed'),
                      UiChoice(ScanFilter.videos, 'Videos'),
                    ],
                    values: c.filters,
                    onChanged: (next) => c.setFilters(next),
                  ),
                ),
                if (c.visible.isEmpty)
                  const SliverToBoxAdapter(
                    child: UiEmptyState(
                      compact: true,
                      icon: Icons.filter_alt_off_outlined,
                      title: 'No files match these filters',
                    ),
                  )
                else
                  UiSliverListGroup(
                    itemCount: c.visible.length,
                    itemBuilder: (context, i) {
                      final m = c.visible[i];
                      return UiCheckboxTile(
                        m.name,
                        value: c.isSelected(m),
                        onChanged: (_) => c.toggle(m),
                        subtitle: describe(m),
                      );
                    },
                  ),
              ] else if (!c.scanning)
                const SliverToBoxAdapter(
                  child: UiEmptyState(
                    icon: Icons.folder_off_outlined,
                    title: 'Nothing to report yet',
                    message:
                        'Run a scan to look for photos and videos the gallery does '
                        'not show: vault folders, app-private media, trash '
                        'leftovers and misnamed files.',
                  ),
                ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _confirmRestore() async {
    final ok = await UiDialog.confirm(
      context,
      title: 'Restore to gallery?',
      message:
          'Each selected file is copied into Pictures/Secure Recovered '
          '(videos: Movies/Secure Recovered) with the extension its signature '
          'says it has. Nothing is deleted from where it was found.',
      confirmLabel: 'Restore',
    );
    if (ok != true) return;
    final n = await c.recoverSelected();
    if (!mounted || n == null) return;
    context.showToast(
      n > 0 ? 'Restored $n file${n == 1 ? '' : 's'} to your gallery'
            : 'Nothing could be restored',
      status: n > 0 ? UiStatus.success : UiStatus.warning,
    );
  }

  /// One-line card description: reason · size · kind · source.
  static String describe(DiscoveredMedia m) {
    final kind = m.kind == 'video' ? 'video' : 'photo';
    final real = m.signatureExt.toUpperCase();
    final when = m.dateModifiedMs > 0
        ? UiFormat.relativeTime(DateTime.fromMillisecondsSinceEpoch(m.dateModifiedMs))
        : '';
    return [
      reasonLabel(m.reason),
      UiFormat.bytes(m.sizeBytes),
      '$kind · $real',
      if (m.sourceApp != null) m.sourceApp!,
      if (when.isNotEmpty) when,
      m.folder,
    ].join(' · ');
  }

  static String reasonLabel(MediaReason r) => switch (r) {
        MediaReason.hidden => 'Hidden',
        MediaReason.trashed => 'Deleted',
        MediaReason.appHidden => 'App data',
        MediaReason.renamed => 'Renamed',
        MediaReason.unindexed => 'Unindexed',
      };
}

class _AccessGate extends StatelessWidget {
  const _AccessGate({required this.onAllow});

  final VoidCallback onAllow;

  @override
  Widget build(BuildContext context) {
    return UiCard(
      child: UiColumn(
        gap: UiSpace.md,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiIconBox(Icons.folder_open_rounded, size: 44),
          Text('Allow all files access', style: context.text.titleLarge),
          Text(
            'The scan reads every folder on this phone — including dot-folders '
            'and app data the gallery never sees — to find hidden and deleted '
            'photos and videos. It only reads: nothing is moved or deleted.',
            style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
          ),
          UiButton(
            'Allow',
            expand: true,
            icon: Icons.folder_open_rounded,
            onPressed: onAllow,
          ),
        ],
      ),
    );
  }
}

class _ScanCard extends StatelessWidget {
  const _ScanCard({required this.started, required this.onStart});

  final bool started;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    return UiCard(
      child: UiColumn(
        gap: UiSpace.md,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiIconBox(Icons.radar_rounded, size: 44),
          Text('Hidden & deleted media', style: context.text.titleLarge),
          Text(
            'Signature scan for photos and videos other apps have hidden '
            '(vaults, WhatsApp, Telegram), renamed to .bin / .dat / no '
            'extension, or left behind in trash folders — plus anything the '
            'gallery index never picked up.',
            style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
          ),
          UiButton(
            started ? 'Scan again' : 'Start scan',
            icon: Icons.play_arrow_rounded,
            size: UiSize.lg,
            expand: true,
            onPressed: onStart,
          ),
        ],
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.controller});

  final MediaScanController controller;

  Widget _count(String label, int n, IconData icon, {UiStatus status = UiStatus.accent}) =>
      UiStatCard(label: label, value: '$n', icon: icon, iconStatus: status);

  @override
  Widget build(BuildContext context) {
    final m = controller;
    return UiColumn(
      gap: UiSpace.md,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiResponsiveGrid(
          minItemWidth: 150,
          maxColumns: 2,
          children: [
            _count('Found', m.items.length, Icons.inventory_2_outlined),
            _count(
              'Deleted',
              m.countByReason(MediaReason.trashed),
              Icons.delete_outline,
              status: UiStatus.warning,
            ),
          ],
        ),
        UiKeyValueList([
          UiKeyValue(
            'Breakdown',
            'Hidden ${m.countByReason(MediaReason.hidden)} · '
                'App data ${m.countByReason(MediaReason.appHidden)} · '
                'Renamed ${m.countByReason(MediaReason.renamed)} · '
                'Unindexed ${m.countByReason(MediaReason.unindexed)}',
          ),
          UiKeyValue('Videos', '${m.videoCount} of ${m.items.length}'),
          UiKeyValue('Total size', UiFormat.bytes(m.totalBytes())),
        ]),
      ],
    );
  }
}
