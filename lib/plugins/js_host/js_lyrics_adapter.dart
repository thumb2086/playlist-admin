import '../providers/lyrics_provider.dart';
import '../../services/config_service.dart';
import '../../services/lyrics_service.dart';
import 'js_plugin_manifest.dart';
import 'js_plugin_sandbox.dart';

/// 把 JS 插件註冊的 lyrics provider 包成既有 LyricsProvider 介面，
/// 讓它直接加入 provider 鏈（LRCLib → Lyrics.ovh → JS 插件）。
class JsLyricsAdapter implements LyricsProvider {
  final JsPluginSandbox sandbox;

  JsLyricsAdapter(this.sandbox);

  JsPluginManifest get manifest => sandbox.manifest;

  @override
  String get id => manifest.id;

  @override
  String get displayName => manifest.name;

  // 與內建來源同一套開關（設定頁來源管理／CLI sources）。
  @override
  bool get enabled =>
      !ConfigService.instance.config.disabledSources.contains(id);

  @override
  int get priority {
    for (final p in sandbox.providers) {
      if (p['kind'] == 'lyrics') {
        final v = p['priority'];
        return v is int ? v : (v is num ? v.toInt() : 50);
      }
    }
    return 50;
  }

  @override
  Future<LyricsResult?> fetch(String artist, String track,
      {String? album, int? durationSec, bool interactive = false}) async {
    try {
      final value = await sandbox.callLyricsFetch(artist, track, album, durationSec);
      if (value == null) return null;
      final err = value['__error'];
      if (err != null) return null; // 插件端錯誤：靜默交棒下一來源
      final synced = value['syncedLyrics'];
      final plain = value['plainLyrics'];
      if (synced is! String && plain is! String) return null;
      return LyricsResult(
        artist: value['artist'] is String ? value['artist'] as String : artist,
        track: value['track'] is String ? value['track'] as String : track,
        album: value['album'] is String ? value['album'] as String : (album ?? ''),
        syncedLyrics: synced is String ? synced : null,
        plainLyrics: plain is String ? plain : null,
        durationSec:
            (value['durationSec'] as num?)?.toInt() ?? durationSec ?? 0,
      );
    } catch (_) {
      // 沙盒逾時／已終止：回 null 讓鏈上下一個來源接手。
      return null;
    }
  }
}
