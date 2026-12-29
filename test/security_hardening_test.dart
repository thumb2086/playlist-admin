import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_admin/models/config_model.dart';
import 'package:playlist_admin/services/config_service.dart';
import 'package:playlist_admin/services/fs_paths.dart';
import 'package:playlist_admin/services/secret_protector.dart';
import 'package:playlist_admin/services/url_opener.dart';

/// 安全加固（SECURITY_PERF_REVIEW P0/P1）：
/// - safeJoinWithin：目錄穿越防護（m3u8 條目）
/// - SecretProtector：Windows DPAPI 真機 round-trip（CI 非 Windows 時
///   isSupported=false 只測前綴相容分支）
/// - ConfigService.protectSensitive/unprotectSensitive：存檔加密／讀取解密
/// - UrlOpener.isHttpUrl：scheme 白名單
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sec-');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('safeJoinWithin（防目錄穿越）', () {
    // 模擬真實布局：basePath 下有 playlists/ 與 music/。
    String setup() {
      Directory('${tmp.path}\\playlists').createSync(recursive: true);
      Directory('${tmp.path}\\music').createSync(recursive: true);
      return tmp.path; // root＝basePath
    }

    test('條目相對 playlists 解析、落在 basePath 內（../music/...）通過', () {
      final base = setup();
      final r = safeJoinWithin(base, '..\\music\\歌手 - 歌.mp3',
          anchor: '$base\\playlists');
      expect(r, isNotNull);
      expect(r!.replaceAll('/', '\\').toLowerCase(),
          '${base.toLowerCase()}\\music\\歌手 - 歌.mp3');
    });

    test('逃出 basePath（../../..）被拒', () {
      final base = setup();
      expect(
          safeJoinWithin(base, '..\\..\\..\\Windows\\evil.mp3',
              anchor: '$base\\playlists'),
          isNull);
    });

    test('絕對路徑在 root 內通過、root 外被拒', () {
      final base = setup();
      expect(safeJoinWithin(base, '$base\\music\\a.mp3'), isNotNull);
      // 指向 root 之外（含其他磁碟）。
      expect(safeJoinWithin(base, 'C:\\Windows\\evil.mp3'), isNull);
      expect(safeJoinWithin(base, base), isNotNull); // root 本身
    });

    test('空字串／怪字元路徑被拒', () {
      expect(safeJoinWithin(tmp.path, ''), isNull);
      // 含 URL 特殊字元的條目會被 Uri 解析拒絕（防禦性預設）。
      expect(safeJoinWithin('${tmp.path}\\lib', '?query#frag'), isNull);
    });
  });

  group('SecretProtector（Windows DPAPI）', () {
    test('round-trip：protect→unprotect 回原值（Windows 真機）', () {
      if (!SecretProtector.isSupported) return; // CI 非 Windows 略過
      const secret = 'ak_test_中文金鑰_12345';
      final p = SecretProtector.protect(secret);
      expect(p, isNotNull);
      expect(p!.startsWith('dpapi:'), true);
      expect(SecretProtector.unprotect(p), secret);
    });

    test('舊明文（無前綴）原樣回', () {
      expect(SecretProtector.unprotect('ak_plain_legacy'), 'ak_plain_legacy');
    });

    test('壞的 dpapi 值回空字串（不把垃圾當金鑰）', () {
      expect(SecretProtector.unprotect('dpapi:not-base64!!'), '');
    });

    test('空字串不加密（protect 回 null）', () {
      expect(SecretProtector.protect(''), isNull);
    });
  });

  group('ConfigService 敏感欄位', () {
    test('protectSensitive：敏感欄位變 dpapi:、其他欄位不動', () {
      final json = <String, dynamic>{
        'groq_api_key': 'gsk_x',
        'stt_token': 'ak_y',
        'github_token': 'gh_z',
        'sync_server_token': 'sync_w',
        'theme': 'dark',
      };
      ConfigService.protectSensitive(json);
      expect(json['theme'], 'dark');
      if (SecretProtector.isSupported) {
        expect((json['groq_api_key'] as String).startsWith('dpapi:'), true);
        expect((json['stt_token'] as String).startsWith('dpapi:'), true);
        expect((json['github_token'] as String).startsWith('dpapi:'), true);
        expect((json['sync_server_token'] as String).startsWith('dpapi:'), true);
      }
      // 已加密的值不重複加密。
      final before = json['groq_api_key'];
      ConfigService.protectSensitive(json);
      expect(json['groq_api_key'], before);
    });

    test('unprotectSensitive：round-trip 回原值（Windows 真機）', () {
      final cfg = AppConfig(basePath: '', language: 'zh-TW')
        ..groqApiKey = 'gsk_roundtrip'
        ..sttToken = 'ak_roundtrip'
        ..githubToken = 'gh_roundtrip'
        ..syncServerToken = 'sync_roundtrip';
      final json = cfg.toJson();
      ConfigService.protectSensitive(json);
      final back = AppConfig.fromJson(json);
      ConfigService.unprotectSensitive(back);
      expect(back.groqApiKey, 'gsk_roundtrip');
      expect(back.sttToken, 'ak_roundtrip');
      expect(back.githubToken, 'gh_roundtrip');
      expect(back.syncServerToken, 'sync_roundtrip');
    });

    test('舊明文 config 走 unprotectSensitive 不變', () {
      final cfg = AppConfig.fromJson(<String, dynamic>{
        'basePath': '',
        'groq_api_key': 'gsk_plain',
        'stt_token': 'ak_plain',
        'github_token': 'gh_plain',
      });
      ConfigService.unprotectSensitive(cfg);
      expect(cfg.groqApiKey, 'gsk_plain');
      expect(cfg.sttToken, 'ak_plain');
      expect(cfg.githubToken, 'gh_plain');
    });
  });

  group('UrlOpener.isHttpUrl', () {
    test('http/https 通過；其他 scheme／垃圾拒絕', () {
      expect(UrlOpener.isHttpUrl('https://open.spotify.com/album/x'), true);
      expect(UrlOpener.isHttpUrl('http://127.0.0.1:1234/callback'), true);
      expect(UrlOpener.isHttpUrl('file:///C:/Windows/evil.exe'), false);
      expect(UrlOpener.isHttpUrl('javascript:alert(1)'), false);
      expect(UrlOpener.isHttpUrl('https://'), false); // 沒 host
      expect(UrlOpener.isHttpUrl('not a url'), false);
    });
  });
}
