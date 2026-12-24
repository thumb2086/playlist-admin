import 'dart:convert';
import 'dart:io';

/// JS 插件 manifest（plugin.json）。
///
/// 設計對齊窄介面原則：插件只能宣告能力，不能要求特權。
/// 網路存取限定 [allowedDomains]（精確 host 或其子網域），沙盒強制執行。
class JsPluginManifest {
  /// 插件 id（等同資料夾名，用於 disabledSources 開關與日誌）。
  final String id;

  final String name;
  final String version;

  /// 插件 API 版本；目前只支援 1。
  final int api;

  /// 能力：目前支援 'lyrics'。
  final String capability;

  /// 進入點檔名（相對插件資料夾）。
  final String entry;

  /// 允許 fetch 的網域清單（精確 host 或 *.子網域語意）。
  final List<String> allowedDomains;

  final String? description;

  const JsPluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.api,
    required this.capability,
    required this.entry,
    required this.allowedDomains,
    this.description,
  });

  factory JsPluginManifest.fromJson(Map<String, dynamic> json, String dirId) {
    String str(Object? v, [String d = '']) =>
        v is String && v.isNotEmpty ? v : d;
    final domains = (json['allowedDomains'] as List?)
            ?.whereType<String>()
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    return JsPluginManifest(
      id: str(json['id'], dirId),
      name: str(json['name'], dirId),
      version: str(json['version'], '0.0.0'),
      api: (json['api'] as num?)?.toInt() ?? 1,
      capability: str(json['capability'], 'lyrics'),
      entry: str(json['entry'], 'main.js'),
      allowedDomains: domains,
      description: str(json['description']),
    );
  }

  bool get isSupportedApi => api == 1;

  /// 支援的能力：歌詞來源／音源解析／標籤補充。
  static const supportedCapabilities = {'lyrics', 'audioSource', 'metadata'};
  bool get isSupportedCapability => supportedCapabilities.contains(capability);

  /// 網域核對：精確相符，或以「.domain」結尾（子網域）。
  bool isDomainAllowed(String host) {
    final h = host.toLowerCase().trim();
    for (final d in allowedDomains) {
      if (h == d) return true;
      if (h.endsWith('.$d')) return true;
    }
    return false;
  }

  /// 讀取並驗證插件資料夾；回 null 表示無效（原因寫在 [error]）。
  static (JsPluginManifest?, String?) load(Dir pluginDir) {
    final manifestFile = File(joinPath2(pluginDir.path, 'plugin.json'));
    if (!manifestFile.existsSync()) {
      return (null, '缺 plugin.json');
    }
    try {
      final raw = manifestFile.readAsStringSync();
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final m = JsPluginManifest.fromJson(json, pluginDirId(pluginDir));
      if (m.id != pluginDirId(pluginDir)) {
        return (null, 'manifest id（${m.id}）與資料夾名不符');
      }
      if (!m.isSupportedApi) return (null, '不支援的 API 版本 ${m.api}');
      if (!m.isSupportedCapability) return (null, '不支援的能力 ${m.capability}');
      if (m.allowedDomains.isEmpty && m.capability == 'lyrics') {
        return (null, 'allowedDomains 不可為空（沙盒需要白名單）');
      }
      final entryFile = File(joinPath2(pluginDir.path, m.entry));
      if (!entryFile.existsSync()) return (null, '進入點 ${m.entry} 不存在');
      return (m, null);
    } catch (e) {
      return (null, 'plugin.json 解析失敗：$e');
    }
  }

  static String pluginDirId(Dir d) =>
      d.path.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;
}

// 本地小工具：避免整個 lib 拉 fs_paths（此檔在 isolate 也會用到）。
String joinPath2(String a, String b) {
  if (a.isEmpty) return b;
  final sep = Platform.pathSeparator;
  return a.endsWith(sep) ? '$a$b' : '$a$sep$b';
}

/// dart:io Directory 的別名（isolate 進入點檔案不便 import 名稱衝突時也好讀）。
typedef Dir = Directory;
