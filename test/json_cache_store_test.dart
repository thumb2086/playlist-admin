import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/json_cache_store.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('json_cache_store_');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  test('save 後 load 讀回同一份內容', () async {
    final f = File('${tmp.path}/c.json');
    final store = JsonCacheStore(file: f);
    await store.save({'a': 1, 'b': {'x': 'y'}});
    store.invalidate();
    final m = await store.load();
    expect(m['a'], 1);
    expect((m['b'] as Map)['x'], 'y');
    // 記憶體命中：不重讀磁碟
    await f.writeAsString('{"a": 99}');
    expect((await store.load())['a'], 1);
    // reload 強制重讀
    expect((await store.load(reload: true))['a'], 99);
  });

  test('壞檔 load 回空 map 且 save 能寫回合法 JSON', () async {
    final f = File('${tmp.path}/bad.json');
    await f.writeAsString('{{{not json');
    final store = JsonCacheStore(file: f);
    expect(await store.load(), isEmpty);
    await store.save({'ok': true});
    store.invalidate();
    expect((await store.load())['ok'], true);
  });

  test('新檔不存在時讀 legacy fallback，寫入寫新位置', () async {
    final legacy = File('${tmp.path}/legacy.json');
    await legacy.writeAsString('{"from": "legacy"}');
    final fresh = File('${tmp.path}/sub/c.json');
    final store = JsonCacheStore(file: fresh, legacyFile: legacy);
    expect((await store.load())['from'], 'legacy');
    await store.save({'from': 'fresh'});
    expect(await fresh.exists(), true);
    store.invalidate();
    expect((await store.load())['from'], 'fresh');
  });
}
