import 'dart:math';

import '../models/playlist_item.dart';

/// R15 重複播放模式：off＝播完佇列就停、all＝重複全部（預設＝舊行為，
/// 向後相容）、one＝單曲重複。
enum RepeatMode { off, all, one }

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
  /// R15 重複播放模式（預設 all＝舊行為：永遠繞圈）。
  RepeatMode repeatMode = RepeatMode.all;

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

  /// R15：實例版吃 [repeatMode]（與舊行為的差異只在 off／one 兩態）。
  /// - one：重播同曲（回 [index]；index<0 回 0，與靜態版 current=-1→0 對齊）
  /// - all：沿用 [QueueState.nextIndex] 繞圈（＝舊行為）
  /// - off：播到盡頭回 **-1**＝沒有下一首（呼叫端停止）——非 shuffle 的
  ///   尾曲、或 shuffle 序（shuffleOrder）的最後一首；shuffle 空 order
  ///   退回順序語意；index 不在序中視為序開頭（回 first）。
  /// [overrideMode]：手動「下一首」在 one 模式想前進時傳 all
  /// （自然播完不帶＝重播同曲）。
  int nextIndex({RepeatMode? overrideMode}) {
    final mode = overrideMode ?? repeatMode;
    if (paths.isEmpty) return -1;
    switch (mode) {
      case RepeatMode.one:
        return index >= 0 ? index : 0;
      case RepeatMode.off:
        if (shuffle && shuffleOrder.isNotEmpty) {
          final pos = shuffleOrder.indexOf(index);
          if (pos < 0) return shuffleOrder.first;
          return pos + 1 < shuffleOrder.length ? shuffleOrder[pos + 1] : -1;
        }
        return index + 1 < paths.length ? index + 1 : -1;
      case RepeatMode.all:
        return QueueState.nextIndex(
            current: index,
            length: paths.length,
            shuffle: shuffle,
            shuffleOrder: shuffle ? shuffleOrder : const []);
    }
  }

  int previousIndex() => QueueState.previousIndex(
      current: index, length: paths.length, shuffle: shuffle, shuffleOrder: shuffleOrder);

  // ── R12 佇列手動排序＋「播放下一首」──

  /// 排序版號：每次成功 [move] 遞增（不序列化，純執行期）。
  /// PlayerController 把它併進形狀簽章：互換「非目前曲」兩列時
  /// length/index/shuffle/title0 全都不變，沒有這個版號，
  /// 排序變化會躲過 R1 的 debounce 存檔（重開就退回舊順序）。
  int revision = 0;

  /// 手動搬移一列。
  ///
  /// [from]/[to] 直接吃 Flutter `ReorderableListView.onReorder` 的原始
  /// 引數（往下拖不必先減一）：`to == length` 代表收到最尾端；
  /// 實際落點＝移除 [from] 之後插到 `from < to ? to - 1 : to`。
  ///
  /// 同步調整 [index]，讓「下一首」跟著新順序走：
  /// - 搬的正是目前曲 → index 跟著搬到新位置；
  /// - 由前往後搬、跨越目前曲 → index −1；由後往前搬、跨越 → index +1；
  /// - 其餘（沒越過目前曲）→ index 不變。
  ///
  /// shuffle 開啟（v1 從嚴：shuffleOrder 是排列，手動排序與其互動語意
  /// 不清，留 v2 思考）、越界、原地（含 `to == from + 1` 的放回自己
  /// 下一格）→ 不動任何狀態，回 false。
  bool move(int from, int to) {
    if (shuffle) return false;
    final n = paths.length;
    if (from < 0 || from >= n || to < 0 || to > n) return false;
    final at = from < to ? to - 1 : to; // 移除 from 之後的實際插入位置
    if (at == from) return false; // 原地／放回：no-op
    final path = paths.removeAt(from);
    paths.insert(at, path);
    // titles/items 可能短於 paths（addToQueue 沒 item 就不加）：
    // 有對應項就跟著搬（插入位置 clamp 到清單尾），缺項照舊跳過。
    if (from < titles.length) {
      final t = titles.removeAt(from);
      titles.insert(at < titles.length ? at : titles.length, t);
    }
    if (from < items.length) {
      final it = items.removeAt(from);
      items.insert(at < items.length ? at : items.length, it);
    }
    if (index == from) {
      index = at; // 搬的正是目前曲：跟著走
    } else if (index >= 0) {
      var ci = index > from ? index - 1 : index; // 移除後目前曲的位置
      if (at <= ci) ci += 1; // 插入點在目前曲之前（含同格）→ 目前曲右移
      index = ci;
    }
    revision++;
    return true;
  }

  /// 「播放下一首」的搬移目標：配 [move] 的 onReorder 原始索引語意回
  /// [index] + 1——搬過去後該列正好緊跟在目前曲後面
  /// （[target] 就是目前曲時 [move] 會自然 no-op）。
  /// 目前曲已是尾首 → clamp 到 [paths] 長度（插到移除後的尾端）。
  /// 沒有正在播放曲（index < 0）→ 回 [target] 本身（維持原地）。
  int playNextIndex(int target) {
    if (index < 0) return target;
    final to = index + 1;
    return to > paths.length ? paths.length : to;
  }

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
      'repeatMode': repeatMode.name, // R15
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
    // R15 repeatMode：缺欄（舊存檔）／壞值一律回 all（＝舊行為，向後相容）。
    final rawRepeat = json['repeatMode'];
    if (rawRepeat is String) {
      for (final m in RepeatMode.values) {
        if (m.name == rawRepeat) {
          q.repeatMode = m;
          break;
        }
      }
    }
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
