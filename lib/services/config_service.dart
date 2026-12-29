import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/config_model.dart';
import 'app_data_dir.dart';
import 'secret_protector.dart';

class ConfigService extends ChangeNotifier {
  ConfigService._();
  static final ConfigService instance = ConfigService._();

  late AppConfig config;
  String? _configPath;
  String? _legacyConfigPath; // 載入自舊位置時，存檔遷移後刪除舊檔

  String get _appDataDir => AppDataDir.dir;

  /// basePath 保底：空時給平台預設（手機 = 文件目錄/playlist-admin，
  /// 與 SyncClient.ensureLocalLibrary 同一路徑），免得 save() 靜默不寫。
  /// 回傳是否有有效 basePath。
  Future<bool> ensureBasePath() async {
    if (config.basePath.isNotEmpty) return true;
    // 桌面不擅自決定路徑（使用者要在設定頁選）：只補手機。
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return false;
    try {
      final docs = await getApplicationDocumentsDirectory();
      config.basePath =
          '${docs.path}${Platform.pathSeparator}playlist-admin';
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 平台路徑拼接：舊寫法硬編碼 \\，Android/iOS 會變成檔名含反斜線。
  static String _join(String a, String b) =>
      a.endsWith(Platform.pathSeparator) ? '$a$b' : '$a${Platform.pathSeparator}$b';

  Future<void> load() async {
    await AppDataDir.ensureMigrated();
    final localDir = Directory(_appDataDir);
    final localFile = File(_join(localDir.path, 'config.json'));

    if (await localFile.exists()) {
      try {
        final data = jsonDecode(await localFile.readAsString()) as Map<String, dynamic>;
        final basePath = data['base_path'] as String?;
        if (basePath != null && basePath.isNotEmpty) {
          // 新結構：data/config.json 優先；舊位置 config.json 相容讀取，存檔時遷移。
          final newFile = File(_join(_join(basePath, 'data'), 'config.json'));
          final oldFile = File(_join(basePath, 'config.json'));
          final File? mainFile = await newFile.exists()
              ? newFile
              : (await oldFile.exists() ? oldFile : null);
          if (mainFile != null) {
            _configPath = newFile.path;
            _legacyConfigPath =
                mainFile.path == newFile.path ? null : mainFile.path;
            config = AppConfig.fromJson(jsonDecode(await mainFile.readAsString()) as Map<String, dynamic>);
            config.basePath = basePath;
            unprotectSensitive(config);
            return;
          }
        }
      } catch (e) {
        debugPrint('[ConfigService] 載入設定失敗: $e');
      }
    }

    config = AppConfig();
    _configPath = null;
    notifyListeners();
  }

  Future<void> save() async {
    // basePath 空（手機首次啟動常見）→ 先給預設，否則下面靜默不寫，
    // 调用端以為存了（新手導引的 setupCompleted 就是這樣每啟動跳一次）。
    await ensureBasePath();
    final cfg = config;
    final basePath = cfg.basePath;

    // Ensure spotify_urls is synchronized from urlNames keys
    final urlList = cfg.urlNames.keys.toList();
    final json = cfg.toJson();
    json['spotify_urls'] = urlList;
    // 敏感欄位靜態加密（Windows DPAPI；非 Windows 維持明文）。
    protectSensitive(json);

    String savePath;
    if (_configPath != null) {
      savePath = _configPath!;
    } else if (basePath.isNotEmpty) {
      await Directory(basePath).create(recursive: true);
      savePath = _join(_join(basePath, 'data'), 'config.json');
      _configPath = savePath;

      final pointerDir = Directory(_appDataDir);
      await pointerDir.create(recursive: true);
      final pointerFile = File(_join(pointerDir.path, 'config.json'));
      // 保護：pointer 已存在就不覆寫。測試直接指派 config 後呼叫 save()
      // （_configPath 為 null 走此分支）會把正式 pointer 改到暫存目錄，
      // 下次啟動就會讀錯 basePath（實測污染事故）。
      if (!await pointerFile.exists()) {
        await pointerFile.writeAsString(jsonEncode({
          'base_path': basePath,
          'language': cfg.language,
        }));
      }
    } else {
      return;
    }

    // File lock to prevent concurrent writes from Python pipeline
    final lockFile = File('$savePath.lock');
    for (int i = 0; i < 100; i++) {  // wait up to ~10s
      if (!await lockFile.exists()) break;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    if (await lockFile.exists()) {
      // Stale lock: break it
      try { await lockFile.delete(); } catch (_) {}
    }
    try {
      await File(savePath).parent.create(recursive: true);
      await lockFile.writeAsString('');
      await File(savePath).writeAsString(jsonEncode(json));
      final legacy = _legacyConfigPath;
      if (legacy != null && legacy != savePath) {
        try {
          await File(legacy).delete();
        } catch (_) {}
        _legacyConfigPath = null;
      }
    } finally {
      try { await lockFile.delete(); } catch (_) {}
    }
    notifyListeners();
  }

  // ── 敏感欄位（金鑰類）靜態加密（SECURITY_PERF_REVIEW P1）──
  // 僅 Windows：DPAPI 綁使用者帳戶＋機器；其他平台維持明文。
  // 舊明文設定檔讀取照用，下次存檔自動升級成 `dpapi:` 值。
  static const List<String> _sensitiveKeys = [
    'groq_api_key',
    'stt_token',
    'github_token',
    // R11 Scrobble：兩個服務的憑證（Last.fm 三件套缺一不可上報）。
    'scrobble_lb_token',
    'scrobble_lfm_api_key',
    'scrobble_lfm_secret',
    'scrobble_lfm_sk',
    // R42：遠端同步 token 也是憑證（手機連線驗證用），一律加密落盤。
    'sync_server_token',
  ];

  /// toJson 之後呼叫：把敏感欄位換成 dpapi: 值（非 Windows／失敗維持原值）。
  static Map<String, dynamic> protectSensitive(Map<String, dynamic> json) {
    for (final k in _sensitiveKeys) {
      final v = json[k];
      if (v is String &&
          v.isNotEmpty &&
          !v.startsWith(SecretProtector.prefix)) {
        final p = SecretProtector.protect(v);
        if (p != null) json[k] = p;
      }
    }
    return json;
  }

  /// fromJson 之後呼叫：把敏感欄位解密（無 dpapi: 前綴＝舊明文照用；
  /// 解密失敗＝視同未設定，不把垃圾當金鑰）。
  static void unprotectSensitive(AppConfig cfg) {
    cfg.groqApiKey = SecretProtector.unprotect(cfg.groqApiKey);
    cfg.sttToken = SecretProtector.unprotect(cfg.sttToken);
    cfg.githubToken = SecretProtector.unprotect(cfg.githubToken);
    cfg.scrobbleLbToken = SecretProtector.unprotect(cfg.scrobbleLbToken);
    cfg.scrobbleLfmApiKey = SecretProtector.unprotect(cfg.scrobbleLfmApiKey);
    cfg.scrobbleLfmSecret = SecretProtector.unprotect(cfg.scrobbleLfmSecret);
    cfg.scrobbleLfmSk = SecretProtector.unprotect(cfg.scrobbleLfmSk);
    cfg.syncServerToken = SecretProtector.unprotect(cfg.syncServerToken);
  }

  /// 統一的 Spotify URL 註冊（桌面/手機通用，去重、自動存檔）
  /// 供桌面端 _registerSpotifyUrl、手機端 _syncPlaylists、Pipeline 共用
  static Future<void> registerSpotifyUrl(String url, String name) async {    final cfg = ConfigService.instance.config;
    final normalized = url.trim();
    if (normalized.isEmpty) return;
    if (cfg.urlNames.containsKey(normalized)) return;
    cfg.urlNames[normalized] = name;
    await ConfigService.instance.save();
  }
}
