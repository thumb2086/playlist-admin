import 'package:flutter/material.dart';
import '../../widgets/dark_theme.dart';
import 'queue_viewmodel.dart';

/// 右側常駐佇列面板（Spotify 式三欄的右欄）：
/// 標題列（數量 / 清除 / 關閉）+ 佇列清單。桌機版由 MainShell.toggleQueue() 切換。
class QueuePanel extends StatefulWidget {
  final VoidCallback onClose;
  const QueuePanel({super.key, required this.onClose});

  @override
  State<QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends State<QueuePanel> {
  late final QueueViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = QueueViewModel();
  }

  @override
  void dispose() {
    _vm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _vm,
      builder: (context, _) => Container(
        width: 300,
        decoration: BoxDecoration(
          color: AppColors.card,
          border: Border(left: BorderSide(color: AppColors.border, width: 1)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 8, 4),
            child: Row(children: [
              Icon(Icons.queue_music_rounded, color: AppColors.textMuted, size: 18),
              const SizedBox(width: 8),
              Text('播放佇列 (${_vm.titles.length})',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const Spacer(),
              if (_vm.titles.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error, size: 18),
                  tooltip: '清除佇列',
                  onPressed: _vm.clear,
                ),
              IconButton(
                icon: Icon(Icons.close_rounded, color: AppColors.textMuted, size: 18),
                tooltip: '關閉面板',
                onPressed: widget.onClose,
              ),
            ]),
          ),
          Expanded(child: QueueList(viewModel: _vm)),
        ]),
      ),
    );
  }
}

/// 佇列清單本體：抽屜（手機）與右側面板（桌機）共用 — 可排序/點擊跳播/移除。
/// 未傳 viewModel 時自建並負責 dispose；面板傳入時共用面板的 VM。
class QueueList extends StatefulWidget {
  final QueueViewModel? viewModel;
  const QueueList({super.key, this.viewModel});

  @override
  State<QueueList> createState() => _QueueListState();
}

class _QueueListState extends State<QueueList> {
  late final QueueViewModel _vm;
  late final bool _ownsVm;

  @override
  void initState() {
    super.initState();
    _ownsVm = widget.viewModel == null;
    _vm = widget.viewModel ?? QueueViewModel();
    _vm.addListener(_onState);
  }

  @override
  void dispose() {
    _vm.removeListener(_onState);
    if (_ownsVm) _vm.dispose();
    super.dispose();
  }

  void _onState() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final queue = _vm.titles;
    final cur = _vm.currentIndex;
    if (queue.isEmpty) {
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.queue_music_rounded, size: 40, color: AppColors.borderLight),
        SizedBox(height: 12),
        Text('佇列是空的',
            style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
        SizedBox(height: 4),
        Text('播放歌曲後，下一首會照順序排在這裡',
            style: TextStyle(color: AppColors.textMuted, fontSize: 10)),
      ]));
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      itemCount: queue.length,
      onReorder: (oldIndex, newIndex) {
        _vm.move(oldIndex, newIndex);
      },
      itemBuilder: (ctx, i) {
        final isCur = i == cur;
        return ListTile(
          key: ValueKey('$i-${queue[i]}'),
          dense: true,
          leading: ReorderableDragStartListener(
            index: i,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: CachedCover(
                url: _vm.coverAt(i),
                width: 36,
                height: 36,
                radius: 8,
                label: queue[i],
              ),
            ),
          ),
          title: Row(children: [
            if (isCur) ...[
              const Icon(Icons.play_arrow_rounded,
                  color: AppColors.accent, size: 14),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Text(queue[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      color: isCur ? AppColors.accent : AppColors.text,
                      fontWeight:
                          isCur ? FontWeight.w600 : FontWeight.normal)),
            ),
            // 離線可播標記：本機檔或快取已有 → 斷網也照播。
            if (_vm.availableOffline(i)) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: '離線可播（本機／快取已有）',
                child: Icon(Icons.offline_pin_outlined,
                    color: AppColors.textMuted, size: 13),
              ),
            ],
          ]),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (!isCur)
              IconButton(
                icon: Icon(Icons.play_arrow_rounded,
                    color: AppColors.textMuted, size: 18),
                onPressed: () => _vm.jump(i),
              ),
            IconButton(
              icon: Icon(Icons.close_rounded,
                  color: AppColors.textMuted, size: 18),
              onPressed: () => _vm.remove(i),
            ),
          ]),
          onTap: isCur ? null : () => _vm.jump(i),
        );
      },
    );
  }
}
