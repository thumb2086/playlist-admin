import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/services/search_history_service.dart';

/// R4 搜尋歷史測試（PLAN P1-2）：
/// mergeHistory／suggestions／removeOne 純函式、服務層 temp 目錄
/// add→load round-trip、上限持久化與存檔形狀。
/// 無 widget 測試（chips／建議列顯示邏輯由程式碼結構保證，見任務書）。
void main() {
  group('mergeHistory', () {
    test('新查詢進首位', () {
      final merged = mergeHistory(['舊一', '舊二'], '新查詢');
      expect(merged, ['新查詢', '舊一', '舊二']);
    });

    test('重複查詢移位到首位、不出現兩次', () {
      final merged = mergeHistory(['a', 'b', 'c'], 'b');
      expect(merged, ['b', 'a', 'c']);
    });

    test('預設上限 20：截斷保留最新', () {
      final old = List.generate(25, (i) => 'q$i');
      final merged = mergeHistory(old, '最新');
      expect(merged.first, '最新');
      expect(merged.length, 20);
    });

    test('自訂上限', () {
      final merged = mergeHistory(['a', 'b', 'c'], 'x', limit: 2);
      expect(merged, ['x', 'a']);
    });

    test('空字串／純空白不加，回傳複本不改原清單', () {
      final old = ['a', 'b'];
      expect(mergeHistory(old, ''), old);
      expect(mergeHistory(old, '   '), old);
      expect(identical(mergeHistory(old, ''), old), isFalse);
    });
  });

  group('suggestions', () {
    test('前綴不分大小寫', () {
      final out = suggestions('jay', ['Jay Chou', '周杰倫'], []);
      expect(out, ['Jay Chou']);
    });

    test('歷史優先於別名、依歷史順序排列', () {
      final out = suggestions('周', ['周杰倫', '周湯豪'], ['周杰倫官方']);
      expect(out, ['周杰倫', '周湯豪', '周杰倫官方']);
    });

    test('別名與歷史重複（不分大小寫）只出現一次', () {
      final out = suggestions('a', ['Apple'], ['apple', 'APPLY']);
      expect(out, ['Apple', 'APPLY']);
    });

    test('上限 8 筆', () {
      final hist = List.generate(20, (i) => '周$i');
      final out = suggestions('周', hist, []);
      expect(out.length, 8);
      expect(out, hist.take(8).toList());
    });

    test('空前綴回空（畫面不渲染建議列）', () {
      expect(suggestions('', ['a'], ['b']), isEmpty);
      expect(suggestions('   ', ['a'], ['b']), isEmpty);
    });

    test('非前綴（只出現在中段）不匹配', () {
      expect(suggestions('杰倫', ['周杰倫'], []), isEmpty);
    });
  });

  group('removeOne', () {
    test('移除單筆、其餘順序不變', () {
      expect(removeOne(['a', 'b', 'c'], 'b'), ['a', 'c']);
    });

    test('未命中回傳原清單複本', () {
      final old = ['a', 'b'];
      final out = removeOne(old, 'x');
      expect(out, old);
      expect(identical(out, old), isFalse);
    });
  });

  group('SearchHistoryService（temp 目錄）', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pa_search_hist_');
    });

    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    String histFile() =>
        '${tmp.path}${Platform.pathSeparator}data'
        '${Platform.pathSeparator}search_history.json';

    test('add→load round-trip：最新在前、重複移位', () async {
      final svc = SearchHistoryService(basePath: tmp.path);
      await svc.add('第一');
      await svc.add('第二');
      await svc.add('第一'); // 重複 → 移回首位
      // 新實例（全新 JsonCacheStore）：驗證真的有落盤、從磁碟讀回。
      final svc2 = SearchHistoryService(basePath: tmp.path);
      expect(await svc2.load(), ['第一', '第二']);
    });

    test('上限持久化：25 筆只存 20 筆、最新在前', () async {
      final svc = SearchHistoryService(basePath: tmp.path);
      for (var i = 0; i < 25; i++) {
        await svc.add('查詢$i');
      }
      final svc2 = SearchHistoryService(basePath: tmp.path);
      final hist = await svc2.load();
      expect(hist.length, 20);
      expect(hist.first, '查詢24');
      expect(hist.last, '查詢5');
    });

    test('remove／clear 落盤', () async {
      final svc = SearchHistoryService(basePath: tmp.path);
      await svc.add('a');
      await svc.add('b');
      await svc.remove('a');
      expect(svc.history, ['b']);
      await svc.clear();
      expect(svc.history, isEmpty);
      final svc2 = SearchHistoryService(basePath: tmp.path);
      expect(await svc2.load(), isEmpty);
    });

    test('存檔形狀＝{"queries": [字串...]}（JsonCacheStore 頂層為 map）', () async {
      final svc = SearchHistoryService(basePath: tmp.path);
      await svc.add('形狀測試');
      final decoded =
          jsonDecode(await File(histFile()).readAsString()) as Map<String, dynamic>;
      expect(decoded['queries'], ['形狀測試']);
    });

    test('壞檔回空不炸', () async {
      Directory('${tmp.path}${Platform.pathSeparator}data')
          .createSync(recursive: true);
      File(histFile()).writeAsStringSync('這不是合法 json');
      final svc = SearchHistoryService(basePath: tmp.path);
      expect(await svc.load(), isEmpty);
    });
  });
}
