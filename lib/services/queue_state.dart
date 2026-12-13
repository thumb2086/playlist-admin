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
}
