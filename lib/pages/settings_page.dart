import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../app.dart';
import '../models/config_model.dart';
import '../services/config_service.dart';
import '../services/cover_cache.dart';
import '../services/i18n.dart';
import '../services/library_doctor.dart';
import '../services/log_manager.dart';
import '../services/sync_server.dart';
import '../services/tunnel_service.dart';
import '../services/update_service.dart';
import '../services/version_checker.dart';
import '../widgets/dark_theme.dart';
import '../widgets/update_dialog.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late TextEditingController _basePathCtrl, _workersCtrl, _ffmpegCtrl,
      _lyricsFolderCtrl, _discordAppIdCtrl, _groqApiKeyCtrl, _groqBaseUrlCtrl, _jamRelayUrlCtrl;

  void _onConfigChanged() { if (mounted) setState(() {}); }

  @override
  void initState() {
    super.initState();
    final c = ConfigService.instance.config;
    _basePathCtrl = TextEditingController(text: c.basePath);
    _workersCtrl = TextEditingController(text: c.maxThreads.toString());
    _ffmpegCtrl = TextEditingController(text: c.ffmpegPath);
    _lyricsFolderCtrl = TextEditingController(text: c.lyricsFolderName);
    _discordAppIdCtrl = TextEditingController(text: c.discordApplicationId);
    _groqApiKeyCtrl = TextEditingController(text: c.groqApiKey);
    _groqBaseUrlCtrl = TextEditingController(text: c.groqBaseUrl);
    _jamRelayUrlCtrl = TextEditingController(text: c.jamRelayUrl);
    I18N.instance.addListener(_onConfigChanged);
    ConfigService.instance.addListener(_onConfigChanged);
  }

  @override
  void dispose() {
    I18N.instance.removeListener(_onConfigChanged);
    ConfigService.instance.removeListener(_onConfigChanged);
    _basePathCtrl.dispose(); _workersCtrl.dispose(); _ffmpegCtrl.dispose();
    _lyricsFolderCtrl.dispose(); _discordAppIdCtrl.dispose(); _groqApiKeyCtrl.dispose();
    _groqBaseUrlCtrl.dispose(); _jamRelayUrlCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final c = ConfigService.instance.config;
    c.basePath = _basePathCtrl.text;
    c.maxThreads = int.tryParse(_workersCtrl.text) ?? 4;
    c.ffmpegPath = _ffmpegCtrl.text;
    c.lyricsFolderName = _lyricsFolderCtrl.text.trim().isEmpty ? 'Lyrics' : _lyricsFolderCtrl.text.trim();
    c.discordApplicationId = _discordAppIdCtrl.text.trim();
    c.groqApiKey = _groqApiKeyCtrl.text.trim();
    c.groqBaseUrl = _groqBaseUrlCtrl.text.trim();
    c.jamRelayUrl = _jamRelayUrlCtrl.text.trim();
    ConfigService.instance.save();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('settings.saved')), duration: const Duration(seconds: 1)));
  }

  /// Toggle專用：只存當前config，不收割文字框。
  /// 舊寫法每個toggle都調_save()，打一半的路徑會被順手存掉。
  void _saveQuiet() {
    ConfigService.instance.save();
  }

  /// 內附 opencode skill → 全域目錄（~/.config/opencode/skills/<name>/）。
  /// 來源是打包進 app 的 assets（CI 從 .opencode/skills 同步，見 flutter-release.yml）。
  Future<void> _installSkill() async {
    const name = 'podcast-knowledge';
    try {
      final data = await rootBundle
          .loadString('assets/skills/$name/SKILL.md');
      final home = Platform.environment['USERPROFILE'] ??
          Platform.environment['HOME'] ??
          '';
      if (home.isEmpty) throw Exception('找不到家目錄');
      final sep = Platform.pathSeparator;
      final dest = Directory('$home$sep.config${sep}opencode${sep}skills$sep$name');
      await dest.create(recursive: true);
      await File('${dest.path}${sep}SKILL.md')
          .writeAsString(data, flush: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已安裝 $name（opencode 重啟後生效）'),
          duration: Duration(seconds: 3)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('安裝 Skill 失敗：$e'),
          duration: const Duration(seconds: 3)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ConfigService.instance.config;
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: ListView(children: [
        _Section(t('settings.general'), [
          if (!isMobile) _Field(t('settings.library_path'), _basePathCtrl, 'C:\\Users\\CPXru\\Music\\playlist-admin'),
          if (!isMobile) _Field(t('settings.thread_count'), _workersCtrl, '4'),
          if (!isMobile) _Field(t('settings.ffmpeg_path'), _ffmpegCtrl, 'bin/ffmpeg.exe'),
          // Language（同時決定 Spotify 回傳的 artist/專輯名語言：
          // 選繁中 → Spotify 回「周杰倫」；選 English → 回「Jay Chou」）
          _DropdownLabel(t('settings.language')),
          _Dropdown(
            value: I18N.instance.currentLang,
            items: const [DropdownMenuItem(value: 'zh-TW', child: Text('繁體中文')), DropdownMenuItem(value: 'en', child: Text('English'))],
            onChanged: (v) {
              I18N.instance.setLanguage(v);
              c.language = v;
              ConfigService.instance.save();
              // 語言變了 → Spotify 的 artist 名也變，清掉快取避免顯示舊譯名
              CoverCache.invalidate();
              setState(() {});
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('語言已切換，重新抓取的 Spotify 資料會用新語言'),
                duration: Duration(seconds: 2),
              ));
            },
          ),
          const SizedBox(height: 8),
          // Theme
          _DropdownLabel(t('settings.theme')),
          _Dropdown(
            value: c.theme,
            items: const [DropdownMenuItem(value: 'dark', child: Text('深色 / Dark')), DropdownMenuItem(value: 'light', child: Text('淺色 / Light'))],
            onChanged: (v) { c.theme = v; ConfigService.instance.save(); setState(() {}); },
          ),
          const SizedBox(height: 4),
          _Toggle(t('settings.debug_mode'), c.debugMode, (v) { c.debugMode = v; LogManager.instance.debugEnabled = v; _saveQuiet(); setState(() {}); }),
          if (!isMobile) _Toggle(t('settings.metadata_enrich'), c.enableMetadataEnrichment, (v) { c.enableMetadataEnrichment = v; _saveQuiet(); setState(() {}); }),
          _Toggle('播放時預取歌詞', c.enableRetroactiveLyrics, (v) { c.enableRetroactiveLyrics = v; _saveQuiet(); setState(() {}); }),
          _Toggle(t('settings.auto_update_check'), c.autoUpdateCheck, (v) { c.autoUpdateCheck = v; _saveQuiet(); setState(() {}); }),
          _Toggle('自動下載更新', c.autoDownloadUpdate, (v) { c.autoDownloadUpdate = v; _saveQuiet(); setState(() {}); }),
          _Toggle('接收 Beta 更新', c.receiveBetaUpdates, (v) { c.receiveBetaUpdates = v; _saveQuiet(); setState(() {}); }),
          const SizedBox(height: 4),
          const _DropdownLabel('串流音質'),
          _Dropdown(
            value: c.streamQuality,
            items: const [
              DropdownMenuItem(value: 'low', child: Text('省流量（≤96 kbps）')),
              DropdownMenuItem(value: 'standard', child: Text('標準')),
              DropdownMenuItem(value: 'high', child: Text('高音質（優先 opus ≥160k）')),
            ],
            onChanged: (v) { c.streamQuality = v; _saveQuiet(); setState(() {}); },
          ),
          const SizedBox(height: 4),
          const _DropdownLabel('統一響度（播放時套增益，不改檔案）'),
          _Dropdown(
            value: c.loudnessNormalization,
            items: const [
              DropdownMenuItem(value: 'off', child: Text('關閉')),
              DropdownMenuItem(value: 'quiet', child: Text('安靜（-23 LUFS）')),
              DropdownMenuItem(value: 'normal', child: Text('標準（-14 LUFS）')),
              DropdownMenuItem(value: 'loud', child: Text('響亮（-11 LUFS）')),
            ],
            onChanged: (v) { c.loudnessNormalization = v; _saveQuiet(); setState(() {}); },
          ),
          SizedBox(height: 4),
          _UpdateCheckRow(),
          SizedBox(height: 4),
          // 診斷匯出：當機/無聲抓不到現場時，把最新日誌分享出來（手機私有目錄
          // 檔案總管拿不到，只能走系統分享）。
          _ExportLogRow(),
          SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('新手導引', style: TextStyle(fontSize: 13)),
                Text('重看首次啟動的介紹與環境檢查',
                    style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: MainShell.startTour, // 逐頁導覽（每頁浮卡講功能）
              icon: const Icon(Icons.school_outlined, size: 16),
              label: const Text('開啟導引'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.text,
                side: BorderSide(color: AppColors.border),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
          ]),
          SizedBox(height: 4),
          if (!isMobile) Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('opencode Skill（RAG 知識檢索）', style: TextStyle(fontSize: 13)),
                Text('安裝 podcast-knowledge 到全域 ~/.config/opencode/skills',
                    style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: _installSkill, // 內附 skill → opencode v2 全域目錄
              icon: const Icon(Icons.terminal_rounded, size: 16),
              label: const Text('安裝 Skill'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.text,
                side: BorderSide(color: AppColors.border),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
          ]),
          const SizedBox(height: 4),
          // 電腦端開關：手機走區網一鍵同步（手機上不顯示，沒東西可服）。
          if (!kIsWeb &&
              (Platform.isWindows || Platform.isLinux || Platform.isMacOS))
            const _SyncServerRow(),
        ]),
        const SizedBox(height: 12),
        _Section(t('settings.lyrics_section'), [
          _Field(t('settings.lyrics_folder'), _lyricsFolderCtrl, 'Lyrics'),
        ]),
        const SizedBox(height: 12),
        if (!isMobile)
        _Section('Groq API (Podcast 轉錄)', [
          _Field('API Key (多個用逗號分隔)', _groqApiKeyCtrl, 'gsk_xxx,gsk_yyy'),
          const SizedBox(height: 4),
          const _DropdownLabel('Groq Base URL（轉錄與 RAG 問答端點）'),
          // 下拉兩個預設 + 自訂；自訂值在下方欄位輸入（按「儲存」生效）。
          _Dropdown(
            value: c.groqBaseUrl == AppConfig.defaultGroqBaseUrl
                ? 'router'
                : c.groqBaseUrl.isEmpty
                    ? 'official'
                    : 'custom',
            items: const [
              DropdownMenuItem(
                  value: 'router',
                  child: Text('推薦 router（自架中轉）')),
              DropdownMenuItem(
                  value: 'official', child: Text('官方 api.groq.com')),
              DropdownMenuItem(
                  value: 'custom', child: Text('自訂…（用下方欄位輸入）')),
            ],
            onChanged: (v) {
              final cfg = ConfigService.instance.config;
              if (v == 'router') {
                cfg.groqBaseUrl = AppConfig.defaultGroqBaseUrl;
                _groqBaseUrlCtrl.text = AppConfig.defaultGroqBaseUrl;
              } else if (v == 'official') {
                cfg.groqBaseUrl = '';
                _groqBaseUrlCtrl.text = '';
              }
              // custom：維持現值，等下方欄位輸入後按儲存。
              _saveQuiet();
              if (mounted) setState(() {});
            },
          ),
          _Field('自訂 Base URL', _groqBaseUrlCtrl,
              '貼你的 router 網址，如 https://my-router.example.com（留空 = 官方）'),
          SizedBox(height: 4),
          Text(
            '用推薦 router 時，上面的 Key 填 router 給的 ak_ 開頭金鑰（或 ROUTER_TOKEN）；'
            '上游多把 Groq key 的輪替/冷卻由 router 負責，官方模式則用一般 gsk_ key。',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 4),
          Text(
            '沒有 key 也能用，Podcast 會改用 YouTube 字幕',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
          ),
        ]),
        const SizedBox(height: 12),
        _LibraryHealthPanel(basePath: c.basePath),
        const SizedBox(height: 12),
        if (!isMobile)
        _Section('Discord Rich Presence', [
          _Field('Discord Application ID', _discordAppIdCtrl, '到 discord.com/developers 申請'),
          _Toggle('Discord Presence', c.discordPresenceEnabled, (v) {
            c.discordPresenceEnabled = v;
            _saveQuiet();
            setState(() {});
          }),
        ]),
        const SizedBox(height: 20),
        Center(
          child: Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [AppColors.accent, Color(0xFF169C46)]),
              borderRadius: BorderRadius.circular(10),
            ),
            child: ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.transparent, shadowColor: Colors.transparent,
                foregroundColor: Colors.black, padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 14),
              ),
              child: Text(t('settings.save'), style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ),
        const SizedBox(height: 24),
      ]),
    );
  }
}

/// 音訊庫健康檢查。
///
/// 為什麼需要：2026-10-15 修掉 12 個 bug，其中 8 個是 pipeline 回報
/// 「✅ 成功」但資料其實是壞的（83 個音檔損毀、分段覆蓋只剩結尾語、
/// 字幕被自動翻譯成英文…）。「檔案存在」不等於「資料正確」，
/// 所以把獨立標準做成按鈕，讓使用者隨時能驗，不用開終端機跑腳本。
class _LibraryHealthPanel extends StatefulWidget {
  final String basePath;
  const _LibraryHealthPanel({required this.basePath});

  @override
  State<_LibraryHealthPanel> createState() => _LibraryHealthPanelState();
}

class _LibraryHealthPanelState extends State<_LibraryHealthPanel> {
  bool _running = false;
  bool _fast = true;
  String _progress = '';
  DoctorReport? _report;
  String? _stt;

  String get _podDir =>
      '${widget.basePath}${Platform.pathSeparator}podcasts';

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _progress = '0 / 0';
      _stt = null;
    });
    final r = await LibraryDoctor.run(
      podcastsDir: _podDir,
      skipAudioProbe: _fast,
      onProgress: (d, t) {
        if (mounted) setState(() => _progress = '$d / $t');
      },
    );
    if (!mounted) return;
    final stt = await LibraryDoctor.probeStt();
    if (!mounted) return;
    setState(() {
      _report = r;
      _stt = stt;
      _running = false;
    });
    if (!r.isHealthy) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('檢查完成：${r.needsWork} 個項目需要處理'),
          backgroundColor: AppColors.accent,
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    return _Section('音訊庫健康檢查', [
      Row(children: [
        Expanded(
          child: Text(
            '檢查逐字稿覆蓋率、音檔完整性、內容品質與語言一致性',
            style: TextStyle(
                color: AppColors.textSecondary, fontSize: 11),
          ),
        ),
        Tooltip(
          message: '快速模式跳過 ffprobe（約 1 秒）',
          child: Checkbox(
            value: _fast,
            onChanged: _running
                ? null
                : (v) => setState(() => _fast = v ?? true),
          ),
        ),
        Text('快速', style: TextStyle(fontSize: 11)),
        const SizedBox(width: 8),
        ElevatedButton.icon(
          onPressed: _running ? null : _run,
          icon: Icon(_running ? Icons.hourglass_empty : Icons.health_and_safety,
              size: 18),
          label: Text(_running ? '檢查中...' : '檢查'),
          style: ElevatedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
        ),
      ]),
      if (_running) ...[
        SizedBox(height: 8),
        LinearProgressIndicator(value: null),
        SizedBox(height: 4),
        Text(_progress,
            style:
                TextStyle(fontSize: 11, color: AppColors.textSecondary)),
      ],
      if (r != null && !_running) ...[
        const SizedBox(height: 10),
        _row('音檔總數', '${r.totalAudio}'),
        _row('有逐字稿', '${r.withTranscript}  '
            '(${(r.totalAudio == 0 ? 0 : 100.0 * r.withTranscript / r.totalAudio).toStringAsFixed(2)}%)'),
        _row('缺逐字稿', '${r.missingTranscript}',
            bad: r.missingTranscript > 0),
        _row('損毀音檔', '${r.corruptAudio}', bad: r.corruptAudio > 0),
        _row('疑似截斷', '${r.truncatedTranscript}',
            bad: r.truncatedTranscript > 0),
        _row('疑似被翻譯', '${r.wrongLanguage}', bad: r.wrongLanguage > 0),
        if (_stt != null) _row('STT 額度', _stt!,
            bad: _stt!.startsWith('不可用')),
        const SizedBox(height: 6),
        Text(
          r.isHealthy ? '✅ 全部通過' : '⚠️  ${r.needsWork} 個項目需要處理'
              '（跑 playlist 補逐字稿即可修復）',
          style: TextStyle(
            fontSize: 12,
            color: r.isHealthy ? AppColors.accent : Colors.orange,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ]);
  }

  Widget _row(String label, String value, {bool bad = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          SizedBox(width: 110,
              child: Text(label,
                  style: TextStyle(
                      fontSize: 12, color: AppColors.textSecondary))),
          Text(value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: bad ? FontWeight.w700 : FontWeight.normal,
                color: bad ? Colors.orange : AppColors.text,
              )),
        ]),
      );
}

class _DropdownLabel extends StatelessWidget {
  final String text;
  const _DropdownLabel(this.text);
  @override
  Widget build(BuildContext context) {
    return Padding(padding: const EdgeInsets.only(bottom: 4), child:
      Text(text, style: TextStyle(color: AppColors.textSecondary, fontSize: 12)));
  }
}

class _Dropdown extends StatelessWidget {
  final String value;
  final List<DropdownMenuItem<String>> items;
  final ValueChanged<String> onChanged;
  const _Dropdown({required this.value, required this.items, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          dropdownColor: AppColors.surfaceLight,
          isExpanded: true,
          items: items,
          onChanged: (v) { if (v != null) { onChanged(v); } },
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String title; final List<Widget> children;
  const _Section(this.title, this.children);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        const SizedBox(height: 14), ...children,
      ]),
    );
  }
}

class _Field extends StatelessWidget {
  final String label; final TextEditingController controller; final String hint;
  const _Field(this.label, this.controller, this.hint);

  @override
  Widget build(BuildContext context) {
    return Padding(padding: const EdgeInsets.only(bottom: 10), child:
      TextField(controller: controller,
        decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()),
        style: const TextStyle(fontSize: 13),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  final String label; final bool value; final ValueChanged<bool> onChanged;
  const _Toggle(this.label, this.value, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: Text(label, style: const TextStyle(fontSize: 13)),
      value: value, onChanged: onChanged, dense: true, contentPadding: EdgeInsets.zero,
      activeTrackColor: AppColors.accent,
    );
  }
}

/// 手動檢查更新（自動檢查之外的按鈕）：
/// 有新版 → UpdateDialog（用戶主動按的，不理會 skippedVersion）；
/// 已最新 / 連線失敗 → snackbar 回報。
class _ExportLogRow extends StatefulWidget {
  const _ExportLogRow();
  @override
  State<_ExportLogRow> createState() => _ExportLogRowState();
}

class _ExportLogRowState extends State<_ExportLogRow> {
  bool _busy = false;

  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final p = LogManager.instance.latestLogPath;
      if (!mounted) return;
      if (p == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('沒有日誌檔（這次啟動還沒寫過日誌）'),
            duration: Duration(seconds: 2)));
        return;
      }
      await SharePlus.instance.share(
          ShareParams(files: [XFile(p)], text: 'playlist-admin 診斷日誌'));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('匯出失敗：$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('匯出診斷日誌', style: TextStyle(fontSize: 13)),
            Text('當機/無聲時把日誌分享出來抓現場',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
          ]),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _export,
          icon: const Icon(Icons.ios_share_rounded, size: 16),
          label: Text(_busy ? '準備中…' : '匯出'),
        ),
      ]),
    );
  }
}

/// 手動檢查更新（自動檢查之外的按鈕）：
/// 有新版 → UpdateDialog（用戶主動按的，不理會 skippedVersion）；
/// 已最新 / 連線失敗 → snackbar 回報。
class _UpdateCheckRow extends StatefulWidget {
  const _UpdateCheckRow();

  @override
  State<_UpdateCheckRow> createState() => _UpdateCheckRowState();
}

class _UpdateCheckRowState extends State<_UpdateCheckRow> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    if (VersionChecker.isDevBuild) {
      // 開發版不打 GitHub（版本號是本地隨便填的，比新舊沒意義）。
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                '開發版不檢查更新（目前版本 ${VersionChecker.currentVersion}）'),
            duration: const Duration(seconds: 2)));
      }
      return;
    }
    setState(() => _checking = true);
    try {
      final info = await VersionChecker.checkForUpdate();
      if (!mounted) return;
      if (info.hasUpdate) {
        // 自動下載更新開 → 背景直接下載，不彈對話框。
        if (ConfigService.instance.config.autoDownloadUpdate) {
          UpdateService.instance.startDownload(info);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('已開始背景下載更新，完成後會提示安裝'),
              duration: Duration(seconds: 2)));
        } else {
          showDialog(context: context, builder: (_) => UpdateDialog(info: info));
        }
      } else if (info.htmlUrl.isEmpty) {
        // checkForUpdate 失敗時回 htmlUrl='' 的空 VersionInfo。
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('檢查更新失敗：無法連線 GitHub'),
            duration: Duration(seconds: 2)));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('已是最新版本（${VersionChecker.currentVersion}）'),
            duration: const Duration(seconds: 2)));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('檢查更新', style: TextStyle(fontSize: 13)),
            Text('目前版本 ${VersionChecker.currentVersion}',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
          ]),
        ),
        OutlinedButton.icon(
          onPressed: _checking ? null : _check,
          icon: _checking
              ? const SizedBox(
                  width: 14, height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.system_update_rounded, size: 16),
          label: Text(_checking ? '檢查中…' : '檢查更新'),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.text,
            side: BorderSide(color: AppColors.border),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        ),
      ]),
    );
  }
}

/// 電腦端區網同步開關：打開後手機「音樂庫 → 從電腦同步」可一鍵拉歌。
/// 只在桌面顯示；開關持久化到 config（下次啟動自動接著服）。
class _SyncServerRow extends StatefulWidget {
  const _SyncServerRow();
  @override
  State<_SyncServerRow> createState() => _SyncServerRowState();
}

class _SyncServerRowState extends State<_SyncServerRow> {
  late final TextEditingController _tokenCtrl = TextEditingController(
      text: ConfigService.instance.config.syncServerToken);
  bool _toggling = false;
  String _url = '';
  bool _failed = false;
  // 多網卡時讓使用者切（宿舍乙太/熱點/虛擬網卡殘留，QR 指錯就掃了白掃）。
  List<String> _ips = [];
  String _ip = '';
  String _pairLink = '';
  // 配對碼 5 分鐘過期：常駐 QR 每 4 分鐘自動換一張，不用守著按鈕重產生。
  Timer? _pairTimer;

  bool get _on =>
      SyncServer.instance.isRunning ||
      ConfigService.instance.config.syncServerEnabled;

  Future<void> _refreshUrl() async {
    if (!SyncServer.instance.isRunning) {
      if (mounted) setState(() => _url = '');
      return;
    }
    final ips = await SyncServer.lanIps();
    if (!mounted) return;
    final ip = _ip.isNotEmpty && ips.contains(_ip)
        ? _ip
        : (ips.isNotEmpty ? ips.first : await SyncServer.lanIp());
    setState(() {
      _ips = ips;
      _ip = ip;
      _url = 'http://$ip:${SyncServer.instance.port}';
    });
  }

  void _pickIp(String ip) {
    setState(() {
      _ip = ip;
      _url = 'http://$ip:${SyncServer.instance.port}';
    });
  }

  /// OpenCode 式配對：產生一次性連結（5 分鐘、單次有效），手機掃 QR 或貼連結兌換。
  void _makePairLink() {
    if (!SyncServer.instance.isRunning) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('先打開同步開關再產生配對連結')));
      return;
    }
    final code = SyncServer.instance.createPairCode();
    _tokenCtrl.text = ConfigService.instance.config.syncServerToken;
    // 隧道有網址時用公開網址當配對連結主機（手機在任何網路都能兌換）；
    // 兌換回應還會帶區網清單，手機之後同區網會自動改走區網直連。
    final base = TunnelService.instance.tunnelUrl ?? _url;
    if (base.isEmpty) return;
    setState(() => _pairLink = '$base/auth/connect/$code');
  }

  void _onTunnelChanged() {
    if (!mounted) return;
    setState(() {});
    // 隧道網址一到就換一張配對 QR（主機改公開網址，遠端也掃得到）。
    if (TunnelService.instance.tunnelUrl != null &&
        SyncServer.instance.isRunning) {
      _makePairLink();
    }
  }

  Future<void> _toggle(bool v) async {
    if (_toggling) return;
    setState(() {
      _toggling = true;
      _failed = false;
    });
    try {
      if (v) {
        await SyncServer.instance.start();
        // 一律預設遠端隧道：同步開了就自動起隧道，不用另外開關。
        TunnelService.instance.start().catchError((_) => false);
      } else {
        await TunnelService.instance.stop();
        await SyncServer.instance.stop();
      }
      ConfigService.instance.config.syncServerEnabled = v;
      await ConfigService.instance.save();
      await _refreshUrl();
      if (v && mounted) _makePairLink();
    } catch (e) {
      if (mounted) {
        setState(() => _failed = true);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('啟動失敗：$e')));
      }
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  @override
  void initState() {
    super.initState();
    TunnelService.instance.addListener(_onTunnelChanged);
    _refreshUrl().then((_) {
      if (mounted && _on) _makePairLink();
    });
    _pairTimer = Timer.periodic(const Duration(minutes: 4), (_) {
      if (mounted && _on && SyncServer.instance.isRunning) _makePairLink();
    });
  }

  @override
  void dispose() {
    _pairTimer?.cancel();
    TunnelService.instance.removeListener(_onTunnelChanged);
    _tokenCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('手機同步', style: TextStyle(fontSize: 13)),
                  Text('掃 QR 配對：同區網自動直連，不在區網走遠端隧道',
                      style: TextStyle(
                          fontSize: 11, color: AppColors.textMuted)),
                ]),
          ),
          if (_toggling)
            const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
          else
            Switch(
              value: _on,
              activeTrackColor: AppColors.accent,
              onChanged: _toggle,
            ),
        ]),
        if (_on) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _tokenCtrl,
            obscureText: true,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              labelText: '同步 Token',
              hintText: '遠端接取必填；留空只限區網',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (v) async {
              ConfigService.instance.config.syncServerToken = v.trim();
              await ConfigService.instance.save();
            },
          ),
          const SizedBox(height: 8),
          // 遠端隧道一律自動開啟（同步開了就跟著起），不再有手動開關。
          Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('遠端隧道（OpenTunnel，自動）',
                        style: TextStyle(fontSize: 13)),
                    Text(
                      TunnelService.instance.sidecarAvailable
                          ? (TunnelService.instance.isStarting
                              ? '啟動中…'
                              : '同步開啟時自動啟動；同區網時手機會自動改走區網直連')
                          : '此版本未打包橋接程式，只能用區網同步',
                      style: TextStyle(
                          fontSize: 11, color: AppColors.textMuted),
                    ),
                  ]),
            ),
            if (TunnelService.instance.isStarting)
              SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          if (TunnelService.instance.tunnelUrl != null) ...[
            SizedBox(height: 6),
            SelectableText(TunnelService.instance.tunnelUrl!,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accent)),
            Text('手機掃下方配對 QR 即可，不用手填網址與 Token',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
          ],
        ],
        if (_failed)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('啟動失敗（port 可能被佔用），重開 app 再試',
                style: TextStyle(fontSize: 11, color: Colors.redAccent)),
          ),
        if (_url.isNotEmpty) ...[
          const SizedBox(height: 8),
          // 多 IP 切換（熱點 192.168.137.x vs 家裡 Wi-Fi，掃錯 QR 等於白掃）。
          if (_ips.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                children: [
                  for (final ip in _ips)
                    ChoiceChip(
                      label: Text(ip,
                          style: const TextStyle(fontSize: 11)),
                      selected: ip == _ip,
                      onSelected: (_) => _pickIp(ip),
                    ),
                ],
              ),
            ),
          // 區網網址只留手動資訊（主流程統一掃下方配對 QR）。
          Row(children: [
            Text('區網網址：',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
            const SizedBox(width: 6),
            Expanded(
              child: SelectableText(_url,
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent)),
            ),
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _url));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('已複製'), duration: Duration(seconds: 1)));
              },
              icon: const Icon(Icons.copy_rounded, size: 14),
              label: const Text('複製', style: TextStyle(fontSize: 12)),
            ),
          ]),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _makePairLink,
            icon: const Icon(Icons.qr_code_rounded, size: 16),
            label: const Text('重新產生配對 QR（5 分鐘有效）'),
          ),
          if (_pairLink.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              QrImageView(
                data: _pairLink,
                version: QrVersions.auto,
                size: 120,
                backgroundColor: Colors.white,
                eyeStyle: QrEyeStyle(color: Colors.black),
                dataModuleStyle:
                    QrDataModuleStyle(color: Colors.black),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('手機掃這個 QR 一鍵配對：',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.textMuted)),
                      const SizedBox(height: 4),
                      SelectableText(_pairLink,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.accent)),
                      const SizedBox(height: 4),
                      Text(
                          TunnelService.instance.tunnelUrl != null
                              ? '配對碼只能用一次、5 分鐘過期（QR 會自動換新），但配對成功後長期有效：手機之後自動連線，不用重掃。'
                              : '配對碼只能用一次、5 分鐘過期（QR 會自動換新），但配對成功後長期有效。遠端隧道還未就緒，這個 QR 目前只能在同區網掃；隧道好了會自動換上公開網址。',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.textMuted)),
                    ]),
              ),
            ]),
          ],
        ],
      ]),
    );
  }
}
