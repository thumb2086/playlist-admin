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
