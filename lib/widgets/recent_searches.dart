import 'package:flutter/material.dart';

import '../services/search_history_service.dart' show suggestions;
import 'dark_theme.dart';

/// 「最近搜尋」chips 區＋輸入自動完成建議列（R4 原創、R10 自 search_screen
/// 抽成公開可測 widget）：資料與回呼全由畫面注入，不讀任何服務單例；
/// 歷史載入／增刪的重建由畫面端 ListenableBuilder 負責（傳入最新參數）。
class RecentSearches extends StatelessWidget {
  /// 是否顯示「最近搜尋」區（原 if (_showRecentSearches) 條件，畫面傳入）。
  final bool showRecentSearches;

  /// 搜尋歷史（最新在前）。
  final List<String> history;

  /// 別名候選（config.searchNames 的鍵與值）。
  final Iterable<String> aliases;

  /// 目前輸入框文字（建議列前綴）。
  final String query;

  /// 點擊 chip／建議列＝填入＋執行搜尋。
  final ValueChanged<String> onPick;

  /// 每顆小 X＝移除單筆歷史。
  final ValueChanged<String> onRemove;

  /// 尾端「全部清除」。
  final VoidCallback onClear;

  const RecentSearches({
    super.key,
    required this.showRecentSearches,
    required this.history,
    required this.aliases,
    required this.query,
    required this.onPick,
    required this.onRemove,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    // 原本兩棵樹是父 Column 的相鄰子節點；包一層 start 對齊、min 高的
    // Column 版面等價：非彈性子節點在直式 Column 的佔位與對齊相同。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showRecentSearches) _recentSearches(),
        _suggestions(),
      ],
    );
  }

  /// 「最近搜尋」chips 區：搜尋框有焦點且文字為空時顯示（手機／桌機共用）。
  /// 點擊 chip＝填入＋執行搜尋；每顆小 X＝移除單筆；尾端「全部清除」。
  Widget _recentSearches() {
    if (history.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('最近搜尋',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMuted)),
            const SizedBox(height: 6),
            ConstrainedBox(
              // 20 筆 chips 在窄螢幕可能換多行：限高可滾，360px 寬不溢出。
              constraints: const BoxConstraints(maxHeight: 168),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final q in history)
                      InputChip(
                        label: Text(q,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                        onPressed: () => onPick(q),
                        onDeleted: () => onRemove(q),
                        deleteIconColor: AppColors.textMuted,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                      ),
                    ActionChip(
                      label: const Text('全部清除',
                          style: TextStyle(fontSize: 12)),
                      onPressed: onClear,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    ),
                  ],
                ),
              ),
            ),
          ]),
    );
  }

  /// 輸入自動完成建議列：歷史優先、別名次之，上限 8 列密列。
  /// 純本地查表（不觸發網路搜尋）；點擊＝填入＋執行搜尋；空就不渲染。
  Widget _suggestions() {
    final sugg = suggestions(query, history, aliases);
    if (sugg.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      // 最多 8 列密列：限高可滾，窄螢幕也不把結果區擠到溢出。
      constraints: const BoxConstraints(maxHeight: 328),
      decoration: BoxDecoration(
        color: AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        children: [
          for (final s in sugg)
            ListTile(
              dense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12),
              leading: Icon(Icons.search_rounded,
                  size: 16, color: AppColors.textMuted),
              title: Text(s,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12)),
              onTap: () => onPick(s),
            ),
        ],
      ),
    );
  }
}
