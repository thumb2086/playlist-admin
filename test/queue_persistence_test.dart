import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/playlist_item.dart';
import 'package:playlist_admin/services/json_cache_store.dart';
import 'package:playlist_admin/services/queue_persistence.dart';
import 'package:playlist_admin/services/queue_state.dart';

/// R1 佇列持久化測試（PLAN P2-4）：
/// 序列化 round-trip、形狀簽章不誤寫（position tick 不存檔）、
/// 位置節流、壞 json 不炸、items 空案例。
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('queue_persist_');
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  PlaylistItem item(String name, {String? cover, String? album}) =>
      PlaylistItem(
        name: name,
        artist: '藝人 $name',
        durationMs: 180000,
        coverUrl: cover,
        audioQuery: '$name - 藝人',
        isrc: 'ISRC$name',
        album: album,
      );

  group('PlaylistItem json round-trip', () {
    test('全欄位來回一致，null 欄位序列化時省略', () {
      final src = item('歌一', cover: 'http://c/1.jpg', album: '專輯A'); // audioUrl 維持 null
      final json = src.toJson();
      expect(json.containsKey('coverUrl'), isTrue);
      expect(json.containsKey('album'), isTrue);
      // null 欄位省略：audioUrl 不出現在 json
      expect(json.containsKey('audioUrl'), isFalse);
      final back = PlaylistItem.fromJson(json);
      expect(back!.name, src.name);
      expect(back.artist, src.artist);
      expect(back.durationMs, src.durationMs);
      expect(back.coverUrl, src.coverUrl);
      expect(back.audioUrl, isNull);
      expect(back.isrc, src.isrc);
      expect(back.album, src.album);
      expect(back.audioQuery, src.audioQuery);
    });

    test('podcast 單集（audioUrl 有值）來回一致', () {
      const src = PlaylistItem(
          name: 'EP12', artist: '科技浪', durationMs: 900000, audioQuery: 'EP12',
          audioUrl: 'https://example.com/ep12.mp3');
      final back = PlaylistItem.fromJson(src.toJson());
      expect(back!.audioUrl, 'https://example.com/ep12.mp3');
      expect(back.album, isNull);
      expect(back.coverUrl, isNull);
    });

    test('壞資料回 null 不丟例外', () {
      expect(PlaylistItem.fromJson({'artist': 'x'}), isNull); // 缺 name/audioQuery
      expect(PlaylistItem.fromJson({'name': 123, 'audioQuery': 'q'}), isNull);
      expect(PlaylistItem.fromJson({'name': 'n', 'audioQuery': 7}), isNull);
      // 次要欄位壞值退回預設，不炸
      final b = PlaylistItem.fromJson(
          {'name': 'n', 'audioQuery': 'q', 'durationMs': '壞', 'artist': 5});
      expect(b!.name, 'n');
      expect(b.durationMs, 0);
      expect(b.artist, '');
    });
  });

  group('QueueStateData json round-trip', () {
    test('完整佇列來回一致（items 對齊 paths）', () {
      final q = QueueStateData();
      q.setAll(['a.mp3', 'b.mp3', 'c.mp3'],
          newTitles: ['A', 'B', 'C'],
          newItems: [item('A'), item('B'), item('C')],
          startIndex: 2);
      q.shuffle = true;
      q.rebuildShuffleOrder();
      final back = QueueStateData.fromJson(q.toJson());
      expect(back.paths, q.paths);
      expect(back.titles, q.titles);
      expect(back.index, 2);
      expect(back.shuffle, isTrue);
      expect(back.items.length, 3);
      expect(back.items[1].name, 'B');
      expect(back.shuffleOrder.toSet(), q.shuffleOrder.toSet());
    });

    test('items 空案例：序列化補 null、還原回空列表', () {
      final q = QueueStateData();
      q.setAll(['a.mp3', 'b.mp3'], newTitles: ['A', 'B']);
      final json = q.toJson();
      expect(json['items'], [null, null]); // 對齊 paths 長度，缺項寫 null
      final back = QueueStateData.fromJson(json);
      expect(back.paths, ['a.mp3', 'b.mp3']);
      expect(back.items, isEmpty);
      expect(back.index, 0);
    });

    test('titles 不足補空字串、items 混 null 還原跳過', () {
      final q = QueueStateData();
      q.setAll(['a.mp3', 'b.mp3'], newTitles: ['A'], newItems: [item('A')]);
      final back = QueueStateData.fromJson(q.toJson());
      expect(back.titles, ['A', '']); // 不足補 ''
      expect(back.items.length, 1); // null 項跳過（記憶體模型本就可短）
      expect(back.items.first.name, 'A');
    });

    test('壞 json 不丟例外：index 越界 clamp、paths 壞項截斷、非結構回空', () {
      // index 越界 → clamp 到 len-1
      var q = QueueStateData.fromJson({
        'paths': ['a', 'b'],
        'index': 99,
      });
      expect(q.index, 1);
      // index 負數 → -1
      q = QueueStateData.fromJson({'paths': ['a'], 'index': -7});
      expect(q.index, -1);
      // paths 壞項 → 截斷
      q = QueueStateData.fromJson({'paths': ['a', 123, 'c'], 'index': 0});
      expect(q.paths, ['a']);
      // 完全壞的結構 → 空
      expect(QueueStateData.fromJson({}).isEmpty, isTrue);
      expect(QueueStateData.fromJson({'paths': 'not-a-list'}).isEmpty, isTrue);
      expect(QueueStateData.fromJson({'paths': []}).isEmpty, isTrue);
      // titles 非字串 → 補 ''
      q = QueueStateData.fromJson({'paths': ['a'], 'titles': [42]});
      expect(q.titles, ['']);
    });
  });

  group('QueuePersistence 調度', () {
    // 模擬 PlayerController 的可變狀態與兩個供應器。
    Map<String, dynamic> buildState(_FakeState s) => {
          'savedAt': 12345,
          'paths': List<String>.of(s.paths),
          'titles': List<String>.of(s.titles),
          'items': const [],
          'index': s.index,
          'shuffle': s.shuffle,
          'shuffleOrder': const [],
          'positionMs': s.positionMs,
          'durationMs': s.durationMs,
        };

    String sig(_FakeState s) =>
        '${s.paths.length}|${s.index}|${s.shuffle}|${s.titles.isNotEmpty ? s.titles.first : ''}';

    QueuePersistence make(JsonCacheStore store, _FakeState s,
        {Duration? debounce, Duration? interval}) {
      return QueuePersistence(
        store: store,
        shapeSignature: () => sig(s),
        buildState: () => buildState(s),
        shapeDebounce: debounce ?? Duration.zero,
        positionInterval: interval ?? const Duration(hours: 1),
      );
    }

    test('形狀變化（length/index/shuffle/title0）各觸發一次寫檔；position 變化不觸發', () async {
      final f = File('${tmp.path}/queue_state.json');
      final store = JsonCacheStore(file: f);
      final s = _FakeState(); // 先以「空佇列」為基準（同實際啟動順序）
      final p = make(store, s); // debounce 0：立即寫
      s.paths = ['a.mp3'];
      s.titles = ['A'];
      p.notify(playing: false); // 基準→1 首：形狀變 → 寫 1
      await p.idle;
      expect(p.writeCount, 1);

      s.positionMs = 30000; // 只動位置：形狀簽章不變，不觸發形狀寫
      p.notify(playing: true); // 播放首報：只武裝節流基準，不落檔
      s.positionMs = 35000;
      p.notify(playing: true); // interval 1 小時內 → 擋
      s.positionMs = 40000;
      p.notify(playing: true);
      await p.idle;
      expect(p.writeCount, 1, reason: 'position tick 不可觸發寫檔');

      s.index = 0; // index 變化
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 2);

      s.shuffle = true; // shuffle 變化
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 3);

      s.paths.add('b.mp3'); // 長度變化
      s.titles.add('B');
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 4);

      s.titles[0] = 'A2'; // title0 變化
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 5);

      // 檔案內容＝最後狀態（佇列存檔時也帶當下位置）
      final m = await store.load(reload: true);
      expect(m['titles'], ['A2', 'B']);
      expect(m['positionMs'], 40000);
      // 寫出來的檔案可直接餵 QueueStateData.fromJson 還原
      final q = QueueStateData.fromJson(m);
      expect(q.paths, ['a.mp3', 'b.mp3']);
      expect(q.index, 0);
      expect(q.shuffle, isTrue);
    });

    test('位置節流：首報只武裝、interval 內不寫；interval 0 之後每報都寫', () async {
      final f = File('${tmp.path}/queue_state.json');
      final store = JsonCacheStore(file: f);
      final s = _FakeState()
        ..paths = ['a.mp3']
        ..titles = ['A']
        ..index = 0;
      final p = make(store, s, interval: const Duration(hours: 1));
      p.notify(playing: true); // 播放首報：只武裝節流基準，不落檔
      s.positionMs = 71000;
      p.notify(playing: true); // 1 小時內 → 擋
      s.positionMs = 76000;
      p.notify(playing: true);
      await p.idle;
      expect(p.writeCount, 0, reason: '首報武裝＋節流期內不寫位置');
      // 從未落檔：開播瞬間不會用 position≈0 蓋掉既有斷點
      expect(await File(f.path).exists(), isFalse);

      // interval 0：節流閘全開——第二報起每個回報都寫
      final store2 = JsonCacheStore(file: File('${tmp.path}/q2.json'));
      final p2 = make(store2, s, interval: Duration.zero);
      p2.notify(playing: true); // 首報：武裝，不寫
      await p2.idle;
      expect(p2.writeCount, 0);
      s.positionMs = 81000;
      p2.notify(playing: true); // 已過 interval(0) → 寫
      await p2.idle;
      s.positionMs = 86000;
      p2.notify(playing: true); // 再寫
      await p2.idle;
      expect(p2.writeCount, 2);
      expect((await store2.load(reload: true))['positionMs'], 86000);
    });

    test('未播放時位置不寫檔', () async {
      final store = JsonCacheStore(file: File('${tmp.path}/q3.json'));
      final s = _FakeState()
        ..paths = ['a.mp3']
        ..titles = ['A']
        ..index = 0;
      final p = make(store, s, interval: Duration.zero); // 全開的節流
      p.notify(playing: false);
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 0, reason: '暫停中/未播放不做位置存檔');
    });

    test('形狀 debounce：窗口內連續變化只寫一次，內容為最終狀態', () async {
      final store = JsonCacheStore(file: File('${tmp.path}/q4.json'));
      final s = _FakeState();
      final p = make(store, s,
          debounce: const Duration(milliseconds: 300), interval: const Duration(hours: 1));
      s.paths = ['a.mp3'];
      s.titles = ['A'];
      p.notify(playing: false);
      s.paths.add('b.mp3');
      s.titles.add('B');
      p.notify(playing: false);
      s.index = 1;
      p.notify(playing: false);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(p.writeCount, 0, reason: 'debounce 未到不落檔');
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await p.idle;
      expect(p.writeCount, 1); // 三次變化去抖後只寫一次
      final m = await store.load(reload: true);
      expect(m['index'], 1); // 內容＝最終狀態
      expect(m['titles'], ['A', 'B']);
    });

    test('壞 json 載入回空 map 不丟例外（新使用者行為）', () async {
      final f = File('${tmp.path}/bad.json');
      await f.writeAsString('{{{not json');
      final store = JsonCacheStore(file: f);
      final s = _FakeState();
      final p = make(store, s);
      final m = await p.loadFromDisk();
      expect(m, isEmpty);
      // 補一個「合法 json 但結構不對」的案例
      await f.writeAsString(jsonEncode({'hello': 'world'}));
      expect(await p.loadFromDisk(), {'hello': 'world'}); // 讀取本身不炸
      expect(QueueStateData.fromJson(await p.loadFromDisk()).isEmpty, isTrue);
    });
  });
}

/// 測試用的可變播放狀態（模擬 PlayerController 提供給調度器的兩個供應器）。
class _FakeState {
  List<String> paths = [];
  List<String> titles = [];
  int index = -1;
  bool shuffle = false;
  int positionMs = 0;
  int durationMs = 0;
}
