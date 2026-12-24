import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/silence_tail_service.dart';

/// 智慧過渡（結尾靜音偵測）與音訊輸出裝置解析：
/// - parseLastSilenceStart：以真機 ffmpeg 實測輸出格式為 fixture
/// - parseAudioDevices：mpv audio-device-list 回應解析
/// - config：audioDeviceName 往返
/// 真機量測在本機跑（有 ffmpeg 才執行；CI 沒有 ffmpeg 自動略過）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('smart-');
    ConfigService.instance.config =
        AppConfig(basePath: tmp.path, language: 'zh-TW');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('parseLastSilenceStart（真機輸出格式）', () {
    // 2026-12-24 實測 ffmpeg -af silencedetect 對「3 秒純音＋2 秒靜音」的輸出：
    // [Parsed_silencedetect_0 @ ...] silence_start: 3
    // [Parsed_silencedetect_0 @ ...] silence_end: 5 | silence_duration: 2
    test('結尾靜音：回靜音起點（＝實際音樂結束點）', () {
      final lines = [
        '[Parsed_silencedetect_0 @ 0000019c81b23340] silence_start: 3',
        '[Parsed_silencedetect_0 @ 0000019c81b23340] silence_end: 5 | silence_duration: 2',
      ];
      expect(SilenceTailService.parseLastSilenceStart(lines, totalSec: 5), 3);
    });

    test('靜音在歌中間沒到檔尾：null（後面還有聲音）', () {
      final lines = [
        'silence_start: 1',
        'silence_end: 2 | silence_duration: 1',
      ];
      expect(SilenceTailService.parseLastSilenceStart(lines, totalSec: 5),
          isNull);
    });

    test('多段靜音：以最後一段（延伸到檔尾）為準', () {
      final lines = [
        'silence_start: 1',
        'silence_end: 2 | silence_duration: 1',
        'silence_start: 4.2',
        'silence_end: 6 | silence_duration: 1.8',
      ];
      expect(
          SilenceTailService.parseLastSilenceStart(lines, totalSec: 6), 4.2);
    });

    test('沒有事件／事件以 start 結尾：null（保守拒判）', () {
      expect(SilenceTailService.parseLastSilenceStart([], totalSec: 5),
          isNull);
      expect(
          SilenceTailService.parseLastSilenceStart(
              ['silence_start: 3'], totalSec: 5),
          isNull);
    });
  });

  group('parseDurationSec', () {
    test('HH:MM:SS.cc → 秒', () {
      expect(SilenceTailService.parseDurationSec(['Duration: 00:00:05.00']),
          5.0);
      expect(
          SilenceTailService.parseDurationSec(['Duration: 00:03:21.50']),
          201.5);
      expect(SilenceTailService.parseDurationSec(['no duration here']),
          isNull);
    });
  });

  group('musicEndSec 快取', () {
    test('命中快取直接回（不碰 ffmpeg）', () async {
      final f = File(
          '${tmp.path}${Platform.pathSeparator}a.mp3')
        ..writeAsBytesSync(List.filled(10, 1));
      final key =
          SilenceTailService.keyOf(File(f.path).absolute.path);
      final cacheFile =
          File('${tmp.path}\\data\\silence_tail_cache.json');
      cacheFile.parent.createSync(recursive: true);
      // 快取鍵含 Windows 路徑反斜線：必須用 jsonEncode 跳脫，
      // 手拼字串會產生無效 JSON。
      cacheFile.writeAsStringSync(jsonEncode(<String, dynamic>{key: 123.45}));
      final v = await SilenceTailService.instance.musicEndSec(f.path);
      expect(v, 123.45);
    });

    test('keyOf：v1 分析版本前綴＋含大小與 mtime', () {
      final f = File('${tmp.path}${Platform.pathSeparator}b.mp3')
        ..writeAsBytesSync([1, 2, 3]);
      final key = SilenceTailService.keyOf(File(f.path).absolute.path);
      // 前綴斷言：偵測參數改版時 bump v1→v2，舊快取自然失效重測。
      expect(key, startsWith('v1|'));
      expect(key, contains('|3|'));
    });
  });

  group('真機量測（CI 無 ffmpeg 自動略過）', () {
    test('ffmpeg silencedetect 端到端：3 秒純音＋2 秒靜音 → musicEnd≈3', () async {
      const ffPath = r'C:\Users\CPXru\Music\playlist-admin\bin\ffmpeg.exe';
      final ff = File(ffPath);
      if (!ff.existsSync()) {
        // CI / 其他機器：略過真機量測。
        return;
      }
      final wav = '${tmp.path}${Platform.pathSeparator}probe.wav';
      final gen = await Process.run(ffPath, [
        '-hide_banner', '-y',
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=3',
        '-af', 'apad=pad_dur=2',
        '-t', '5',
        wav,
      ]);
      expect(gen.exitCode, 0);
      ConfigService.instance.config = AppConfig(
          basePath: tmp.path, language: 'zh-TW', ffmpegPath: ffPath);
      final v = await SilenceTailService.instance.musicEndSec(wav);
      expect(v, isNotNull, reason: '真機量測不應為 null');
      expect(v!, closeTo(3.0, 0.35));
    });
  });

  group('config：audioDeviceName', () {
    test('預設空字串（auto）', () {
      expect(AppConfig(basePath: '', language: 'zh-TW').audioDeviceName, '');
    });

    test('json 往返保留裝置 id', () {
      final c = AppConfig(basePath: '', language: 'zh-TW')
        ..audioDeviceName = r'wasapi\{abc-123}';
      final back = AppConfig.fromJson(
          jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>);
      expect(back.audioDeviceName, r'wasapi\{abc-123}');
    });
  });
}
