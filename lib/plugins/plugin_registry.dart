import 'providers/lyrics_provider_registry.dart';

/// 插件能力別（對齊 Spotube per-capability plugin API 的窄介面思維）。
enum PluginCapability { lyrics, metadata, audioSource, tagWriter, streaming }

/// 插件清單條目：內建（引擎級）或來源級（provider，可開關）。
/// Phase B 的 JS 插件宿主將以同介面註冊（capability-scoped sandbox）。
class PluginEntry {
  final String id;
  final String name;
  final String version;
  final PluginCapability capability;
  final bool builtin;
  final String? description;

  /// 來源級才可開關（走 config.disabledSources）。
  final bool toggleable;

  const PluginEntry({
    required this.id,
    required this.name,
    required this.capability,
    this.version = '1.0.0',
    this.builtin = true,
    this.description = '',
    this.toggleable = false,
  });
}

/// 插件註冊表：單一真相清單（設定頁插件區、未來 `plugins` CLI、JS 宿主共用）。
class PluginRegistry {
  PluginRegistry._();
  static final instance = PluginRegistry._();

  final List<PluginEntry> _entries = <PluginEntry>[];

  List<PluginEntry> get all {
    if (_entries.isEmpty) _ensureBuiltins();
    return List.unmodifiable(_entries);
  }

  void register(PluginEntry e) {
    if (_entries.any((x) => x.id == e.id)) return;
    _entries.add(e);
  }

  void _ensureBuiltins() {
    // 來源級插件（可開關）＝歌詞 provider 註冊表的鏡像。
    LyricsProviderRegistry.instance.ensureDefaults();
    for (final p in LyricsProviderRegistry.instance.all) {
      register(PluginEntry(
        id: p.id,
        name: p.displayName,
        capability: PluginCapability.lyrics,
        builtin: false,
        toggleable: true,
        description: '歌詞來源（優先序 ${p.priority}）',
      ));
    }
    // 引擎級插件（唯讀列，展示能力組成）。
    register(const PluginEntry(
      id: 'core.audio',
      name: '音訊引擎（media_kit / mpv）',
      capability: PluginCapability.audioSource,
      version: '1.0.0',
      description: '播放、等化器、crossfade、gapless、串流 tee',
    ));
    register(const PluginEntry(
      id: 'core.tags',
      name: '標籤寫入器（Rust lofty）',
      capability: PluginCapability.tagWriter,
      version: '1.4.5',
      description: '下載完成嵌 ID3/MP4 標籤與封面（audiotags）',
    ));
    register(const PluginEntry(
      id: 'core.stream',
      name: '串流代理（StreamServer）',
      capability: PluginCapability.streaming,
      version: '1.0.0',
      description: '桌面 yt-dlp 串流＋手機 tee 邊播邊快取',
    ));
  }
}
