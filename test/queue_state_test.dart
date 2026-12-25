import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/playlist_item.dart';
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
  group('QueueStateData', () {
    test('setAll/clear/rebuild keeps permutation and avoids current first', () {
      final q = QueueStateData();
      q.setAll(['a', 'b', 'c'], startIndex: 1);
      expect(q.length, 3);
      expect(q.index, 1);
      q.shuffle = true;
      q.rebuildShuffleOrder();
      expect(q.shuffleOrder.toSet(), {0, 1, 2});
      expect(q.shuffleOrder.first, isNot(1));
      q.clear();
      expect(q.isEmpty, isTrue);
      expect(q.index, -1);
    });
  });

  // ── R12 佇列手動排序＋「播放下一首」──
  // move 吃 Flutter onReorder 的原始 (oldIndex, newIndex)：往下拖不必減一，
  // `to == from + 1`（放回自己下一格）＝原地 no-op。
  group('R12 move', () {
    // 標準四列佇列：index=1（B 播放中）。
    QueueStateData q4() => QueueStateData()
      ..setAll(['a', 'b', 'c', 'd'],
          newTitles: ['A', 'B', 'C', 'D'], startIndex: 1);

    test('搬目前曲：index 跟著走', () {
      final q = q4();
      expect(q.move(1, 3), isTrue); // B 搬到 D 前（onReorder 原始索引）
      expect(q.paths, ['a', 'c', 'b', 'd']);
      expect(q.index, 2);
      expect(q.paths[q.index], 'b');
    });

    test('由前往後搬、跨過目前曲：index−1', () {
      final q = q4();
      expect(q.move(0, 4), isTrue); // A 搬到最尾，掃過 B
      expect(q.paths, ['b', 'c', 'd', 'a']);
      expect(q.index, 0);
    });

    test('由後往前搬、跨過目前曲：index+1', () {
      final q = q4();
      expect(q.move(3, 0), isTrue); // D 搬到最前，掃過 B
      expect(q.paths, ['d', 'a', 'b', 'c']);
      expect(q.index, 2);
    });

    test('不跨越目前曲：index 不變', () {
      final q = q4();
      expect(q.move(2, 4), isTrue); // C 在 B 之後搬到尾，沒掃過 B
      expect(q.paths, ['a', 'b', 'd', 'c']);
      expect(q.index, 1);
      // 目前曲在中間：A 在 C 前面往後搬一格，仍在 C 之前（沒跨越）
      final q5 = QueueStateData()
        ..setAll(['a', 'b', 'c', 'd', 'e'],
            newTitles: ['A', 'B', 'C', 'D', 'E'], startIndex: 2);
      expect(q5.move(0, 2), isTrue); // A 搬到 B 之後、C 之前
      expect(q5.paths, ['b', 'a', 'c', 'd', 'e']);
      expect(q5.index, 2);
      // 目前曲之後的往回搬（D 到 C 前），仍在 B 之後：沒跨越 B
      final q6 = q4();
      expect(q6.move(3, 2), isTrue);
      expect(q6.paths, ['a', 'b', 'd', 'c']);
      expect(q6.index, 1);
    });

    test('原地與放回自己下一格：no-op 回 false、狀態全不動', () {
      final q = q4();
      expect(q.move(2, 2), isFalse);
      expect(q.move(2, 3), isFalse, reason: 'onReorder (2,3)＝放回原位');
      expect(q.paths, ['a', 'b', 'c', 'd']);
      expect(q.index, 1);
      expect(q.revision, 0, reason: 'no-op 不推進排序版號');
    });

    test('越界：no-op 回 false', () {
      final q = q4();
      expect(q.move(-1, 0), isFalse);
      expect(q.move(4, 0), isFalse);
      expect(q.move(0, 5), isFalse);
      expect(q.move(0, -1), isFalse);
      expect(q.paths, ['a', 'b', 'c', 'd']);
      expect(q.index, 1);
    });

    test('titles/items 較短：存在的照搬（插入 clamp 到清單尾）、缺項跳過', () {
      final it = PlaylistItem(name: 'B', audioQuery: 'B - 藝人');
      final q = QueueStateData()
        ..setAll(['a', 'b', 'c', 'd'],
            newTitles: ['A', 'B'], newItems: [it], startIndex: 0);
      expect(q.move(1, 3), isTrue); // B（titles[1]/items[0] 都有）往後搬
      expect(q.paths, ['a', 'c', 'b', 'd']);
      expect(q.titles, ['A', 'B'], reason: '移除後插入位置 clamp 到 titles 尾');
      expect(q.items.map((e) => e.name).toList(), ['B']);
      expect(q.move(3, 0), isTrue); // D：titles/items 都缺項 → 跳過
      expect(q.paths, ['d', 'a', 'c', 'b']);
      expect(q.titles, ['A', 'B']);
      expect(q.items.map((e) => e.name).toList(), ['B']);
    });

    test('shuffle 開啟：拒絕回 false、清單不動（v1 從嚴）', () {
      final q = q4()..shuffle = true;
      expect(q.move(0, 2), isFalse);
      expect(q.move(3, 0), isFalse);
      expect(q.paths, ['a', 'b', 'c', 'd']);
      expect(q.index, 1);
      expect(q.revision, 0);
    });

    test('move 只改物理順序：nextIndex 對新位置照常運作', () {
      final q = q4();
      expect(q.move(3, 2), isTrue); // D 搬到 B 的下一格
      expect(q.paths, ['a', 'b', 'd', 'c']);
      expect(q.nextIndex(), 2);
      expect(q.paths[q.nextIndex()], 'd');
    });

    test('成功搬動會推進 revision（持久化形狀簽章用）', () {
      final q = q4();
      expect(q.revision, 0);
      q.move(0, 1);
      expect(q.revision, 0, reason: '(0,1) 是放回原位 no-op');
      q.move(0, 3);
      expect(q.revision, 1);
    });
  });

  group('R12 playNextIndex', () {
    test('回 index+1：搬過去正好緊跟在目前曲後面', () {
      final q = QueueStateData()
        ..setAll(['a', 'b', 'c', 'd'],
            newTitles: ['A', 'B', 'C', 'D'], startIndex: 1);
      expect(q.playNextIndex(3), 2);
      expect(q.move(3, q.playNextIndex(3)), isTrue);
      expect(q.paths, ['a', 'b', 'd', 'c']);
      expect(q.paths[q.nextIndex()], 'd');
    });

    test('target==index（正在播放那列）：move 自然 no-op', () {
      final q = QueueStateData()
        ..setAll(['a', 'b', 'c'], newTitles: ['A', 'B', 'C'], startIndex: 1);
      expect(q.playNextIndex(1), 2);
      expect(q.move(1, q.playNextIndex(1)), isFalse, reason: '(1,2)＝放回原位');
      expect(q.paths, ['a', 'b', 'c']);
      expect(q.index, 1);
    });

    test('target 在尾（尾列往前提）', () {
      final q = QueueStateData()
        ..setAll(['a', 'b', 'c', 'd'], newTitles: ['A', 'B', 'C', 'D'],
            startIndex: 0);
      expect(q.playNextIndex(3), 1);
      expect(q.move(3, q.playNextIndex(3)), isTrue);
      expect(q.paths, ['a', 'd', 'b', 'c']);
      expect(q.paths[q.nextIndex()], 'd');
    });

    test('目前曲是最後一首：clamp 到 length（插到移除後尾端）、搬後緊跟', () {
      final q = QueueStateData()
        ..setAll(['a', 'b', 'c'], newTitles: ['A', 'B', 'C'], startIndex: 2);
      expect(q.playNextIndex(0), 3);
      expect(q.move(0, q.playNextIndex(0)), isTrue);
      expect(q.paths, ['b', 'c', 'a']);
      expect(q.index, 1);
      expect(q.paths[q.nextIndex()], 'a');
    });

    test('index<0（沒有正在播放曲）：回 target 本身＝move 原地 no-op', () {
      final q = QueueStateData()
        ..setAll(['a', 'b'], newTitles: ['A', 'B'], startIndex: -1);
      expect(q.playNextIndex(1), 1);
      expect(q.move(1, q.playNextIndex(1)), isFalse);
      expect(q.paths, ['a', 'b']);
      expect(q.index, -1);
    });
  });
}
