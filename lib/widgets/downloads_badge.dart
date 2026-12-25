import 'package:flutter/material.dart';

import '../features/downloads/track_downloads_screen.dart';
import '../services/track_download_service.dart';
import 'dark_theme.dart';

/// R2 頂欄下載微標：有下載中/排隊任務才顯示 icon＋數字，點擊開下載頁。
/// R10 起自 app.dart 原封抽成公開可測 widget（樹逐行不動，行為零改）。
class DownloadsBadge extends StatelessWidget {
  const DownloadsBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TrackDownloadService.instance,
      builder: (_, __) {
        final active = TrackDownloadService.instance.tasks
            .where((t) =>
                t.state == TrackDlState.running ||
                t.state == TrackDlState.waiting)
            .length;
        if (active == 0) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Tooltip(
            message: '下載佇列：$active 首',
            waitDuration: const Duration(milliseconds: 300),
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const TrackDownloadsScreen())),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border:
                      Border.all(color: AppColors.accent.withValues(alpha: 0.55)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.download_rounded,
                        size: 13, color: AppColors.accent),
                    const SizedBox(width: 4),
                    Text('$active',
                        style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accent)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
