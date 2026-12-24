import 'dart:io';

import '../../services/config_service.dart';
import '../../services/log_manager.dart';
import '../plugin_registry.dart';
import '../providers/lyrics_provider_registry.dart';
import 'js_lyrics_adapter.dart';
import 'js_plugin_manifest.dart';
import 'js_plugin_sandbox.dart';

/// JS 插件宿主：掃描 `<basePath>/plugins/<id>/`，把有效插件載入沙盒。
///
/// 支援能力（manifest.capability）：
/// - `lyrics`：以 JsLyricsAdapter 加入歌詞 provider 鏈
/// - `audioSource`：音源解析備援（YouTube 直連失敗後、relay 之前）
/// - `metadata`：標籤補充備援（Spotify cache 未命中後、檔名解析之前）
///
/// 插件資料夾結構：
/// ```
/// plugins/
///   my-plugin/
///     plugin.json   // manifest（id 需與資料夾同名）
///     main.js       // 進入點（manifest.entry）
/// ```
class JsPluginHost {
  JsPluginHost._();
  static final instance = JsPluginHost._();

  final Map<String, JsPluginSandbox> _sandboxes = {};

  /// 載入失敗原因（id → 原因），設定頁顯示用。
  final Map<String, String> loadErrors = {};

  String? _basePath;
  bool _loaded = false;

  bool get isLoaded => _loaded;
  List<String> get loadedIds => _sandboxes.keys.toList(growable: false);

  JsPluginSandbox? sandboxOf(String id) => _sandboxes[id];

  String pluginsDirPath(String basePath) => joinPath2(basePath, 'plugins');

  /// 掃描並載入全部插件。重複呼叫安全（冪等；reload 請用 [reloadAll]）。
  Future<void> loadAll(String basePath) async {
    if (_loaded) return;
    _basePath = basePath;
    final dir = Directory(pluginsDirPath(basePath));
    if (!dir.existsSync()) {
      _loaded = true;
      return;
    }
    for (final d in dir.listSync().whereType<Directory>()) {
      await _loadOne(d);
    }
    _loaded = true;
  }

  Future<void> reloadAll() async {
    final bp = _basePath;
    if (bp == null) return;
    for (final s in _sandboxes.values) {
      s.kill();
    }
    _sandboxes.clear();
    loadErrors.clear();
    _loaded = false;
    await loadAll(bp);
  }

  static PluginCapability _capabilityOf(String s) {
    switch (s) {
      case 'audioSource':
        return PluginCapability.audioSource;
      case 'metadata':
        return PluginCapability.metadata;
      default:
        return PluginCapability.lyrics;
    }
  }

  Future<void> _loadOne(Directory pluginDir) async {
    final dirId = JsPluginManifest.pluginDirId(pluginDir);
    final (manifest, error) = JsPluginManifest.load(pluginDir);
    if (manifest == null) {
      loadErrors[dirId] = error ?? '未知錯誤';
      return;
    }
    try {
      final code =
          File(joinPath2(pluginDir.path, manifest.entry)).readAsStringSync();
      final sandbox = await JsPluginSandbox.spawn(manifest, code);
      _sandboxes[manifest.id] = sandbox;
      if (manifest.capability == 'lyrics') {
        LyricsProviderRegistry.instance.register(JsLyricsAdapter(sandbox));
      }
      PluginRegistry.instance.register(PluginEntry(
        id: manifest.id,
        name: manifest.name,
        capability: _capabilityOf(manifest.capability),
        version: manifest.version,
        builtin: false,
        toggleable: true,
        description: 'JS 插件：${manifest.allowedDomains.join(', ')}',
      ));
      LogManager.instance
          .info('[插件] JS 插件已載入: ${manifest.id} v${manifest.version}');
    } catch (e) {
      loadErrors[manifest.id] = '$e';
      LogManager.instance.error('[插件] JS 插件載入失敗: ${manifest.id} — $e');
    }
  }

  /// 插件被停用（設定頁來源管理／CLI sources）就跳過。
  /// 設定未載入（測試環境）視同啟用。
  bool _enabled(String id) {
    try {
      return !ConfigService.instance.config.disabledSources.contains(id);
    } catch (_) {
      return true;
    }
  }

  /// 依能力取已載入沙盒（priority 越小越先；呼叫端逐個嘗試）。
  List<JsPluginSandbox> _byKind(String kind) {
    final out = <JsPluginSandbox>[];
    for (final s in _sandboxes.values) {
      if (!_enabled(s.manifest.id)) continue;
      if (s.providers.any((p) => p['kind'] == kind)) out.add(s);
    }
    out.sort((a, b) {
      int pri(JsPluginSandbox s) {
        for (final p in s.providers) {
          if (p['kind'] == kind) {
            final v = p['priority'];
            return v is num ? v.toInt() : 50;
          }
        }
        return 50;
      }

      return pri(a).compareTo(pri(b));
    });
    return out;
  }

  /// 音源解析備援：逐個（priority 由小到大）問 JS 插件，第一個回 url 的贏。
  /// 回 value 帶 url／headers（可空）／ext（可空）／plugin（id）。
  Future<Map<String, dynamic>?> resolveAudio(String query) async {
    if (query.trim().isEmpty) return null;
    for (final s in _byKind('audioSource')) {
      try {
        final v = await s.call('audioSource', <String, dynamic>{
          'query': query,
        }, timeout: const Duration(seconds: 15));
        if (v == null) continue;
        if (v['__error'] != null) continue;
        final url = v['url'];
        if (url is String && url.startsWith('http')) {
          return <String, dynamic>{
            ...v,
            'plugin': s.manifest.id,
          };
        }
      } catch (_) {
        // 沙盒逾時／已終止：換下一個。
      }
    }
    return null;
  }

  /// 標籤補充備援：逐個問 JS 插件，第一個回物件者勝（呼叫端只填空欄位）。
  Future<Map<String, dynamic>?> resolveMetadata(
      String stem, String? title, String? artist) async {
    for (final s in _byKind('metadata')) {
      try {
        final v = await s.call('metadata', <String, dynamic>{
          'stem': stem,
          'title': title,
          'artist': artist,
        }, timeout: const Duration(seconds: 20));
        if (v == null || v['__error'] != null) continue;
        return <String, dynamic>{...v, 'plugin': s.manifest.id};
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  void dispose() {
    for (final s in _sandboxes.values) {
      s.kill();
    }
    _sandboxes.clear();
    _loaded = false;
  }

  /// 供測試用：直接以 manifest＋code 載入（不掃資料夾）。
  Future<String?> loadFromMemory(
      JsPluginManifest manifest, String code) async {
    try {
      final sandbox = await JsPluginSandbox.spawn(manifest, code);
      _sandboxes[manifest.id] = sandbox;
      if (manifest.capability == 'lyrics') {
        LyricsProviderRegistry.instance.register(JsLyricsAdapter(sandbox));
      }
      return null;
    } catch (e) {
      return '$e';
    }
  }
}
