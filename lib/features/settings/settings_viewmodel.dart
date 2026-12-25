import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../../services/config_service.dart';
import '../../services/library_doctor.dart';
import '../../services/log_manager.dart';
import '../../services/update_service.dart';
import '../../services/version_checker.dart';

/// 設定頁主體邏輯（Phase 4）：文字控制器留在 Screen，VM 只收割值並存檔。
/// 子列（SyncServer/UpdateCheck/ExportLog/LibraryHealth）維持原 State，下一步再拆。
class SettingsViewModel {
  void save({
    required String basePath,
    required String workersText,
    required String ffmpegPath,
    required String lyricsFolder,
    required String discordAppId,
    required String groqApiKey,
    required String groqBaseUrl,
    required String jamRelayUrl,
    required String groqConcurrencyText,
    required String sttBaseUrl,
    required String sttToken,
    required String githubToken,
    required String streamCacheMbText,
    required String scrobbleLbToken,
    required String scrobbleLfmApiKey,
    required String scrobbleLfmSecret,
    required String scrobbleLfmSk,
  }) {
    final c = ConfigService.instance.config;
    c.basePath = basePath;
    c.maxThreads = int.tryParse(workersText) ?? 4;
    c.ffmpegPath = ffmpegPath;
    c.lyricsFolderName =
        lyricsFolder.trim().isEmpty ? 'Lyrics' : lyricsFolder.trim();
    c.discordApplicationId = discordAppId.trim();
    c.groqApiKey = groqApiKey.trim();
    c.groqBaseUrl = groqBaseUrl.trim();
    c.jamRelayUrl = jamRelayUrl.trim();
    c.groqConcurrency = (int.tryParse(groqConcurrencyText) ?? 3).clamp(1, 10);
    c.sttBaseUrl = sttBaseUrl.trim();
    c.sttToken = sttToken.trim();
    c.githubToken = githubToken.trim();
    c.streamCacheMaxMb = int.tryParse(streamCacheMbText) ?? 2048;
    // R11 Scrobble：憑證 trim 入 config（存檔時走 DPAPI 加密清單）。
    c.scrobbleLbToken = scrobbleLbToken.trim();
    c.scrobbleLfmApiKey = scrobbleLfmApiKey.trim();
    c.scrobbleLfmSecret = scrobbleLfmSecret.trim();
    c.scrobbleLfmSk = scrobbleLfmSk.trim();
    ConfigService.instance.save();
  }

  /// Toggle專用：只存當前config，不收割文字框。
  /// 舊寫法每個toggle都調save()，打一半的路徑會被順手存掉。
  void saveQuiet() {
    ConfigService.instance.save();
  }

  /// 內附 opencode skill → 全域目錄（~/.config/opencode/skills/<name>/）。
  /// 來源是打包進 app 的 assets（CI 從 .opencode/skills 同步，見 flutter-release.yml）。
  /// 回傳要顯示的 SnackBar 訊息。
  Future<String> installSkill() async {
    const name = 'podcast-knowledge';
    try {
      final data = await rootBundle.loadString('assets/skills/$name/SKILL.md');
      final home = Platform.environment['USERPROFILE'] ??
          Platform.environment['HOME'] ??
          '';
      if (home.isEmpty) throw Exception('找不到家目錄');
      final sep = Platform.pathSeparator;
      final dest =
          Directory('$home$sep.config${sep}opencode${sep}skills$sep$name');
      await dest.create(recursive: true);
      await File('${dest.path}${sep}SKILL.md').writeAsString(data, flush: true);
      return '已安裝 $name（opencode 重啟後生效）';
    } catch (e) {
      return '安裝 Skill 失敗：$e';
    }
  }
}


/// 音訊庫健康檢查子列狀態（Phase 4 settings 子列）。
class LibraryHealthViewModel extends ChangeNotifier {
  LibraryHealthViewModel(this._basePath);

  final String _basePath;
  bool running = false;
  bool fast = true;
  String progress = '';
  DoctorReport? report;
  String? stt;
  bool _disposed = false;

  String get _podDir => '$_basePath${Platform.pathSeparator}podcasts';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void setFast(bool v) {
    fast = v;
    _notify();
  }

  /// 回傳要顯示的 SnackBar 訊息（null=健康或無事發生）。
  Future<String?> run() async {
    if (running) return null;
    running = true;
    progress = '0 / 0';
    stt = null;
    _notify();
    final r = await LibraryDoctor.run(
      podcastsDir: _podDir,
      skipAudioProbe: fast,
      onProgress: (d, t) {
        progress = '$d / $t';
        _notify();
      },
    );
    if (_disposed) return null;
    final sttText = await LibraryDoctor.probeStt();
    if (_disposed) return null;
    report = r;
    stt = sttText;
    running = false;
    _notify();
    if (!r.isHealthy) {
      return '檢查完成：${r.needsWork} 個項目需要處理';
    }
    return null;
  }
}

/// 匯出診斷日誌子列狀態（Phase 4 settings 子列）。
class ExportLogViewModel extends ChangeNotifier {
  bool busy = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 回傳 (訊息, 秒數) 給 Screen 顯示 SnackBar；成功開啟分享回 null。
  Future<({String msg, int secs})?> export() async {
    if (busy) return null;
    busy = true;
    _notify();
    try {
      final p = LogManager.instance.latestLogPath;
      if (_disposed) return null;
      if (p == null) {
        return (msg: '沒有日誌檔（這次啟動還沒寫過日誌）', secs: 2);
      }
      await SharePlus.instance
          .share(ShareParams(files: [XFile(p)], text: 'playlist-admin 診斷日誌'));
      return null;
    } catch (e) {
      return (msg: '匯出失敗：$e', secs: 0);
    } finally {
      busy = false;
      _notify();
    }
  }
}

/// 手動檢查更新結果類型（Phase 4 settings 子列）。
enum UpdateCheckOutcome { message, showUpdate }

/// 手動檢查更新子列狀態（Phase 4 settings 子列）。
/// 有新版 → 回 showUpdate 由 Screen 彈 UpdateDialog（不理會 skippedVersion）；
/// 其餘回 message 由 Screen 顯示 SnackBar。
class UpdateCheckViewModel extends ChangeNotifier {
  bool checking = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<({UpdateCheckOutcome kind, String message, VersionInfo? info})>
      check() async {
    if (checking) {
      return (kind: UpdateCheckOutcome.message, message: '', info: null);
    }
    if (VersionChecker.isDevBuild) {
      // 開發版不打 GitHub（版本號是本地隨便填的，比新舊沒意義）。
      return (
        kind: UpdateCheckOutcome.message,
        message: '開發版不檢查更新（目前版本 ${VersionChecker.currentVersion}）',
        info: null
      );
    }
    checking = true;
    _notify();
    try {
      final info = await VersionChecker.checkForUpdate();
      if (_disposed) {
        return (kind: UpdateCheckOutcome.message, message: '', info: null);
      }
      if (info.hasUpdate) {
        // 自動下載更新開 → 背景直接下載，不彈對話框。
        if (ConfigService.instance.config.autoDownloadUpdate) {
          UpdateService.instance.startDownload(info);
          return (
            kind: UpdateCheckOutcome.message,
            message: '已開始背景下載更新，完成後會提示安裝',
            info: null
          );
        }
        return (kind: UpdateCheckOutcome.showUpdate, message: '', info: info);
      } else if (info.htmlUrl.isEmpty) {
        // checkForUpdate 失敗時回 htmlUrl='' 的空 VersionInfo。
        return (
          kind: UpdateCheckOutcome.message,
          message: '檢查更新失敗：無法連線 GitHub',
          info: null
        );
      } else {
        return (
          kind: UpdateCheckOutcome.message,
          message: '已是最新版本（${VersionChecker.currentVersion}）',
          info: null
        );
      }
    } finally {
      if (!_disposed) {
        checking = false;
        _notify();
      }
    }
  }
}
