import 'package:flutter/material.dart';

import '../services/connectivity_service.dart';
import 'dark_theme.dart';

/// R2 頂欄離線膠囊：ConnectivityService 量到離線（lastKnown=false）才顯示。
/// 離線屬警告：用金（AppColors.warning），紅留給錯誤；寬度受限時縮字。
/// R10 起自 app.dart 原封抽成公開可測 widget（樹逐行不動，行為零改）。
class OfflineChip extends StatelessWidget {
  const OfflineChip({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ConnectivityService.instance,
      builder: (_, __) {
        if (ConnectivityService.instance.lastKnownOnline) {
          return const SizedBox.shrink();
        }
        return Container(
          margin: const EdgeInsets.only(left: 10),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          constraints: const BoxConstraints(maxWidth: 210),
          decoration: BoxDecoration(
            color: AppColors.warning.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(999),
            border:
                Border.all(color: AppColors.warning.withValues(alpha: 0.55)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off_rounded,
                  size: 13, color: AppColors.warning),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '離線中 · 佇列照播本機檔',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.warning),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
