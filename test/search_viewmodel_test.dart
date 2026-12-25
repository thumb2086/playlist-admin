import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/features/search/search_viewmodel.dart';
import 'package:playlist_admin/services/search_history_service.dart';
import 'package:playlist_admin/services/youtube_service.dart';

/// R6：手機線上搜尋接線（Screen 手機分支 → onQueryChanged →
/// 350ms debounce → searchOnline）。以注入 fake youtube search 驗證：
/// 恰好一次、快速連打去抖、過短門檻、世代守衛；桌機模式不觸發線上搜尋。
/// 歷史寫入注入 temp 目錄實例，不碰使用者資料。
/// UI 顯示（線上區隨 onlineResults 重繪）無法自動驗，見實機步驟。
void main() {
  late Directory tmp;
  late List<String> ytCalls;
  late List<Duration> ytDelays;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pa_search_vm_');
    ytCalls = [];
    ytDelays = [];
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// fake YouTube 搜尋：記錄每次呼叫的查詢；可逐一設定回應延遲
  /// （世代守衛測試用）；回傳以查詢為 title 的單筆結果。
  Future<List<YoutubeSearchResult>> fakeSearch(String q, {int limit = 5}) async {
    ytCalls.add(q);
    final i = ytCalls.length - 1;
    final delay = i < ytDelays.length ? ytDelays[i] : Duration.zero;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return [
      YoutubeSearchResult(
        videoId: 'vid$i',
        title: q,
        author: '測試頻道',
        duration: Duration.zero,
        thumbnailUrl: '',
      )
    ];
  }

  SearchViewModel makeVm({bool isMobile = true}) => SearchViewModel(
      isMobile: isMobile,
      youtubeSearch: fakeSearch,
      searchHistory: SearchHistoryService(basePath: tmp.path));

  test('輸入 → 350ms 內不打網路，350ms 後恰好搜一次', () async {
    final vm = makeVm();
    vm.onQueryChanged('周杰倫 晴天');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(ytCalls, isEmpty, reason: 'debounce 未到不打 YouTube');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(ytCalls, ['周杰倫 晴天']);
    expect(vm.onlineSearching, isFalse, reason: '回應落地後關 spinner');
    expect(vm.onlineResults.map((r) => r.title), ['周杰倫 晴天']);
    vm.dispose();
  });

  test('快速連打（窗口內）→ 去抖後只搜最終查詢一次', () async {
    final vm = makeVm();
    vm.onQueryChanged('周');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    vm.onQueryChanged('周杰');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    vm.onQueryChanged('周杰倫');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    vm.onQueryChanged('周杰倫 晴天');
    expect(ytCalls, isEmpty, reason: '連打中 debounce 不斷重置');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(ytCalls, ['周杰倫 晴天'], reason: '連打去抖後只打一次網路');
    vm.dispose();
  });

  test('過短查詢（單字元）不觸發線上搜尋', () async {
    final vm = makeVm();
    vm.onQueryChanged('周');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(ytCalls, isEmpty, reason: '單字元過短，不打 YouTube');
    vm.dispose();
  });

  test('空字串／純空白不觸發並清空線上結果', () async {
    final vm = makeVm();
    vm.onQueryChanged('周杰倫');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(ytCalls, ['周杰倫']);
    vm.onQueryChanged('   ');
    expect(vm.onlineResults, isEmpty, reason: '空查詢清空線上區');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(ytCalls, ['周杰倫'], reason: '純空白＝空查詢，不再搜');
    vm.dispose();
  });

  test('世代守衛：慢回應晚到不覆蓋新結果', () async {
    ytDelays = [const Duration(milliseconds: 700), Duration.zero];
    final vm = makeVm();
    vm.onQueryChanged('第一首');
    // 越過第一次 debounce（t≈350ms）→ searchOnline#1 發出（慢回應）。
    await Future<void>.delayed(const Duration(milliseconds: 400));
    vm.onQueryChanged('第二首'); // 重置 debounce → 之後 searchOnline#2（快回應）
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // #2 已落地；#1 仍在飛。
    expect(vm.onlineResults.map((r) => r.title), ['第二首']);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // #1 晚到：世代不符，必須被丟棄。
    expect(vm.onlineResults.map((r) => r.title), ['第二首'],
        reason: '世代守衛丟棄舊回應');
    vm.dispose();
  });

  test('桌機模式不觸發線上搜尋（GQL 線不在本測試範圍）', () async {
    final vm = makeVm(isMobile: false);
    vm.onQueryChanged('周杰倫 晴天');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(ytCalls, isEmpty, reason: '桌機走 GQL，不打 YouTube 線上搜尋');
    vm.dispose();
  });
}
