import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config_service.dart';
import 'json_cache_store.dart';

/// 結尾靜音偵測（Spotube smart transition #3295 同款概念）：
/// 用 ffmpeg silencedetect 找「最後一段連續靜音」的起點＝實際音樂結束點。
/// crossfade 依 musicEnd 觸發，結尾靜音段不再白白等。
///
/// 實測（2026-12-24，3 秒純音＋2 秒靜音的 wav）：
/// ffmpeg 對延伸到檔尾的靜音會在 EOF 補一個 `silence_end: <總長>`，
/// 所以判斷是「最後一個 silence_end 貼近檔尾 → 往前配對最近的 start」。
class SilenceTailService {
  static final SilenceTailService _instance = SilenceTailService._();
  static SilenceTailService get instance => _instance;
  SilenceTailService._();

  JsonCacheStore? _store;
  String? _storeBase;
  JsonCacheStore _storeOf() {
    final base = ConfigService.instance.config.basePath;
    // basePath 變動（使用者換目錄／測試換暫存）→ 重建 store 綁新路徑。
    if (_store == null || _storeBase != base) {
      _storeBase = base;
      _store = JsonCacheStore(
          file: File('$base\\data\\silence_tail_cache.json'));
    }
    return _store!;
  }

  /// 快取鍵：`v1|絕對路徑|大小|mtime`（檔案變了自動重測；與 LUFS 快取
  /// 同規則）。
  ///
  /// `v1` 是分析版本前綴（Spotube TRACK_ANALYSIS_VERSION 同款概念）：
  /// 未來改偵測參數（-50dB/1s 門檻）時把 v1 bump 成 v2，舊快取自然
  /// 失效重測，不會吃到舊參數的結果。舊快取檔中的無前綴鍵會 miss→
  /// 重測（冪等、一次性成本），可接受。
  static String keyOf(String path) {
    try {
      final f = File(path);
      return 'v1|$path|${f.lengthSync()}|${f.lastModifiedSync().millisecondsSinceEpoch}';
    } catch (_) {
      return 'v1|$path';
    }
  }

  /// 回傳實際音樂結束點（秒）；null＝沒有結尾靜音或量測失敗
  /// （呼叫端退回用全長，行為與舊版完全相同）。
  Future<double?> musicEndSec(String path) async {
    final abs = File(path).absolute.path;
    final key = keyOf(abs);
    final store = _storeOf();
    final cache = await store.load();
    final hit = cache[key];
    if (hit is num) return hit.toDouble();
    final v = await _measure(abs);
    if (v != null) {
      cache[key] = v;
      unawaited(store.save(cache));
    }
    return v;
  }

  Future<double?> _measure(String path) async {
    final ffmpeg = ConfigService.instance.config.resolvedFfmpegPath;
    if (ffmpeg.isEmpty) return null;
    final args = [
      '-hide_banner',
      '-nostats',
      '-i', path,
      '-af', 'silencedetect=noise=-50dB:d=1',
      '-f', 'null',
      '-',
    ];
    try {
      final r = await Process.run(ffmpeg, args,
          stdoutEncoding: utf8, stderrEncoding: utf8);
      final lines = (r.stderr as String).split('\n');
      final total = parseDurationSec(lines);
      if (total == null || total <= 0) return null;
      return parseLastSilenceStart(lines, totalSec: total);
    } catch (_) {
      return null;
    }
  }

  /// ffmpeg stderr 的 `Duration: HH:MM:SS.cc` → 秒。
  static double? parseDurationSec(List<String> lines) {
    final re = RegExp(r'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)');
    for (final line in lines) {
      final m = re.firstMatch(line);
      if (m != null) {
        return (int.parse(m.group(1)!) * 3600) +
            (int.parse(m.group(2)!) * 60) +
            double.parse(m.group(3)!);
      }
    }
    return null;
  }

  /// 純解析：回傳「實際音樂結束點」（結尾靜音的起點）。
  /// 規則：最後一個事件是 silence_end 且貼近檔尾（誤差 ≤0.75s）
  /// → 靜音延伸到 EOF → 往前配對最近的 silence_start 即音樂結束點。
  /// 沒有事件／最後靜音沒到檔尾（後面還有聲音）→ null。
  static double? parseLastSilenceStart(List<String> lines,
      {required double totalSec}) {
    if (totalSec <= 0) return null;
    final events = <(bool isStart, double t)>[];
    final re = RegExp(r'silence_(start|end):\s*(-?\d+(?:\.\d+)?)');
    for (final line in lines) {
      final m = re.firstMatch(line);
      if (m == null) continue;
      final t = double.tryParse(m.group(2)!);
      if (t == null) continue;
      events.add((m.group(1) == 'start', t));
    }
    if (events.isEmpty) return null;
    final last = events.last;
    if (last.$1) return null; // 正常輸出不會以 start 結尾；保守拒判
    final lastEnd = last.$2;
    if (totalSec - lastEnd > 0.75) return null; // 靜音沒到檔尾
    for (final e in events.reversed) {
      if (e.$1) return e.$2;
    }
    return null;
  }
}
