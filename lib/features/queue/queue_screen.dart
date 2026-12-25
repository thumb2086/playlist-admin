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
    // R12：列 key 用「路徑＋出現序號」——ReorderableListView 靠 key 追蹤
    // 拖曳中的列，索引 key 在搬動後全部變名會讓 Flutter 誤判成移除＋插入；
    // 又因為佇列允許同一首歌加兩次，純 ValueKey(路徑) 會撞 key 直接丟例外，
    // 同路徑補出現序號（record 值組）保持唯一。
    final seen = <String, int>{};
    final rowKeys = <Object?>[];
    for (final p in _vm.paths) {
      final seq = (seen[p] ?? 0) + 1;
      seen[p] = seq;
      rowKeys.add((p, seq));
    }
    if (_vm.shuffle) {
      // R12 v1 從嚴：shuffleOrder 是排列，手動排序與其互動語意不清——
      // 隨機播放時退回普通 ListView（不可拖），列頂一行提示。
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 12, 2),
              child: Row(children: [
                Icon(Icons.shuffle_rounded,
                    size: 12, color: AppColors.textMuted),
                const SizedBox(width: 6),
                Text('隨機播放時不開放排序',
                    style:
                        TextStyle(fontSize: 10, color: AppColors.textMuted)),
              ]),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                itemCount: queue.length,
                itemBuilder: (ctx, i) => _row(i,
                    queue: queue,
                    isCur: i == cur,
                    keys: rowKeys,
                    reorderable: false),
              ),
            ),
          ]);
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      itemCount: queue.length,
      onReorder: (oldIndex, newIndex) {
        _vm.move(oldIndex, newIndex);
      },
      itemBuilder: (ctx, i) => _row(i,
          queue: queue,
          isCur: i == cur,
          keys: rowKeys,
          reorderable: true),
    );
  }

  /// 單列渲染（R12 抽出：可排序／shuffle 兩種清單共用）。
  /// [queue] 由 build 傳入（getter 每次都複製整份，不可在每列再取一次）；
  /// [reorderable]＝是否包拖把（ReorderableListView 才有作用）。
  Widget _row(int i,
      {required List<String> queue,
      required bool isCur,
      required List<Object?> keys,
      required bool reorderable}) {
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: CachedCover(
        url: _vm.coverAt(i),
        width: 36,
        height: 36,
        radius: 8,
        label: queue[i],
      ),
    );
    return ListTile(
      key: ValueKey(keys[i]),
      dense: true,
      leading: reorderable
          ? ReorderableDragStartListener(index: i, child: cover)
          : cover,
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
        // 離線可播標記（R2）：本機檔或快取已有 → 斷網也照播。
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
        // R12「播放下一首」：把這列搬到正在播放曲的下一格。
        // 正在播放那列與隨機播放下不顯示（move 會 no-op）。
        if (!isCur && !_vm.shuffle)
          IconButton(
            icon: Icon(Icons.skip_next_rounded,
                color: AppColors.textMuted, size: 18),
            tooltip: '播放下一首',
            onPressed: () => _vm.playNext(i),
          ),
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
  }
}
