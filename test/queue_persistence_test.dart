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

  // 模擬 PlayerController 的可變狀態與兩個供應器（調度與 flushNow 兩組共用）。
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
      '${s.paths.length}|${s.index}|${s.shuffle}|${s.titles.isNotEmpty ? s.titles.first : ''}|${s.rev}';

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

  group('QueuePersistence 調度', () {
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

  group('R9 flushNow（關閉收尾：視窗 X／托盤離開的最終落檔）', () {
    test('去抖未到期：flushNow 立即落檔＝最新內容；計時器取消不重複寫', () async {
      final store = JsonCacheStore(file: File('${tmp.path}/r9a.json'));
      final s = _FakeState();
      final p = make(store, s,
          debounce: const Duration(milliseconds: 400),
          interval: const Duration(hours: 1));
      s.paths = ['a.mp3'];
      s.titles = ['A'];
      s.index = 0;
      s.positionMs = 42000;
      p.notify(playing: false); // 形狀變 → 去抖計時器起跑（400ms 後才會寫）
      await p.flushNow(); // 去抖未到期就關閉：立即寫「當下」快照
      expect(p.writeCount, 1);
      final m = await store.load(reload: true);
      expect(m['titles'], ['A']);
      expect(m['positionMs'], 42000, reason: '內容＝關閉瞬間，不是節流/去抖前的舊值');
      // 等過原去抖窗口：被取消的計時器不補寫（不重複寫）
      await Future<void>.delayed(const Duration(milliseconds: 900));
      await p.idle;
      expect(p.writeCount, 1, reason: '去抖計時器已取消，不重複寫');
      expect((await store.load(reload: true))['positionMs'], 42000);
    });

    test('鏈上寫入中：flushNow 快照排隊不互踩，最終檔案＝flushNow 當下快照', () async {
      final slow = _SlowStore(File('${tmp.path}/r9b.json'));
      final s = _FakeState(); // 先以空佇列為基準（同實際啟動順序）
      final p = QueuePersistence(
        store: slow,
        shapeSignature: () => sig(s),
        buildState: () => buildState(s),
        shapeDebounce: Duration.zero, // 測試路徑：立即排程
        positionInterval: const Duration(hours: 1),
      );
      s.paths = ['a.mp3'];
      s.titles = ['A'];
      s.index = 0;
      s.positionMs = 1000;
      p.notify(playing: false); // 形狀變 → 寫#1 進 slow store（卡 200ms）
      final fut = p.flushNow(); // 寫#1 尚未完成：flushNow 快照（1000ms）排隊
      s.positionMs = 99000; // flushNow 之後狀態又變（模擬關閉前最後一拍）
      await fut;
      expect(p.writeCount, 2, reason: '兩次寫都完整落盤，不互踩不撕裂');
      expect(slow.saveCalls, 2);
      final m = await slow.load(reload: true);
      expect(m['positionMs'], 1000,
          reason: '最終檔案＝flushNow 當下快照（寫#1 的 drain-time 內容蓋不掉它）');
      expect(m['paths'], ['a.mp3']);
    });

    test('空佇列 no-op：不寫檔不計數', () async {
      final f = File('${tmp.path}/r9c.json');
      final store = JsonCacheStore(file: f);
      final s = _FakeState(); // 空佇列（還原失敗／從未播放）
      final p = make(store, s);
      await p.flushNow();
      await p.idle;
      expect(p.writeCount, 0);
      expect(await f.exists(), isFalse, reason: '不寫空檔（新使用者行為不變）');
    });
  });

  // ── R12 排序持久化：排序版號進形狀簽章 ──
  group('R12 排序持久化', () {
    test('純排序（length/index/shuffle/title0 全不變）也觸發 debounce 存檔', () async {
      final store = JsonCacheStore(file: File('${tmp.path}/r12.json'));
      final q = QueueStateData()
        ..setAll(['a.mp3', 'b.mp3', 'c.mp3', 'd.mp3'],
            newTitles: ['A', 'B', 'C', 'D'], startIndex: 0);
      // 與 PlayerController._queueShapeSignature 同式（R12 起含 revision）
      String sig() =>
          '${q.paths.length}|${q.index}|${q.shuffle}|${q.titles.first}|${q.revision}';
      final p = QueuePersistence(
        store: store,
        shapeSignature: sig,
        buildState: () => {
          ...q.toJson(),
          'savedAt': 1,
          'positionMs': 0,
          'durationMs': 0,
        },
        shapeDebounce: Duration.zero,
        positionInterval: const Duration(hours: 1),
      );
      // 互換 C/D（都在目前曲 A 之後）——舊簽章四欄全不變的案例
      expect(q.move(3, 2), isTrue);
      expect('${q.paths.length}|${q.index}|${q.shuffle}|${q.titles.first}',
          '4|0|false|A',
          reason: '證明此案例只能靠 revision 抓到排序變化');
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 1, reason: '排序變化要觸發一次寫檔');
      expect((await store.load(reload: true))['paths'],
          ['a.mp3', 'b.mp3', 'd.mp3', 'c.mp3']);
      // 搬回原位：再觸發一次
      expect(q.move(3, 2), isTrue);
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 2);
      // shuffle 旗標本身就是形狀變化（R1 既有行為）→ 翻轉時寫一次
      q.shuffle = true;
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 3);
      // 被拒絕的搬動（shuffle 開啟）不觸發寫檔：版號不動、簽章不變
      expect(q.move(1, 0), isFalse);
      p.notify(playing: false);
      await p.idle;
      expect(p.writeCount, 3);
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
  int rev = 0; // R12：排序版號（模擬 QueueStateData.revision）
}

/// 第一次 save 刻意慢 200ms：模擬關閉瞬間剛好有寫入在途，
/// 驗 flushNow append 進 _idle 鏈尾的順序不亂、不互踩。
class _SlowStore extends JsonCacheStore {
  _SlowStore(File f) : super(file: f);

  int saveCalls = 0;

  @override
  Future<void> save(Map<String, dynamic> map) async {
    saveCalls++;
    if (saveCalls == 1) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await super.save(map);
  }
}
