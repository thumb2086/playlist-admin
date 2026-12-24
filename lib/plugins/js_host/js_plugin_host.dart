import 'dart:io';

import '../../services/log_manager.dart';
import '../plugin_registry.dart';
import '../providers/lyrics_provider_registry.dart';
import 'js_lyrics_adapter.dart';
import 'js_plugin_manifest.dart';
import 'js_plugin_sandbox.dart';

/// JS 插件宿主：掃描 `<basePath>/plugins/<id>/`，把有效插件載入沙盒
/// 並以 JsLyricsAdapter 加入歌詞 provider 鏈。
///
/// 插件資料夾結構：
/// ```
/// plugins/
///   my-lyrics/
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
      LyricsProviderRegistry.instance.register(JsLyricsAdapter(sandbox));
      PluginRegistry.instance.register(PluginEntry(
        id: manifest.id,
        name: manifest.name,
        capability: PluginCapability.lyrics,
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
      LyricsProviderRegistry.instance.register(JsLyricsAdapter(sandbox));
      return null;
    } catch (e) {
      return '$e';
    }
  }
}
