import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/playback_sources.dart';

/// LocalTrackIndex 比對：精確命中、標題唯一備援、歧義不認。
void main() {
  test('findLocalTrack 標題唯一備援：藝人名字不同字也找得到', () async {
    final tmp = await Directory.systemTemp.createTemp('lti_');
    try {
      ConfigService.instance.config =
          AppConfig(basePath: tmp.path, language: 'zh-TW');
      final dir = Directory(ConfigService.instance.config.musicPath);
      await dir.create(recursive: true);
      final sep = Platform.pathSeparator;
      final f1 = File('${dir.path}${sep}Ocean Bomb - 品妡.mp3');
      await f1.writeAsBytes([1, 2, 3]);
      final f2 = File('${dir.path}${sep}陽光彩虹小白馬 - 大張偉.mp3');
      await f2.writeAsBytes([1, 2, 3]);
      final idx = LocalTrackIndex();
      // 藝人字不同（嫺 vs 妡）：標題唯一 → 命中
      expect(await idx.findLocalTrack('Ocean Bomb - 品嫺'), f1.path);
      // 完全命中照常
      expect(await idx.findLocalTrack('陽光彩虹小白馬 - 大張偉'), f2.path);
      // 同標題多藝人 → 歧義不認（避免播錯歌）
      final f3 = File('${dir.path}${sep}Ocean Bomb - 其他歌手.mp3');
      await f3.writeAsBytes([1, 2, 3]);
      final idx2 = LocalTrackIndex();
      expect(await idx2.findLocalTrack('Ocean Bomb - 品嫺'), isNull);
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
