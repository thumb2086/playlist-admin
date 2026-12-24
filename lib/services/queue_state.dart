import 'dart:math';

import '../models/playlist_item.dart';

/// 佇列索引純邏輯（對應 Spotube AudioPlayerQueue 的索引策略）。
/// 只算「下一/上一首是第幾首」，不持有狀態、不產生副作用（重洗由呼叫端決定）。
class QueueState {
  static int nextIndex({
    required int current,
    required int length,
    required bool shuffle,
    required List<int> shuffleOrder,
  }) {
    if (length <= 0) return -1;
    if (shuffle && shuffleOrder.isNotEmpty) {
      final pos = shuffleOrder.indexOf(current);
      return shuffleOrder[(pos + 1) % shuffleOrder.length];
    }
    return (current + 1) % length;
  }

  static int previousIndex({
    required int current,
    required int length,
    required bool shuffle,
    required List<int> shuffleOrder,
  }) {
    if (length <= 0) return -1;
    if (shuffle && shuffleOrder.isNotEmpty) {
      final pos = shuffleOrder.indexOf(current);
      return shuffleOrder[
          (pos - 1 + shuffleOrder.length) % shuffleOrder.length];
    }
    return (current - 1 + length) % length;
  }
}

/// 佇列狀態實體（Phase 3-2）：PlayerController 持有它，對外 API 不變。
class QueueStateData {
  final List<String> paths = [];
  final List<String> titles = [];
  final List<PlaylistItem> items = [];
  int index = -1;
  bool shuffle = false;
  List<int> shuffleOrder = [];

  bool get isEmpty => paths.isEmpty;
  int get length => paths.length;

  void clear() {
    paths.clear();
    titles.clear();
    items.clear();
    index = -1;
    shuffleOrder = [];
  }

  void setAll(List<String> newPaths,
      {List<String>? newTitles,
      List<PlaylistItem>? newItems,
      int startIndex = 0}) {
    paths
      ..clear()
      ..addAll(newPaths);
    titles
      ..clear()
      ..addAll(newTitles ?? const []);
    items
      ..clear()
      ..addAll(newItems ?? const []);
    index = startIndex;
    if (shuffle) rebuildShuffleOrder();
  }

  void rebuildShuffleOrder() {
    shuffleOrder = List<int>.generate(paths.length, (i) => i);
    final rng = Random();
    for (int i = shuffleOrder.length - 1; i > 0; i--) {
      final j = rng.nextInt(i + 1);
      final tmp = shuffleOrder[i];
      shuffleOrder[i] = shuffleOrder[j];
      shuffleOrder[j] = tmp;
    }
    // 確保不在開頭就重複目前曲目。
    if (shuffleOrder.isNotEmpty &&
        index >= 0 &&
        shuffleOrder.first == index &&
        shuffleOrder.length > 1) {
      final swap = shuffleOrder[1];
      shuffleOrder[1] = shuffleOrder.first;
      shuffleOrder.first = swap;
    }
  }

  int nextIndex() => QueueState.nextIndex(
      current: index, length: paths.length, shuffle: shuffle, shuffleOrder: shuffleOrder);

  int previousIndex() => QueueState.previousIndex(
      current: index, length: paths.length, shuffle: shuffle, shuffleOrder: shuffleOrder);

  // ── R1 佇列持久化：JSON 序列化（純函式，可單測）──

  /// 序列化：titles／items 一律對齊 paths 長度——
  /// titles 不足補 ''、多餘截斷（addToQueue 的 title fallback 會造成長度差）；
  /// items 不足補 null、多餘截斷（items 只在有 item 時加入，本就可短於 paths）。
  Map<String, dynamic> toJson() {
    final outTitles = List<String>.generate(
        paths.length, (i) => i < titles.length ? titles[i] : '');
    final outItems = List<Object?>.generate(
        paths.length, (i) => i < items.length ? items[i].toJson() : null);
    return <String, dynamic>{
      'paths': List<String>.of(paths),
      'titles': outTitles,
      'items': outItems,
      'index': index,
      'shuffle': shuffle,
      'shuffleOrder': List<int>.of(shuffleOrder),
    };
  }

  /// 還原：壞資料（型別不對／長度對不上／index 越界→clamp 或 -1）
  /// 一律吸收、不丟例外。paths 空／缺 → 回空實體（呼叫端視同「無存檔」）。
  static QueueStateData fromJson(Map<dynamic, dynamic> json) {
    final q = QueueStateData();
    final rawPaths = json['paths'];
    if (rawPaths is! List) return q;
    for (final p in rawPaths) {
      if (p is! String) break; // 壞路徑起即截斷：後續 titles/items 對齊不可信
      q.paths.add(p);
    }
    if (q.paths.isEmpty) return q;
    // titles 對齊 paths：不足補 ''，非字串視同缺。
    final rawTitles = json['titles'];
    final titlesList = rawTitles is List ? rawTitles : const [];
    for (var i = 0; i < q.paths.length; i++) {
      q.titles.add(
          i < titlesList.length && titlesList[i] is String
              ? titlesList[i] as String
              : '');
    }
    // items 逐筆還原：null／壞筆跳過（與記憶體模型一致：items 可短於 paths）。
    final rawItems = json['items'];
    final itemsList = rawItems is List ? rawItems : const [];
    final itemCount = itemsList.length < q.paths.length
        ? itemsList.length
        : q.paths.length;
    for (var i = 0; i < itemCount; i++) {
      final e = itemsList[i];
      if (e is Map) {
        final item = PlaylistItem.fromJson(e);
        if (item != null) q.items.add(item);
      }
    }
    // index clamp：越界收進 [−1, len−1]。
    final rawIdx = json['index'];
    final idx = rawIdx is num ? rawIdx.toInt() : -1;
    q.index = idx < -1 || q.paths.isEmpty
        ? -1
        : (idx >= q.paths.length ? q.paths.length - 1 : idx);
    q.shuffle = json['shuffle'] == true;
    // shuffleOrder 僅收合法索引；洗牌邏輯由 setAll／rebuildShuffleOrder 重建。
    final rawOrder = json['shuffleOrder'];
    if (rawOrder is List) {
      for (final o in rawOrder) {
        if (o is int && o >= 0 && o < q.paths.length) q.shuffleOrder.add(o);
      }
    }
    return q;
  }
}
