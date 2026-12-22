import 'package:flutter/material.dart';

import '../../services/track_download_service.dart';
import '../../widgets/dark_theme.dart';

/// 下載佇列頁（Spotube DownloadsScreen 同款）：工具列「清除已完成」，
/// 每列進度條＋依狀態動作（下載中→取消／失敗·已取消→重試／→移除）。
class TrackDownloadsScreen extends StatelessWidget {
  const TrackDownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = TrackDownloadService.instance;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.text,
        title: const Text('下載佇列', style: TextStyle(fontSize: 16)),
        actions: [
          ListenableBuilder(
            listenable: svc,
            builder: (context, _) {
              final canClear = svc.tasks.any((t) => t.state == TrackDlState.done);
              if (!canClear) return const SizedBox.shrink();
              return TextButton(
                onPressed: svc.clearCompleted,
                child: const Text('清除已完成',
                    style: TextStyle(fontSize: 13, color: AppColors.accent)),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: svc,
        builder: (context, _) {
          final rows = svc.sorted;
          if (rows.isEmpty) {
            return Center(
              child: Text('沒有下載任務',
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: rows.length,
            itemBuilder: (context, i) => _row(context, rows[i]),
          );
        },
      ),
    );
  }

  Widget _row(BuildContext context, TrackDlTask t) {
    final stateText = switch (t.state) {
      TrackDlState.waiting => '排隊中',
      TrackDlState.running =>
        '下載中 ${(t.progress * 100).round()}%',
      TrackDlState.done => '完成',
      TrackDlState.cancelled => '已取消',
      TrackDlState.failed => t.error.isEmpty ? '失敗' : '失敗：${t.error}',
    };
    final stateColor = switch (t.state) {
      TrackDlState.done => AppColors.accent,
      TrackDlState.failed || TrackDlState.cancelled => AppColors.error,
      _ => AppColors.textMuted,
    };
    return Card(
      color: AppColors.surfaceLight,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(t.query,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
            ),
            const SizedBox(width: 8),
            Text(stateText,
                style: TextStyle(fontSize: 11, color: stateColor)),
          ]),
          const SizedBox(height: 8),
          if (t.state == TrackDlState.running)
            LinearProgressIndicator(
              value: t.progress.clamp(0.0, 1.0),
              minHeight: 3,
              backgroundColor: AppColors.border,
              color: AppColors.accent,
            )
          else if (t.state == TrackDlState.waiting)
            LinearProgressIndicator(
                minHeight: 3, backgroundColor: AppColors.border),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (t.state == TrackDlState.running ||
                t.state == TrackDlState.waiting)
              TextButton.icon(
                onPressed: () => TrackDownloadService.instance.cancel(t),
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('取消', style: TextStyle(fontSize: 12)),
              ),
            if (t.state == TrackDlState.failed ||
                t.state == TrackDlState.cancelled)
              TextButton.icon(
                onPressed: () => TrackDownloadService.instance.retry(t),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重試', style: TextStyle(fontSize: 12)),
              ),
            TextButton.icon(
              onPressed: () => TrackDownloadService.instance.remove(t),
              icon: const Icon(Icons.delete_outline_rounded, size: 16),
              label: const Text('移除', style: TextStyle(fontSize: 12)),
            ),
          ]),
        ]),
      ),
    );
  }
}
