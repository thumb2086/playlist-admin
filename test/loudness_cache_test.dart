import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/lufs_service.dart';

void main() {
  test('ensureAnalyzed measures and persists loudness cache', () async {
    // R32/CI 首跑：CI Windows runner 的 PATH 無 ffmpeg（ProcessException:
    // cannot find the file）——環境不支援自動略過（smart_transition 同款慣例）。
    try {
      final probe = Process.runSync('where.exe', ['ffmpeg']);
      if (probe.exitCode != 0) {
        print('SKIP：環境無 ffmpeg，本測試需真機驗證');
        return;
      }
    } catch (_) {
      print('SKIP：環境無 ffmpeg，本測試需真機驗證');
      return;
    }
    final tmp = await Directory.systemTemp.createTemp('loudcache');
    addTearDown(() => tmp.delete(recursive: true));
    ConfigService.instance.config =
        AppConfig(basePath: tmp.path, ffmpegPath: 'ffmpeg');
    final wav = File('${tmp.path}\\a.wav');
    final r = await Process.run('ffmpeg', [
      '-y', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1',
      '-ar', '44100', wav.path,
    ]);
    expect(r.exitCode, 0);
    final svc = LufsService.instance;
    await svc.ensureAnalyzed(wav.path);
    final cached = svc.cachedAnalysis(wav.path);
    expect(cached, isNotNull);
    expect(cached!.integratedLufs, closeTo(-21.75, 1.0));
    await svc.saveAnalysisCache();
    expect(File('${tmp.path}\\data\\loudness_cache.json').existsSync(), isTrue);
  });
}
