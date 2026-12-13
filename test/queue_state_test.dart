import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/queue_state.dart';

void main() {
  group('nextIndex', () {
    test('sequential advances and wraps', () {
      expect(QueueState.nextIndex(current: 0, length: 3, shuffle: false, shuffleOrder: const []), 1);
      expect(QueueState.nextIndex(current: 2, length: 3, shuffle: false, shuffleOrder: const []), 0);
      expect(QueueState.nextIndex(current: -1, length: 3, shuffle: false, shuffleOrder: const []), 0);
    });
    test('shuffle follows order and wraps', () {
      const order = [2, 0, 1];
      expect(QueueState.nextIndex(current: 2, length: 3, shuffle: true, shuffleOrder: order), 0);
      expect(QueueState.nextIndex(current: 1, length: 3, shuffle: true, shuffleOrder: order), 2);
    });
    test('empty queue returns -1', () {
      expect(QueueState.nextIndex(current: 0, length: 0, shuffle: false, shuffleOrder: const []), -1);
    });
    test('shuffle with empty order falls back sequential', () {
      expect(QueueState.nextIndex(current: 1, length: 3, shuffle: true, shuffleOrder: const []), 2);
    });
  });
  group('previousIndex', () {
    test('sequential goes back and wraps', () {
      expect(QueueState.previousIndex(current: 1, length: 3, shuffle: false, shuffleOrder: const []), 0);
      expect(QueueState.previousIndex(current: 0, length: 3, shuffle: false, shuffleOrder: const []), 2);
    });
    test('shuffle follows order backwards', () {
      const order = [2, 0, 1];
      expect(QueueState.previousIndex(current: 2, length: 3, shuffle: true, shuffleOrder: order), 1);
      expect(QueueState.previousIndex(current: 0, length: 3, shuffle: true, shuffleOrder: order), 2);
    });
  });
}
