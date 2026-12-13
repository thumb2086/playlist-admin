import 'sync_client.dart';

/// 播放來源解析的純函式集合（Phase 3-1）：只做字串/路徑/XML 解析，不碰播放器狀態。
/// PlayerController 保留同名 wrapper 委派，行為與呼叫端簽章不變。
class PlaybackSources {
  PlaybackSources._();

  /// 清掉串流查詢尾巴懸空分隔符（artists 空時曾產生「title - 」→ 404）。
  static String cleanStreamQuery(String query) =>
      query.trim().replaceAll(RegExp(r'\s*-\s*$'), '').trim();

  static String _stemOf(String path) =>
      Uri.file(path).pathSegments.last.replaceAll(RegExp(r'\.\w+$'), '');

  /// 檔名慣例「Artist - Title」：標題取第一段之後。
  static String titleFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) {
      return stem.split(' - ').sublist(1).join(' - ').trim();
    }
    return stem;
  }

  /// 檔名慣例「Artist - Title」：歌手取第一段。
  static String artistFromPath(String path) {
    final stem = _stemOf(path);
    if (stem.contains(' - ')) return stem.split(' - ').first.trim();
    return '';
  }

  /// RSS XML → 集數清單（title + audio URL），只留 .mp3/.m4a 或含 audio 者。
  static List<Map<String, String>> parseRssEpisodes(String xml) {
    final episodes = <Map<String, String>>[];
    final itemPattern = RegExp(r'<item>(.*?)</item>', dotAll: true);
    final titlePattern =
        RegExp(r'<title><!\[CDATA\[(.*?)\]\]></title>|<title>(.*?)</title>');
    final urlPattern = RegExp(r'<enclosure[^>]+url="([^"]+)"');
    for (final match in itemPattern.allMatches(xml)) {
      final item = match.group(1)!;
      final titleMatch = titlePattern.firstMatch(item);
      final title =
          (titleMatch?.group(1) ?? titleMatch?.group(2) ?? '').trim();
      final urlMatch = urlPattern.firstMatch(item);
      final url = urlMatch?.group(1) ?? '';
      if (url.isNotEmpty &&
          (url.endsWith('.mp3') || url.endsWith('.m4a') || url.contains('audio'))) {
        episodes.add({'title': title, 'url': url});
      }
    }
    return episodes;
  }

  /// RSS channel 層封面 fallback：itunes:image → image/url。
  static String? channelCoverFromRss(String xml) =>
      RegExp(r'<itunes:image[^>]*href="([^"]+)"').firstMatch(xml)?.group(1) ??
      RegExp(r'<image>\s*<url>([^<]+)</url>\s*</image>', dotAll: true)
          .firstMatch(xml)
          ?.group(1);

  /// 經電腦轉播 URL：基址正規化 + token 查詢參數（mpv 不能帶標頭）。
  static String relayUrl(String host, String q, {required String token}) {
    final base = SyncClient.baseOf(host);
    final t = token.isNotEmpty ? '&token=${Uri.encodeComponent(token)}' : '';
    return '$base/relay-stream?q=${Uri.encodeComponent(q)}$t';
  }

  /// show 提示對回訂閱 key（精確/雙向包含第一命中）；訂閱 keys 由呼叫端注入。
  static String matchSubscribedShow(String hint, Iterable<String> subKeys) {
    if (hint.isEmpty) return hint;
    for (final k in subKeys) {
      if (k == hint || k.contains(hint) || hint.contains(k)) return k;
    }
    return hint;
  }
}
