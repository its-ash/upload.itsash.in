import 'package:flutter/foundation.dart';

import 'secure_platform.dart';

/// Filter chips over a scan result.
enum ScanFilter { all, hidden, trashed, appHidden, renamed, unindexed, videos }

/// Drives the hidden/deleted media scan: permission gate, running state,
/// results, filters and selection. Views listen to it.
class MediaScanController extends ChangeNotifier {
  MediaScanController({required SecurePlatform platform}) : _platform = platform;

  final SecurePlatform _platform;

  MediaScanResult _result = const MediaScanResult(items: []);
  List<DiscoveredMedia> _items = const [];
  Set<String> _selected = {};
  Set<ScanFilter> _filters = {ScanFilter.all};
  bool _scanning = false;
  bool? _access;
  String? _error;
  int _recovered = -1;
  bool _recovering = false;

  MediaScanResult get result => _result;
  List<DiscoveredMedia> get items => _items;
  Set<ScanFilter> get filters => Set.unmodifiable(_filters);
  bool get scanning => _scanning;
  bool get recovering => _recovering;

  /// Null until first checked: unknown.
  bool? get access => _access;

  String? get error => _error;

  /// Files the user picked (paths). Null selection = nothing picked yet.
  Set<String> get selected => Set.unmodifiable(_selected);

  bool isSelected(DiscoveredMedia m) => _selected.contains(m.path);

  int get selectedCount => _selected.length;

  /// -1 = not run yet this session.
  int get recovered => _recovered;

  bool get hasResult => _items.isNotEmpty || _error != null || _recovered >= 0;

  /// Items after the active [filters].
  List<DiscoveredMedia> get visible {
    if (_filters.isEmpty || _filters.contains(ScanFilter.all)) return _items;
    return _items.where((m) {
      if (_filters.contains(ScanFilter.videos) && m.kind == 'video') return true;
      for (final f in _filters) {
        switch (f) {
          case ScanFilter.hidden:
            if (m.reason == MediaReason.hidden) return true;
          case ScanFilter.trashed:
            if (m.reason == MediaReason.trashed) return true;
          case ScanFilter.appHidden:
            if (m.reason == MediaReason.appHidden) return true;
          case ScanFilter.renamed:
            if (m.reason == MediaReason.renamed) return true;
          case ScanFilter.unindexed:
            if (m.reason == MediaReason.unindexed) return true;
          case ScanFilter.videos:
          case ScanFilter.all:
            break;
        }
      }
      return false;
    }).toList();
  }

  bool get isEveryVisibleSelected =>
      visible.isNotEmpty && visible.every((m) => _selected.contains(m.path));

  int countByReason(MediaReason reason) =>
      _items.where((m) => m.reason == reason).length;

  int get videoCount => _items.where((m) => m.kind == 'video').length;

  int get imageCount => _items.where((m) => m.kind == 'image').length;

  int totalBytes() => _items.fold(0, (sum, m) => sum + m.sizeBytes);

  int selectedBytes() =>
      _items
          .where((m) => _selected.contains(m.path))
          .fold(0, (sum, m) => sum + m.sizeBytes);

  Future<void> refreshAccess() async {
    try {
      _access = await _platform.getMediaScanAccess();
    } catch (_) {
      _access = false;
    }
    notifyListeners();
  }

  Future<void> requestAccess() async {
    await _platform.requestMediaScanAccess();
    // Coming back from system settings re-checks on resume; also re-check now.
    await refreshAccess();
  }

  void toggleFilter(ScanFilter f) {
    final next = {..._filters};
    if (!next.remove(f)) {
      next.add(f);
      if (f == ScanFilter.all) {
        next
          ..clear()
          ..add(ScanFilter.all);
      } else {
        next.remove(ScanFilter.all);
      }
    }
    // No explicit filter left: fall back to all.
    _filters = next.isEmpty ? {ScanFilter.all} : next;
    notifyListeners();
  }

  /// Full set replace, used by [UiFilterChips]-style multi-select UIs.
  void setFilters(Set<ScanFilter> next) {
    if (next.isEmpty) next = {ScanFilter.all};
    if (next.length > 1) next.remove(ScanFilter.all);
    _filters = next;
    notifyListeners();
  }

  void clearFilters() {
    _filters = {ScanFilter.all};
    notifyListeners();
  }

  void toggle(DiscoveredMedia m) {
    final next = {..._selected};
    if (!next.remove(m.path)) next.add(m.path);
    _selected = next;
    notifyListeners();
  }

  void selectAllVisible() {
    _selected = {..._selected, for (final m in visible) m.path};
    notifyListeners();
  }

  void clearSelection() {
    _selected = {};
    notifyListeners();
  }

  Future<void> scan() async {
    if (_scanning) return;
    _scanning = true;
    _error = null;
    _selected = {};
    _recovered = -1;
    notifyListeners();

    try {
      final r = await _platform.startMediaScan();
      _result = r;
      _items = _sort(r.items);
      _error = r.error;
    } catch (e) {
      _error = 'Scan failed: $e';
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  /// Copies the picked files back into the gallery. Returns how many were
  /// restored; null when nothing was picked or a scan is still running.
  Future<int?> recoverSelected() async {
    final paths = _selected.toList();
    if (paths.isEmpty || _scanning || _recovering) return null;
    _recovering = true;
    notifyListeners();
    try {
      final n = await _platform.recoverMedia(paths);
      _recovered = n < 0 ? 0 : n;
      // Drop whatever was recovered from the list.
      final ok = n > 0 ? _selected : <String>{};
      _items = _items.where((m) => !ok.contains(m.path)).toList();
      _result = MediaScanResult(items: _items, error: _result.error);
      _selected = {};
      return _recovered;
    } catch (e) {
      _error = 'Recovery failed: $e';
      return 0;
    } finally {
      _recovering = false;
      notifyListeners();
    }
  }

  /// Newest first; images before videos within the same time is not
  /// important, but trashed files keep their discovery reason visible.
  static List<DiscoveredMedia> _sort(List<DiscoveredMedia> items) {
    final sorted = [...items];
    sorted.sort((a, b) {
      final byTime = b.dateModifiedMs.compareTo(a.dateModifiedMs);
      if (byTime != 0) return byTime;
      return a.path.compareTo(b.path);
    });
    return sorted;
  }
}
