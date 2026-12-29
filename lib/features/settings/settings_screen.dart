import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../app.dart';
import '../../models/config_model.dart';
import '../../services/config_service.dart';
import '../../services/discord_rpc_service.dart';
import '../../services/cover_cache.dart';
import '../../plugins/providers/lyrics_provider_registry.dart';
import '../../plugins/plugin_registry.dart';
import '../../plugins/js_host/js_plugin_host.dart';
import '../../services/i18n.dart';
import '../../services/log_manager.dart';
import '../../services/stream_server.dart';
import '../../services/player_controller.dart';
import '../../services/tunnel_service.dart';
import '../../services/tray_service.dart';
import '../../services/hotkey_service.dart';
import '../../services/version_checker.dart';
import '../../widgets/dark_theme.dart';
import '../../widgets/update_dialog.dart';
import 'settings_viewmodel.dart';
import 'sync_server_viewmodel.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late TextEditingController _basePathCtrl, _workersCtrl, _ffmpegCtrl,
      _lyricsFolderCtrl, _discordAppIdCtrl, _groqApiKeyCtrl, _groqBaseUrlCtrl, _jamRelayUrlCtrl,
      _groqConcurrencyCtrl, _sttBaseUrlCtrl, _sttTokenCtrl, _githubTokenCtrl, _streamCacheMbCtrl,
      _scrobbleLbTokenCtrl, _scrobbleLfmApiKeyCtrl, _scrobbleLfmSecretCtrl, _scrobbleLfmSkCtrl;
  final SettingsViewModel _vm = SettingsViewModel();

  void _onConfigChanged() { if (mounted) setState(() {}); }

  @override
  void initState() {
    super.initState();
    PlayerController.instance.refreshAudioDevices();
    final c = ConfigService.instance.config;
    _basePathCtrl = TextEditingController(text: c.basePath);
    _workersCtrl = TextEditingController(text: c.maxThreads.toString());
    _ffmpegCtrl = TextEditingController(text: c.ffmpegPath);
    _lyricsFolderCtrl = TextEditingController(text: c.lyricsFolderName);
    _discordAppIdCtrl = TextEditingController(text: c.discordApplicationId);
    _groqApiKeyCtrl = TextEditingController(text: c.groqApiKey);
    _groqBaseUrlCtrl = TextEditingController(text: c.groqBaseUrl);
    _jamRelayUrlCtrl = TextEditingController(text: c.jamRelayUrl);
    _groqConcurrencyCtrl = TextEditingController(text: c.groqConcurrency.toString());
    _sttBaseUrlCtrl = TextEditingController(text: c.sttBaseUrl);
    _sttTokenCtrl = TextEditingController(text: c.sttToken);
    _githubTokenCtrl = TextEditingController(text: c.githubToken);
    _streamCacheMbCtrl = TextEditingController(text: c.streamCacheMaxMb.toString());
    // R11 Scrobble 憑證欄（ obscured，值走 DPAPI 加密清單）。
    _scrobbleLbTokenCtrl = TextEditingController(text: c.scrobbleLbToken);
    _scrobbleLfmApiKeyCtrl = TextEditingController(text: c.scrobbleLfmApiKey);
    _scrobbleLfmSecretCtrl = TextEditingController(text: c.scrobbleLfmSecret);
    _scrobbleLfmSkCtrl = TextEditingController(text: c.scrobbleLfmSk);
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
    _groqConcurrencyCtrl.dispose(); _sttBaseUrlCtrl.dispose(); _sttTokenCtrl.dispose();
    _githubTokenCtrl.dispose(); _streamCacheMbCtrl.dispose();
    _scrobbleLbTokenCtrl.dispose(); _scrobbleLfmApiKeyCtrl.dispose();
    _scrobbleLfmSecretCtrl.dispose(); _scrobbleLfmSkCtrl.dispose();
    super.dispose();
  }

  void _save() {
    _vm.save(
      basePath: _basePathCtrl.text,
      workersText: _workersCtrl.text,
      ffmpegPath: _ffmpegCtrl.text,
      lyricsFolder: _lyricsFolderCtrl.text,
      discordAppId: _discordAppIdCtrl.text,
      groqApiKey: _groqApiKeyCtrl.text,
      groqBaseUrl: _groqBaseUrlCtrl.text,
      jamRelayUrl: _jamRelayUrlCtrl.text,
      groqConcurrencyText: _groqConcurrencyCtrl.text,
      sttBaseUrl: _sttBaseUrlCtrl.text,
      sttToken: _sttTokenCtrl.text,
      githubToken: _githubTokenCtrl.text,
      streamCacheMbText: _streamCacheMbCtrl.text,
      scrobbleLbToken: _scrobbleLbTokenCtrl.text,
      scrobbleLfmApiKey: _scrobbleLfmApiKeyCtrl.text,
      scrobbleLfmSecret: _scrobbleLfmSecretCtrl.text,
      scrobbleLfmSk: _scrobbleLfmSkCtrl.text,
    );
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('settings.saved')), duration: const Duration(seconds: 1)));
  }

  /// Toggle專用：只存當前config，不收割文字框。
  /// 舊寫法每個toggle都調_save()，打一半的路徑會被順手存掉。
  void _saveQuiet() => _vm.saveQuiet();

  /// 內附 opencode skill → 全域目錄（~/.config/opencode/skills/<name>/）。
  /// 來源是打包進 app 的 assets（CI 從 .opencode/skills 同步，見 flutter-release.yml）。
  Future<void> _installSkill() async {
    final msg = await _vm.installSkill();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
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
          if (!isMobile) _Field('管線下載併發（1–16）', _workersCtrl, '4'),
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
          const SizedBox(height: 8),
          // R43 配色調整：主燈色自選，存檔後 MainShell 重掛、全 App 套新色。
          _DropdownLabel('主燈色'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in AppColors.accentOptions.entries)
                _AccentSwatch(
                  color: e.value,
                  label: AppColors.accentLabels[e.key] ?? e.key,
                  selected: c.themeAccent == e.key,
                  onTap: () {
                    c.themeAccent = e.key;
                    ConfigService.instance.save();
                    setState(() {});
                  },
                ),
            ],
          ),
          const SizedBox(height: 4),
          _Toggle(t('settings.debug_mode'), c.debugMode, (v) { c.debugMode = v; LogManager.instance.debugEnabled = v; _saveQuiet(); setState(() {}); }),
          if (!isMobile) _Toggle(t('settings.metadata_enrich'), c.enableMetadataEnrichment, (v) { c.enableMetadataEnrichment = v; _saveQuiet(); setState(() {}); }),
          SizedBox(height: 4),
          // 診斷匯出：當機/無聲抓不到現場時，把最新日誌分享出來（手機私有目錄
          // 檔案總管拿不到，只能走系統分享）。
          const _ExportLogRow(),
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
        _Section('播放', [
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
          const _DropdownLabel('下載音質（Spotube 同款上限分級）'),
          _Dropdown(
            value: c.downloadQuality,
            items: const [
              DropdownMenuItem(value: 'low', child: Text('省流量（≤96 kbps）')),
              DropdownMenuItem(value: 'standard', child: Text('標準（≤160 kbps）')),
              DropdownMenuItem(value: 'high', child: Text('最高（不設限）')),
            ],
            onChanged: (v) { c.downloadQuality = v; _saveQuiet(); setState(() {}); },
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
          _Toggle('播放時預取歌詞', c.enableRetroactiveLyrics, (v) { c.enableRetroactiveLyrics = v; _saveQuiet(); setState(() {}); }),
          _Toggle('串流快取（本機代理快取串流音訊）', c.streamCacheEnabled, (v) { c.streamCacheEnabled = v; _saveQuiet(); setState(() {}); }),
          _Field('串流快取上限 MB', _streamCacheMbCtrl, '2048'),
          // 交叉淡入淡出（Spotube #3291 同款；桌面 v1，手機自動跳過）。
          const _DropdownLabel('交叉淡入淡出（曲末重疊播放）'),
          _Dropdown(
            value: c.crossfadeSec.toString(),
            items: const [
              DropdownMenuItem(value: '0', child: Text('關閉')),
              DropdownMenuItem(value: '3', child: Text('3 秒')),
              DropdownMenuItem(value: '5', child: Text('5 秒')),
              DropdownMenuItem(value: '8', child: Text('8 秒')),
            ],
            onChanged: (v) { c.crossfadeSec = int.tryParse(v) ?? 0; _saveQuiet(); setState(() {}); },
          ),
          // 音訊輸出裝置（Spotube 同款，桌面）：mpv 初始化後才有裝置清單。
          if (!kIsWeb &&
              !Platform.isAndroid &&
              !Platform.isIOS &&
              PlayerController.instance.audioDevices.isNotEmpty)
            _Dropdown(
              value: PlayerController.instance.audioDevice?.name ?? '',
              items: PlayerController.instance.audioDevices
                  .map((d) => DropdownMenuItem(value: d.name, child: Text(d.name, overflow: TextOverflow.ellipsis)))
                  .toList(),
              onChanged: (v) {
                final d = PlayerController.instance.audioDevices
                    .where((d) => d.name == v)
                    .firstOrNull;
                if (d != null) PlayerController.instance.setAudioDevice(d);
                setState(() {});
              },
            ),
          OutlinedButton.icon(
            onPressed: () async {
              await StreamServer.instance.clearCache();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('串流快取已清除'),
                        duration: Duration(seconds: 2)));
              }
              setState(() {});
            },
            icon: const Icon(Icons.cleaning_services_rounded, size: 16),
            label: Text('清除串流快取（${(StreamServer.instance.cacheBytes() / 1048576).toStringAsFixed(0)} MB）',
                style: const TextStyle(fontSize: 12)),
          ),
        ]),
        if (!isMobile) ...[
          const SizedBox(height: 12),
          _Section('系統整合', [
            _Toggle('系統托盤圖示（Windows）', c.trayEnabled, (v) {
              c.trayEnabled = v;
              _saveQuiet();
              setState(() {});
              unawaited(TrayService.instance.sync());
            }),
            _Toggle('全域快捷鍵（Ctrl+Alt+P 播放/暫停、Ctrl+Alt+←/→ 切歌）',
                c.globalHotkeysEnabled, (v) {
              c.globalHotkeysEnabled = v;
              _saveQuiet();
              setState(() {});
              unawaited(HotkeyService.instance.sync()
                  .then((_) { if (mounted) setState(() {}); }));
            }),
            // 註冊失敗（熱鍵被其他程式佔用）在 toggle 下方以小字可見（R3）。
            if (c.globalHotkeysEnabled &&
                HotkeyService.instance.lastRegisterError != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 2),
                child: Text(
                  HotkeyService.instance.lastRegisterError!,
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.warning),
                ),
              ),
          ]),
        ],
        const SizedBox(height: 12),
        _Section('更新', [
          _Toggle(t('settings.auto_update_check'), c.autoUpdateCheck, (v) { c.autoUpdateCheck = v; _saveQuiet(); setState(() {}); }),
          _Toggle('自動下載並安裝更新（桌面全自動，免按安裝精靈）', c.autoDownloadUpdate, (v) { c.autoDownloadUpdate = v; _saveQuiet(); setState(() {}); }),
          _Toggle('接收 Beta 更新', c.receiveBetaUpdates, (v) { c.receiveBetaUpdates = v; _saveQuiet(); setState(() {}); }),
          SizedBox(height: 4),
          const _UpdateCheckRow(),
        ]),
        const SizedBox(height: 12),
        _Section('歌詞與管線', [
          _Field(t('settings.lyrics_folder'), _lyricsFolderCtrl, 'Lyrics'),
          _Toggle('管線下載歌詞（音樂管線步驟 7）', c.enablePipelineLyricsDownload, (v) { c.enablePipelineLyricsDownload = v; _saveQuiet(); setState(() {}); }),
          const SizedBox(height: 8),
          // 插件清單（PluginRegistry 單一真相）：來源級可開關、引擎級唯讀。
          Text('插件（來源可開關；引擎級為唯讀資訊）',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
          ...() {
            final regs = LyricsProviderRegistry.instance;
            regs.ensureDefaults();
            final byId = {for (final p in regs.all) p.id: p};
            return PluginRegistry.instance.all.map((e) {
              final p = byId[e.id];
              if (p != null) {
                return _Toggle(
                  '${e.name}（${e.id}，優先 ${p.priority})',
                  p.enabled,
                  (v) {
                    final list = c.disabledSources;
                    if (v) {
                      list.remove(p.id);
                    } else if (!list.contains(p.id)) {
                      list.add(p.id);
                    }
                    _saveQuiet();
                    setState(() {});
                  },
                );
              }
              return _Toggle(
                '${e.name}（${e.capability.name})',
                true,
                (_) {},
              );
            }).toList();
          }(),
          // JS 插件宿主：資料夾位置、載入失敗原因、重載（插件沙盒 Phase B）。
          if (!isMobile) ...[
            const SizedBox(height: 8),
            Builder(builder: (ctx) {
              final basePath = ConfigService.instance.config.basePath;
              final host = JsPluginHost.instance;
              final dirText =
                  basePath.isEmpty ? '' : host.pluginsDirPath(basePath);
              final loadedCount = host.loadedIds.length;
              final errText = host.loadErrors.entries
                  .map((e) => '${e.key}: ${e.value}')
                  .join('；');
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        'JS 插件：已載入 $loadedCount 個 · 資料夾 $dirText（每個插件一個子資料夾，內含 plugin.json 與 main.js；網路僅限 manifest 允許的網域）',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textMuted)),
                    if (errText.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('載入失敗：$errText',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.orangeAccent)),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          await host.reloadAll();
                          if (ctx.mounted) setState(() {});
                        },
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('重新載入插件'),
                      ),
                    ),
                  ]);
            }),
          ],

        ]),
        const SizedBox(height: 12),
        if (!isMobile)
        _Section('Groq API (Podcast 轉錄)', [
          _SecretField('API Key (多個用逗號分隔)', _groqApiKeyCtrl, 'gsk_xxx,gsk_yyy'),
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
          const SizedBox(height: 8),
          _Field('STT 端點 Base URL（留空 = 直連官方 api.groq.com）', _sttBaseUrlCtrl, 'https://my-router.example.com'),
          _SecretField('STT Token（走中轉時必填，ak_ 開頭）', _sttTokenCtrl, 'router 給的 token'),
          _Field('Groq 併發（轉錄同時請求數 1–10）', _groqConcurrencyCtrl, '3'),
        ]),
        const SizedBox(height: 12),
        _Section('同步與 Jam', [
          _Field('Jam Relay URL（留空用內建預設）', _jamRelayUrlCtrl, 'wss://...'),
        ]),
        const SizedBox(height: 12),
        // R11 Scrobble（聽歌統計）：填哪個服務的憑證就報哪個（兩個都填就
        // 都報）；都不填或總開關關閉＝零上報。播滿一半或 4 分鐘（先到者）
        // 才計一次；離線自動進緩衝、回線上補送。
        _Section('Scrobble 聽歌統計', [
          _Toggle('啟用聽歌統計上報（ListenBrainz／Last.fm）', c.scrobbleEnabled,
              (v) { c.scrobbleEnabled = v; _saveQuiet(); setState(() {}); }),
          // R18：♥ 最愛同步（track.love/unlove）獨立開關——需上方
          // 總開關開＋Last.fm 三欄齊才實際作用；憑證不齊時可開但 no-op。
          _Toggle('同步最愛（♥）到 Last.fm（需 Last.fm 憑證齊）', c.scrobbleLove,
              (v) { c.scrobbleLove = v; _saveQuiet(); setState(() {}); }),
          _SecretField('ListenBrainz User Token', _scrobbleLbTokenCtrl,
              '到 listenbrainz.org/settings 的 User Token 頁取得'),
          _SecretField('Last.fm API Key', _scrobbleLfmApiKeyCtrl,
              '到 last.fm/api 申請 API 帳號取得'),
          _SecretField('Last.fm Shared Secret', _scrobbleLfmSecretCtrl,
              'API 帳號頁的 shared secret'),
          _SecretField('Last.fm Session Key', _scrobbleLfmSkCtrl,
              '走 auth 流程（auth.getSession）取得的 sk'),
          Text(
            '填哪個服務就報哪個（兩個都填就都報）；都不填＝不上報。'
            'ListenBrainz token 到 listenbrainz.org/settings 取得；'
            'Last.fm 要先到 last.fm/api 申請 API 帳號，再用 API key＋secret '
            '走 auth 取得 session key 貼上。離線時自動進緩衝，回線上補送。'
            '「同步最愛（♥）」只吃 Last.fm 憑證：按 ♥ 時標記／取消 Last.fm '
            '最愛（失敗不影響本機 ♥，也不會補送）。',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
          ),
        ]),
        const SizedBox(height: 12),
        _Section('GitHub', [
          _SecretField('GitHub Token（可空，提高檢查更新的 API 額度）', _githubTokenCtrl, 'ghp_...'),
        ]),
        const SizedBox(height: 12),
        _LibraryHealthPanel(basePath: c.basePath),
        const SizedBox(height: 12),
        if (!isMobile)
        _Section('Discord Rich Presence', [
          _Field('Discord Application ID', _discordAppIdCtrl, '到 discord.com/developers 申請'),
          _Toggle('Discord Presence（切換即時生效）', c.discordPresenceEnabled, (v) {
            c.discordPresenceEnabled = v;
            _saveQuiet();
            unawaited(DiscordRpcService.instance.attach(
              enabled: v,
              applicationId: c.discordApplicationId,
            ));
            setState(() {});
          }),
        ]),
        const SizedBox(height: 20),
        Center(
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [AppColors.accent, AppColors.accentPress]),
              borderRadius: BorderRadius.circular(10),
            ),
            child: ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.transparent, shadowColor: Colors.transparent,
                foregroundColor: AppColors.accentInk, padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 14),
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
  late final LibraryHealthViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = LibraryHealthViewModel(widget.basePath);
    _vm.addListener(_onVm);
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  Future<void> _run() async {
    final msg = await _vm.run();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor: AppColors.accent,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _vm.report;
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
            value: _vm.fast,
            onChanged: _vm.running
                ? null
                : (v) => _vm.setFast(v ?? true),
          ),
        ),
        Text('快速', style: TextStyle(fontSize: 11)),
        const SizedBox(width: 8),
        ElevatedButton.icon(
          onPressed: _vm.running ? null : _run,
          icon: Icon(_vm.running ? Icons.hourglass_empty : Icons.health_and_safety,
              size: 18),
          label: Text(_vm.running ? '檢查中...' : '檢查'),
          style: ElevatedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
        ),
      ]),
      if (_vm.running) ...[
        SizedBox(height: 8),
        LinearProgressIndicator(value: null),
        SizedBox(height: 4),
        Text(_vm.progress,
            style:
                TextStyle(fontSize: 11, color: AppColors.textSecondary)),
      ],
      if (r != null && !_vm.running) ...[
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
        if (_vm.stt != null) _row('STT 額度', _vm.stt!,
            bad: _vm.stt!.startsWith('不可用')),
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

/// R43 配色調整：主燈色色票按鈕（圓點＋名稱，選中時描邊＋淡底）。
class _AccentSwatch extends StatelessWidget {
  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _AccentSwatch({
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.16) : null,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? color : AppColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  color: selected ? AppColors.text : AppColors.textSecondary)),
        ]),
      ),
    );
  }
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


/// 秘密欄位（金鑰/Token）：預設遮擋，眼睛按鈕切換顯示。
class _SecretField extends StatefulWidget {
  final String label; final TextEditingController controller; final String hint;
  const _SecretField(this.label, this.controller, this.hint);
  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  bool _show = false;
  @override
  Widget build(BuildContext context) {
    return Padding(padding: const EdgeInsets.only(bottom: 10), child:
      TextField(controller: widget.controller, obscureText: !_show,
        decoration: InputDecoration(labelText: widget.label, hintText: widget.hint,
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            icon: Icon(_show ? Icons.visibility_off : Icons.visibility, size: 18),
            onPressed: () => setState(() => _show = !_show),
          )),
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
  late final ExportLogViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = ExportLogViewModel();
    _vm.addListener(_onVm);
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  Future<void> _export() async {
    final r = await _vm.export();
    if (r == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(r.msg),
        duration: Duration(seconds: r.secs > 0 ? r.secs : 4)));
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
          onPressed: _vm.busy ? null : _export,
          icon: const Icon(Icons.ios_share_rounded, size: 16),
          label: Text(_vm.busy ? '準備中…' : '匯出'),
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
  late final UpdateCheckViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = UpdateCheckViewModel();
    _vm.addListener(_onVm);
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  Future<void> _check() async {
    final r = await _vm.check();
    if (!mounted) return;
    if (r.kind == UpdateCheckOutcome.showUpdate) {
      showDialog(context: context, builder: (_) => UpdateDialog(info: r.info!));
    } else if (r.message.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r.message), duration: const Duration(seconds: 2)));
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
          onPressed: _vm.checking ? null : _check,
          icon: _vm.checking
              ? const SizedBox(
                  width: 14, height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.system_update_rounded, size: 16),
          label: Text(_vm.checking ? '檢查中…' : '檢查更新'),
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
  bool _showToken = false;
  late final SyncServerViewModel _vm;

  void _makePairLink() {
    final err = _vm.makePairLink();
    if (err != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }

  Future<void> _toggle(bool v) async {
    final err = await _vm.toggle(v);
    if (err != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(err)));
    }
  }

  @override
  void initState() {
    super.initState();
    _vm = SyncServerViewModel();
    _vm.onTokenSynced = (t) => _tokenCtrl.text = t;
    _vm.addListener(_onVm);
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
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
          if (_vm.toggling)
            const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
          else
            Switch(
              value: _vm.on,
              activeTrackColor: AppColors.accent,
              onChanged: _toggle,
            ),
        ]),
        if (_vm.on) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _tokenCtrl,
            obscureText: !_showToken,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              labelText: '同步 Token',
              hintText: '遠端接取必填；留空只限區網',
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_showToken ? Icons.visibility_off : Icons.visibility, size: 18),
                onPressed: () => setState(() => _showToken = !_showToken),
              ),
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
        if (_vm.failed)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('啟動失敗（port 可能被佔用），重開 app 再試',
                style: TextStyle(fontSize: 11, color: Colors.redAccent)),
          ),
        if (_vm.url.isNotEmpty) ...[
          const SizedBox(height: 8),
          // 多 IP 切換（熱點 192.168.137.x vs 家裡 Wi-Fi，掃錯 QR 等於白掃）。
          if (_vm.ips.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                children: [
                  for (final ip in _vm.ips)
                    ChoiceChip(
                      label: Text(ip,
                          style: const TextStyle(fontSize: 11)),
                      selected: ip == _vm.ip,
                      onSelected: (_) => _vm.pickIp(ip),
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
              child: SelectableText(_vm.url,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent)),
            ),
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _vm.url));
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
          if (_vm.pairLink.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              QrImageView(
                data: _vm.pairLink,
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
                      SelectableText(_vm.pairLink,
                          style: TextStyle(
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
