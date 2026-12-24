import 'dart:io';

import 'package:flutter/foundation.dart';

import 'config_service.dart';
import 'fs_paths.dart';
import 'json_cache_store.dart';

/// R4 搜尋歷史：存 `<basePath>/data/search_history.json`（JsonCacheStore）。
/// JsonCacheStore 頂層只收 Map，字串陣列包在 `queries` 鍵下：
/// `{"queries": ["最新", "次新", ...]}`，最新在前、上限 [maxEntries] 筆。
/// 純函式（mergeHistory／suggestions／removeOne）與服務分離，可直接單測。
const int kSearchHistoryLimit = 20;

/// 合併新查詢進歷史：新查詢移到首位（已存在則移位去重）、截斷到 [limit]。
/// 空／純空白查詢不加，回傳原清單複本。
List<String> mergeHistory(List<String> old, String query,
    {int limit = kSearchHistoryLimit}) {
  final q = query.trim();
  final list = List<String>.of(old);
  if (q.isEmpty || limit <= 0) return list;
  list.removeWhere((e) => e == q);
  list.insert(0, q);
  if (list.length > limit) list.removeRange(limit, list.length);
  return list;
}

/// 前綴自動完成建議：不分大小寫前綴匹配；歷史優先於別名；
/// 同字串（不分大小寫）去重；上限 [max] 筆。空前綴回空（畫面不渲染）。
List<String> suggestions(
    String prefix, List<String> history, Iterable<String> aliases,
    {int max = 8}) {
  final p = prefix.trim().toLowerCase();
  if (p.isEmpty || max <= 0) return const [];
  final out = <String>[];
  void tryAdd(String raw) {
    final s = raw.trim();
    if (s.isEmpty || !s.toLowerCase().startsWith(p)) return;
    if (out.any((e) => e.toLowerCase() == s.toLowerCase())) return;
    out.add(s);
  }

  for (final h in history) {
    if (out.length >= max) return out;
    tryAdd(h);
  }
  for (final a in aliases) {
    if (out.length >= max) return out;
    tryAdd(a);
  }
  return out;
}

/// 移除單筆歷史（比對用 trim 後字串；未命中回傳原清單複本）。
List<String> removeOne(List<String> history, String q) {
  final t = q.trim();
  return history.where((e) => e.trim() != t).toList();
}

/// 搜尋歷史服務：載入／新增（合併後即存）／移除單筆／清空。
/// ChangeNotifier：畫面的「最近搜尋」chips 用 ListenableBuilder 監聽。
class SearchHistoryService extends ChangeNotifier {
  /// 測試用：注入 basePath（不碰 ConfigService，可指到 temp 目錄）。
  SearchHistoryService({String? basePath}) : _basePathOverride = basePath;

  static SearchHistoryService? _instance;

  /// 全域單例：basePath 跟隨 ConfigService（每次存取前重讀，路徑隨設定變動）。
  static SearchHistoryService get instance =>
      _instance ??= SearchHistoryService();

  static const int maxEntries = kSearchHistoryLimit;

  final String? _basePathOverride;

  /// JsonCacheStore：FileLock＋同目錄 tmp 原子改名；file 在 load/save 前更新。
  final JsonCacheStore _store = JsonCacheStore(file: File('search_history.json'));

  List<String> _history = [];
  bool _loaded = false;

  /// 目前歷史（最新在前）。回傳不可修改清單，改動一律走 add/remove/clear。
  List<String> get history => List.unmodifiable(_history);

  String get _historyFile {
    final base = _basePathOverride ?? ConfigService.instance.config.basePath;
    return joinPath(joinPath(base, 'data'), 'search_history.json');
  }

  /// 載入歷史（冪等；reload=true 強制重讀磁碟）。缺檔／壞檔回空清單。
  Future<List<String>> load({bool reload = false}) async {
    _store.file = File(_historyFile);
    final map = await _store.load(reload: reload);
    final raw = map['queries'];
    final list = raw is List
        ? raw
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : <String>[];
    if (list.length > maxEntries) list.removeRange(maxEntries, list.length);
    _history = list;
    _loaded = true;
    notifyListeners();
    return history;
  }

  /// 記一筆搜尋（合併後即存）。空／純空白不加；與首位重複不重寫檔。
  Future<void> add(String query) async {
    if (!_loaded) await load();
    final next = mergeHistory(_history, query, limit: maxEntries);
    if (listEquals(next, _history)) return;
    _history = next;
    notifyListeners();
    await _persist();
  }

  /// 移除單筆（chips 上的小 X）。
  Future<void> remove(String q) async {
    if (!_loaded) await load();
    final next = removeOne(_history, q);
    if (next.length == _history.length) return;
    _history = next;
    notifyListeners();
    await _persist();
  }

  /// 清空全部（「全部清除」）。
  Future<void> clear() async {
    if (!_loaded) await load();
    if (_history.isEmpty) return;
    _history = [];
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    _store.file = File(_historyFile);
    await _store.save({'queries': _history});
  }
}
