import 'dart:async';

import 'json_cache_store.dart';

/// 佇列持久化調度器（PLAN P2-4／R1 佇列持久化＋續播）。
///
/// 只負責「何時寫」：
/// - **形狀簽章**（`paths.length|index|shuffle|title0`）變化才排程寫檔，
///   且經 [shapeDebounce]（預設 2 秒）去抖——PlayerController 的 _notify
///   在每個 position tick 都會跑，絕不可跟著無腦存。
/// - **位置**：播放中每 [positionInterval]（預設 5 秒）節流另存一次。
///
/// 「寫什麼」由 [buildState] 供應（呼叫端從活的 QueueStateData 組完整 JSON，
/// 佇列與位置同一檔案，每次寫全量＝天然 merge）；
/// 「怎麼寫」交給 [JsonCacheStore]（FileLock＋同目錄 tmp 原子改名）。
class QueuePersistence {
  QueuePersistence({
    required this.store,
    required this.shapeSignature,
    required this.buildState,
    this.shapeDebounce = const Duration(seconds: 2),
    this.positionInterval = const Duration(seconds: 5),
  }) {
    // 以「建構當下的形狀」為基準：空佇列啟動不會寫出空檔。
    _lastSig = shapeSignature();
  }

  /// 落檔儲存層（檔案＝<basePath>/data/queue_state.json，由呼叫端決定）。
  final JsonCacheStore store;

  /// 輕量形狀簽章供應器（每個 notify 都會呼叫，不得做重活）。
  final String Function() shapeSignature;

  /// 完整狀態組裝器（只在真的要寫檔時呼叫）。
  final Map<String, dynamic> Function() buildState;

  /// 形狀變化後的去抖等待；測試傳 [Duration.zero]＝立即寫。
  final Duration shapeDebounce;

  /// 播放中位置存檔的節流間隔；測試可注入大值或零。
  final Duration positionInterval;

  /// 測試／診斷用：實際排程寫檔次數。
  int writeCount = 0;

  String _lastSig = '';
  Timer? _debounceTimer;
  DateTime _lastPosWrite = DateTime.fromMillisecondsSinceEpoch(0);
  bool _posArmed = false; // 首個播放回報先武裝節流基準，不立即寫
  Future<void> _idle = Future.value();

  /// 所有已排程的寫檔完成後才完成（測試等待用）。
  Future<void> get idle => _idle;

  /// PlayerController._notify 的掛點：每個通知都會進來；
  /// [playing]＝目前是否播放中（位置節流只在播放中做）。
  void notify({required bool playing}) {
    final sig = shapeSignature();
    if (sig != _lastSig) {
      _lastSig = sig;
      _scheduleShapeWrite();
    }
    if (playing) _maybeWritePosition();
  }

  /// 讀取磁碟存檔；壞檔／不存在 → 空 map（呼叫端視同無存檔，靜默跳過）。
  Future<Map<String, dynamic>> loadFromDisk() async {
    try {
      return await store.load(reload: true);
    } catch (_) {
      return const {};
    }
  }

  /// 停用：清掉待觸發的去抖計時器（寫入中的存檔不中斷）。
  void dispose() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  /// R9 關閉收尾：取消待觸發的去抖計時器，把「當下」佇列＋位置立即落檔。
  ///
  /// - 快照在**呼叫當下**取（＝關閉瞬間），照 [_write] 同一模式 append
  ///   進 [_idle] 鏈尾：鏈上有寫入中的存檔也不互踩、順序不亂；
  ///   回傳的 Future 完成＝本次寫入（含鏈上先前寫入）全部落盤。
  /// - 空佇列 no-op：未播放過／還原失敗不寫空檔（新使用者行為不變）。
  /// - 位置節流基準（[_lastPosWrite]）不動：flushNow 是關閉專用的
  ///   一次性立即寫，不是節流的一環，後續 notify 照既有規則走。
  Future<void> flushNow() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final state = buildState();
    final paths = state['paths'];
    if (paths is List && paths.isEmpty) return; // 空佇列：不寫空檔
    final pending = _idle = _idle.then((_) async {
      try {
        await store.save(state);
        writeCount++;
      } catch (_) {} // 沿用快取慣例：持久化失誤不擋關閉
    });
    await pending;
  }

  void _scheduleShapeWrite() {
    if (shapeDebounce == Duration.zero) {
      _write(); // 測試路徑：跳過計時器，立即排程。
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(shapeDebounce, _write);
  }

  void _maybeWritePosition() {
    final now = DateTime.now();
    if (!_posArmed) {
      // 播放開始的第一個回報：只武裝節流基準（interval 後才寫第一次位置）。
      // 若立即寫，開播瞬間 position≈0 會蓋掉剛還原的斷點
      // （還原→按播放→seek 前就落檔 positionMs=0），或記成換歌前的前一拍。
      _posArmed = true;
      _lastPosWrite = now;
      return;
    }
    if (now.difference(_lastPosWrite) < positionInterval) return;
    _lastPosWrite = now;
    _write();
  }

  /// 寫檔序列化進 _idle 鏈：寫入中再排程不會互踩；失敗靜默
  /// （沿用快取慣例：持久化失誤不得拖垮播放）。
  void _write() {
    _idle = _idle.then((_) async {
      try {
        await store.save(buildState());
        writeCount++;
      } catch (_) {}
    });
  }
}
