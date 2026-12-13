import 'dart:io';

import 'package:flutter/services.dart';
import '../../services/config_service.dart';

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
