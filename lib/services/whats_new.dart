import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../version.dart';
import 'config_service.dart';
import 'version_checker.dart';

/// 首次啟動新版本時顯示一次「這次更新了什麼」。
///
/// 為什麼需要：v2.15.53~72 一天內發了 20 個版本，全部是修「逐字稿看起來
/// 成功但內容是壞的」這類問題——使用者從介面上完全看不出差別，
/// 只有版本說明才知道程式改了什麼。
///
/// 每個版本只跳一次：把看過的版本號記在 cache/whats_new.json，
/// 下次啟動若版本相同就不再跳。
///
/// 說明來源（依序）：程式內建 [notes]（舊版本手寫）→ GitHub Release
/// body（CI 從 tagged commit 的「更新說明」區塊擷取，缺區塊就阻擋發行，
/// 所以 Release body 必然有內容，不用另外手動附一次）。
/// 抓不到說明時記下「已嘗試」時間，24 小時內不重抓，避免每次啟動都打 API。
class WhatsNew {
  WhatsNew._();

  /// 版本 → 更新重點（依序顯示）。
  ///
  /// 新增版本的寫法：在最前面加一條，並把 [latest] 的值一起更新。
  static const Map<String, List<String>> notes = {
    '2.15.73': [
      '__H__新增：更新說明',
      '每次更新後第一次開啟程式，會跳出這個視窗告訴你這次改了什麼。'
          '每個版本只跳一次，之後啟動不再顯示。',
      '要新增說明：在 whats_new.dart 的 notes 最前面加一筆即可。',
    ],
    '2.15.72': [
      '__H__修正：每次 pipeline 都重複下載已存在的歌',
      'Windows 檔名非法字元（/ * : 等）落盤時會被替換，但比對「已有歌曲」'
          '時沒做同樣的替換，導致永遠匹配不上、每次都重抓。',
      '修正後：需下載數量從 9 首降到 3 首（那 6 首本來就存在）。',
    ],
    '2.15.71': [
      '__H__修正：空白歌名讓 yt-dlp 收到無效的 ytsearch1 查詢',
      'Spotify 偶爾給沒有標題的項目，會產生 '
          '"Unsupported url scheme: ytsearch1" 的莫名錯誤。',
    ],
    '2.15.70': [
      '__H__修正：yt-dlp 失敗訊息被「更新檢查」警告蓋掉',
      '你會看到「To suppress this warning…」這種沒有意義的訊息，'
          '真正的錯誤（例如 403 Forbidden）被藏起來了。',
    ],
    '2.15.69': [
      '__H__CLI 補上標準指令',
      'playlist-admin -v 現在會同時顯示 CLI 與 GUI 版本，並在不一致時提醒。'
          '另新增 -h / --help / update / where。',
    ],
    '2.15.68': [
      '__H__新增：音訊庫健康檢查（CLI doctor + 設定頁按鈕）',
      '用獨立標準驗證：逐字稿覆蓋率、音檔能否完整解碼、'
          '內容密度（字數 ÷ 片長）、語言是否被自動翻譯。',
      '修正：npm CLI 不再需要手動設定 PA_ROOT。',
    ],
    '2.15.67': [
      '__H__新增：doctor 命令（音訊庫健康檢查）',
      '一條指令驗整個庫，不用再寫臨時腳本。'
          '--fast 模式約 1 秒掃完 1899 個檔。',
    ],
  };

  static String get _current => appVersion.startsWith('v')
      ? appVersion.substring(1)
      : appVersion;

  static File get _store {
    final base = ConfigService.instance.config.basePath;
    final dir = Directory(
        '$base${Platform.pathSeparator}cache${Platform.pathSeparator}');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return File('${dir.path}whats_new.json');
  }

  static Map<String, dynamic> _readStore() {
    try {
      final f = _store;
      if (!f.existsSync()) return {};
      return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  static void _writeStore(Map<String, dynamic> j) {
    try {
      _store.writeAsStringSync(jsonEncode(j));
    } catch (_) {}
  }

  /// 讀出上次看過的版本號（沒有則回 null）。
  static String? _lastSeen() => _readStore()['last_seen'] as String?;

  static void _markSeen(String v) {
    final j = _readStore();
    j['last_seen'] = v;
    j['at'] = DateTime.now().toIso8601String();
    _writeStore(j);
  }

  /// 這個版本 24 小時內已經抓過說明了嗎（抓不到時避免每次啟動重抓）。
  static bool _checkedRecently(String v) {
    final j = _readStore();
    if (j['checked_version'] != v) return false;
    final at = DateTime.tryParse(j['checked_at'] as String? ?? '');
    if (at == null) return false;
    return DateTime.now().difference(at) < const Duration(hours: 24);
  }

  static void _markChecked(String v) {
    final j = _readStore();
    j['checked_version'] = v;
    j['checked_at'] = DateTime.now().toIso8601String();
    _writeStore(j);
  }

  /// 把 GitHub Release body（Markdown）清成對話框可顯示的條列。
  /// 標題回 `__H__` 前綴（與內建 notes 同慣例）；`* 項目 by @user in URL`
  /// 這類自動產生格式會去掉尾巴的 attribution 與連結，只留內容文字。
  static List<String> cleanReleaseNotes(String body) {
    final out = <String>[];
    var skipSection = false;
    final headingRe = RegExp(r'^#{1,6}\s+(.*)$');
    final bulletRe = RegExp(r'^[-*+]\s+(.*)$');
    for (final raw in body.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(line)) continue;
      if (line.startsWith('**Full Changelog**')) continue;
      final h = headingRe.firstMatch(line);
      if (h != null) {
        final title = h.group(1)!.replaceAll('**', '').trim();
        final lower = title.toLowerCase();
        if (lower.contains("what's changed")) {
          skipSection = false;
          continue;
        }
        if (lower.contains('new contributors')) {
          skipSection = true;
          continue;
        }
        skipSection = false;
        out.add('__H__$title');
        continue;
      }
      if (skipSection) continue;
      final b = bulletRe.firstMatch(line);
      var text = (b != null ? b.group(1)! : line).trim();
      text = text.replaceAll(RegExp(r'\s+by\s+@[\w-]+(?:\s+in\s+.*)?$'), '');
      text = text.replaceAll(RegExp(r'\s+in\s+https?://\S+.*$'), '');
      text = text.replaceAll(RegExp(r'\s+in\s+#\d+.*$'), '');
      text = text.replaceAll('**', '').replaceAll('`', '').trim();
      if (text.isEmpty) continue;
      out.add(text);
      if (out.length >= 40) break;
    }
    return out;
  }

  /// 純數字序比較（忽略非數字前綴，例如 v2.15.72）。
  static int _cmp(String a, String b) {
    int val(String s) {
      final m = RegExp(r'(\d+)').allMatches(s).map((e) => int.parse(e.group(1)!));
      final parts = m.take(3).toList();
      while (parts.length < 3) {
        parts.add(0);
      }
      return parts[0] * 1000000 + parts[1] * 1000 + parts[2];
    }

    final d = val(a) - val(b);
    return d == 0 ? a.compareTo(b) : d;
  }

  /// 在首個 frame 之後呼叫，避免在 build 期間操作 context。
  static void schedule(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => show(context));
  }

  /// 顯示更新說明對話框。
  static Future<void> show(BuildContext context) async {
    final cur = _current;
    if (cur.contains('-dev')) return;
    final last = _lastSeen();
    if (last != null && _cmp(cur, last) <= 0) return;

    final bundled = notes[cur];
    if (bundled != null && bundled.isNotEmpty) {
      _markSeen(cur);
      await _showDialog(context, cur, bundled);
      return;
    }

    // 沒有內建說明 → 抓 CI 自動產生的 Release body（依 tag）
    if (_checkedRecently(cur)) return;
    final body = await VersionChecker.fetchReleaseBody('v$cur');
    _markChecked(cur);
    final items =
        body == null ? const <String>[] : cleanReleaseNotes(body);
    if (items.isEmpty) return;
    _markSeen(cur);
    if (!context.mounted) return;
    await _showDialog(context, cur, items);
  }

  static Future<void> _showDialog(
      BuildContext context, String version, List<String> items) async {

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.auto_awesome, size: 32),
        title: Text('已更新到 v$version'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final t in items) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 3, right: 8),
                          child: Icon(Icons.circle, size: 7),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (t.startsWith('__H__'))
                                Text(t.substring(5),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold))
                              else
                                Text(t),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}