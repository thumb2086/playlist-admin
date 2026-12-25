import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/queue_state.dart'
    show QueueState, QueueStateData, RepeatMode;
import 'package:playlist_admin/services/sleep_timer.dart';

// R15：重複播放三態（單曲/全部/關）＋睡眠定時補強（曲末/本輪播完）。
// 純邏輯測試：實例版 nextIndex 三態、shuffle×repeat 正交、
// repeatMode 持久化 round-trip／缺欄回 all、睡眠顯示純函式。
void main() {
  // 三曲佇列（index=1 播放中）；shuffle 序固定為 [2, 0, 1]。
  QueueStateData q3({RepeatMode mode = RepeatMode.all, int start = 1}) =>
      QueueStateData()
        ..setAll(['a', 'b', 'c'], newTitles: ['A', 'B', 'C'], startIndex: start)
        ..repeatMode = mode;

  group('R15 靜態版 QueueState.nextIndex 行為不變（紅線回歸）', () {
    test('順序繞圈、shuffle 循環、空佇列 -1', () {
      expect(QueueState.nextIndex(current: 2, length: 3, shuffle: false, shuffleOrder: const []), 0);
      expect(QueueState.nextIndex(current: -1, length: 3, shuffle: false, shuffleOrder: const []), 0);
      const order = [2, 0, 1];
      expect(QueueState.nextIndex(current: 2, length: 3, shuffle: true, shuffleOrder: order), 0);
      expect(QueueState.nextIndex(current: 1, length: 3, shuffle: true, shuffleOrder: order), 2);
      expect(QueueState.nextIndex(current: 0, length: 0, shuffle: false, shuffleOrder: const []), -1);
    });
  });

  group('R15 實例版 nextIndex 三態', () {
    test('all（預設）＝舊行為：順序繞圈', () {
      final q = q3();
      expect(q.repeatMode, RepeatMode.all, reason: '預設 all（向後相容）');
      expect(q.nextIndex(), 2); // 1 → 2
      q.index = 2;
      expect(q.nextIndex(), 0); // 尾曲繞回開頭
      q.index = -1;
      expect(q.nextIndex(), 0); // 無目前曲 → 第一首
    });

    test('one：重播同曲', () {
      final q = q3(mode: RepeatMode.one);
      expect(q.nextIndex(), 1); // 回目前曲
      q.index = 2;
      expect(q.nextIndex(), 2);
      q.index = -1;
      expect(q.nextIndex(), 0, reason: '無目前曲 → 第一首（與靜態版對齊）');
    });

    test('off 順序：中曲前進、尾曲回 -1（呼叫端停止）', () {
      final q = q3(mode: RepeatMode.off);
      expect(q.nextIndex(), 2); // 中曲 → 下一首
      q.index = 2;
      expect(q.nextIndex(), -1, reason: '尾曲無下一首');
      q.index = 0;
      expect(q.nextIndex(), 1);
    });

    test('off 順序：單曲佇列也是盡頭', () {
      final q = QueueStateData()
        ..setAll(['a'], newTitles: ['A'], startIndex: 0)
        ..repeatMode = RepeatMode.off;
      expect(q.nextIndex(), -1);
    });

    test('空佇列：任何模式回 -1', () {
      for (final m in RepeatMode.values) {
        final q = QueueStateData()..repeatMode = m;
        expect(q.nextIndex(), -1, reason: '$m 空佇列無下一首');
      }
    });

    test('overrideMode：手動 next 在 one 模式用 all 語意前進', () {
      final q = q3(mode: RepeatMode.one);
      expect(q.nextIndex(), 1, reason: '自然播完＝重播同曲');
      expect(q.nextIndex(overrideMode: RepeatMode.all), 2,
          reason: '手動跳過＝前進到下一首');
      expect(q.nextIndex(overrideMode: RepeatMode.off), 2,
          reason: '手動跳過在 off 中曲＝前進');
      q.index = 2;
      expect(q.nextIndex(overrideMode: RepeatMode.off), -1,
          reason: '手動跳過在 off 尾曲＝盡頭停止');
    });
  });

  group('R15 shuffle × repeat 正交（四案例鎖行為）', () {
    // shuffle 序固定 [2, 0, 1]：目前曲 0 在序中（位置 1）、曲 1 在序尾（位置 2）。
    test('shuffle×all：序循環——序中照序前進、序尾繞回開頭', () {
      final q = q3()..shuffle = true;
      q.shuffleOrder = [2, 0, 1];
      q.index = 0;
      expect(q.nextIndex(), 1, reason: '序位置 1 → 下一個（序中照序）');
      q.index = 1;
      expect(q.nextIndex(), 2, reason: '序尾 → 繞回序開頭 2（all 循環）');
      q.shuffleOrder = [2, 1, 0];
      q.index = 0;
      expect(q.nextIndex(), 2, reason: '0 在序 [2,1,0] 的尾 → 繞回開頭 2');
    });

    test('shuffle×one：重播同曲（不受序影響）', () {
      final q = q3(mode: RepeatMode.one)..shuffle = true;
      q.shuffleOrder = [2, 0, 1];
      q.index = 0;
      expect(q.nextIndex(), 0);
      q.index = 1;
      expect(q.nextIndex(), 1, reason: '序尾也照重播，不繞圈');
    });

    test('shuffle×off：序中前進、序尾回 -1（走完停）', () {
      final q = q3(mode: RepeatMode.off)..shuffle = true;
      q.shuffleOrder = [2, 0, 1];
      q.index = 0;
      expect(q.nextIndex(), 1, reason: '序位置 1 → 2：序中照序前進');
      q.index = 1;
      expect(q.nextIndex(), -1, reason: '序尾＝本輪播完 → 停止');
    });

    test('shuffle×off：index 不在序中 → 視為序開頭；空序退回順序語意', () {
      final q = q3(mode: RepeatMode.off, start: -1)..shuffle = true;
      q.shuffleOrder = [2, 0, 1];
      expect(q.nextIndex(), 2, reason: 'index=-1 不在序 → 回序開頭（與靜態版對齊）');
      q.shuffleOrder = [];
      q.index = 2;
      expect(q.nextIndex(), -1, reason: '空序 fallback 順序：尾曲停');
      q.index = 0;
      expect(q.nextIndex(), 1);
    });
  });

  group('R15 repeatMode 持久化', () {
    test('toJson 含 repeatMode', () {
      for (final m in RepeatMode.values) {
        final q = q3(mode: m);
        expect(q.toJson()['repeatMode'], m.name);
      }
    });

    test('round-trip 三態還原', () {
      for (final m in RepeatMode.values) {
        final q = q3(mode: m)..shuffle = true;
        q.shuffleOrder = [2, 0, 1];
        final restored = QueueStateData.fromJson(q.toJson());
        expect(restored.repeatMode, m, reason: '${m.name} round-trip');
        expect(restored.paths, ['a', 'b', 'c']);
        expect(restored.shuffle, isTrue);
      }
    });

    test('缺欄（舊版存檔）回 all＝向後相容', () {
      final m = q3(mode: RepeatMode.off).toJson()
        ..remove('repeatMode');
      expect(QueueStateData.fromJson(m).repeatMode, RepeatMode.all);
    });

    test('壞值回 all、不丟例外', () {
      final m = q3(mode: RepeatMode.one).toJson()
        ..['repeatMode'] = 'not-a-mode';
      expect(QueueStateData.fromJson(m).repeatMode, RepeatMode.all);
      final m2 = q3(mode: RepeatMode.one).toJson()
        ..['repeatMode'] = 12345;
      expect(QueueStateData.fromJson(m2).repeatMode, RepeatMode.all);
    });
  });

  group('R15 睡眠定時顯示（純函式）', () {
    test('sleepKindLabel：曲末／本輪結束／分鐘與關為空', () {
      expect(sleepKindLabel(SleepTimerKind.off), '');
      expect(sleepKindLabel(SleepTimerKind.minutes), '',
          reason: '分鐘制走剩餘時間計算，不用固定文字');
      expect(sleepKindLabel(SleepTimerKind.endOfTrack), '曲末');
      expect(sleepKindLabel(SleepTimerKind.endOfQueue), '本輪結束');
    });
  });
}
