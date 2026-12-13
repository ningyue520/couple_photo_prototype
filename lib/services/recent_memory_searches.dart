part of 'media_import_service.dart';

/// Serialize submissions and privacy clears so a late write cannot undo a clear.
abstract final class RecentMemorySearches {
  static final terms = ValueNotifier<List<String>>(const []);
  static Future<void> _pending = Future.value();

  static Future<void> load() => _update();
  static Future<void> clear() => _update(clear: true);

  static Future<void> submit(String raw) {
    final term = raw.trim();
    if (term.isEmpty || term.length > 80) return Future.value();
    return _update(term: term);
  }

  static Future<void> _update({String? term, bool clear = false}) {
    if (!Platform.isAndroid) {
      if (clear) terms.value = const [];
      if (term != null) {
        terms.value = List.unmodifiable({term, ...terms.value}.take(5));
      }
      return Future.value();
    }
    return _pending = _pending.then((_) async {
      if (clear) terms.value = const [];
      try {
        final export = await MediaImportService.instance
            .resolveExportCacheDirectory();
        // A sibling of the export directory cannot be shared by FileProvider.
        final file = File('${export.parent.path}/memory_search.json');
        if (clear) {
          if (await file.exists()) await file.delete();
          return;
        }
        List<String> previous = const [];
        if (await file.exists() && await file.length() <= 4096) {
          final data = jsonDecode(await file.readAsString());
          if (data is List) {
            previous = data
                .whereType<String>()
                .where((s) => s.trim().isNotEmpty && s.length <= 80)
                .take(5)
                .toList();
          }
        }
        terms.value = List.unmodifiable({?term, ...previous}.take(5));
        if (term != null) {
          await file.writeAsString(jsonEncode(terms.value), flush: true);
        }
      } catch (_) {
        // A missing or corrupt optional cache never blocks search or unlocking.
        terms.value = const [];
      }
    });
  }
}
