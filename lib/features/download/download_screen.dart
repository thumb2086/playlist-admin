import 'dart:async';
import 'package:flutter/material.dart';
import '../../services/i18n.dart';
import '../../services/download_service.dart';
import '../../services/podcast_service.dart';
import '../../models/podcast_search_result.dart';
import '../../widgets/dark_theme.dart';
import 'download_viewmodel.dart';
import '../../features/pipeline/pipeline_screen.dart';

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});
  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  int _tabIndex = 0;

  void _onI18n() { if (mounted) setState(() {}); }

  @override
  void initState() {
    super.initState();
    I18N.instance.addListener(_onI18n);
  }

  @override
  void dispose() {
    I18N.instance.removeListener(_onI18n);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _tabButton(0, Icons.podcasts, t('download.tab_podcast')),
                _tabButton(1, Icons.music_note, t('download.tab_song')),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: const [
                _PodcastTab(),
                _SongDownloadTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabButton(int index, IconData icon, String label) {
    final selected = _tabIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _tabIndex = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppColors.card : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: selected ? AppColors.accent : AppColors.textMuted),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: selected ? AppColors.text : AppColors.textMuted,
              )),
            ],
          ),
        ),
      ),
    );
  }
}


class _PodcastTab extends StatefulWidget {
  const _PodcastTab();
  @override
  State<_PodcastTab> createState() => _PodcastTabState();
}

class _PodcastTabState extends State<_PodcastTab> {
  final _searchCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  late final PodcastDownloadViewModel _vm;
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _vm = PodcastDownloadViewModel();
    _vm.addListener(_onVm);
    _vm.onLogsFlushed = _scrollLogs;
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _searchCtrl.dispose();
    _urlCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  void _scrollLogs() {
    if (_scrollCtrl.hasClients) {
      final pos = _scrollCtrl.position;
      if (pos.hasContentDimensions && pos.maxScrollExtent - pos.pixels <= 200) {
        try { _scrollCtrl.jumpTo(pos.maxScrollExtent); } catch (_) {}
      }
    }
  }

  void _searchPodcasts() => _vm.searchPodcasts(_searchCtrl.text);

  void _selectPodcast(PodcastSearchResult pod) =>
      _vm.selectPodcast(pod, setSearchText: (t) => _searchCtrl.text = t);

  void _loadFromHistory(String title) {
    final url = _vm.history[title];
    if (url == null) return;
    _searchCtrl.text = title;
    _urlCtrl.text = url;
    _vm.fetchByUrl(url);
  }

  void _fetchByUrl() => _vm.fetchByUrl(_urlCtrl.text);

  @override
  Widget build(BuildContext context) {
    final activeJobs = _vm.jobs.where((j) => !j.done && !j.failed).toList();
    final activeCount = activeJobs.length;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
          child: Column(
            children: [
              if (_vm.history.isNotEmpty) ...[
                SizedBox(
                  height: 32,
                  child: Row(
                    children: [
                      Icon(Icons.history, size: 14, color: AppColors.textMuted),
                      const SizedBox(width: 6),
                      Expanded(
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: null,
                            hint: Text(t('download.podcast_history_hint'), style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
                            isExpanded: true,
                            style: TextStyle(fontSize: 12, color: AppColors.text),
                            items: _vm.history.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.key, overflow: TextOverflow.ellipsis))).toList(),
                            onChanged: (v) { if (v != null) _loadFromHistory(v); },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Expanded(child: TextField(controller: _searchCtrl,
                    decoration: InputDecoration(hintText: t('download.podcast_search_hint'), prefixIcon: Icon(Icons.search, size: 18), border: OutlineInputBorder()),
                    style: TextStyle(fontSize: 13), onSubmitted: (_) => _searchPodcasts())),
                  SizedBox(width: 10),
                  _ActionBtn(t('download.search'), Icons.search, _searchPodcasts, _vm.searching, isPrimary: true),
                ],
              ),
              SizedBox(height: 6),
              GestureDetector(
                onTap: () => _vm.setShowUrlInput(!_vm.showUrlInput),
                child: Row(children: [
                  Icon(Icons.link, size: 12, color: AppColors.textMuted),
                  const SizedBox(width: 4),
                  Text(_vm.showUrlInput ? t('download.hide_url_input') : t('download.use_rss_url'), style: const TextStyle(color: AppColors.accent, fontSize: 11)),
                ]),
              ),
              if (_vm.showUrlInput) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: TextField(controller: _urlCtrl,
                      decoration: InputDecoration(hintText: t('download.podcast_hint'), prefixIcon: const Icon(Icons.rss_feed, size: 18), border: const OutlineInputBorder()),
                      style: const TextStyle(fontSize: 13), onSubmitted: (_) => _fetchByUrl())),
                    const SizedBox(width: 10),
                    _ActionBtn(t('download.fetch'), Icons.download, _fetchByUrl, _vm.loading),
                  ],
                ),
              ],
],
            ),
          ),
        if (_vm.subscriptions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.notifications_active, size: 14, color: AppColors.chartFlac),
                const SizedBox(width: 4),
                Text('已訂閱 (${_vm.subscriptions.length})', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const Spacer(),
                SizedBox(
                  height: 26,
                  child: ElevatedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('流程總覽')), body: const PipelinePage())),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 12),
                    label: const Text('Podcast 流程', style: TextStyle(fontSize: 10)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.chartFlac, foregroundColor: AppColors.accentInk,
                      padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              ..._vm.subscriptions.entries.map((e) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  Icon(PodcastService.isYtChannelUrl(e.value)
                      ? Icons.smart_display
                      : Icons.podcasts,
                      size: 14,
                      color: PodcastService.isYtChannelUrl(e.value)
                          ? AppColors.chartCoral
                          : AppColors.textMuted),
                  const SizedBox(width: 6),
                  Expanded(child: Text(e.key, style: const TextStyle(fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  SizedBox(
                    height: 22,
                    child: TextButton(
                      onPressed: () {
                        _searchCtrl.text = e.key;
                        _urlCtrl.text = e.value;
                        _fetchByUrl();
                      },
                      child: const Text('檢視', style: TextStyle(fontSize: 10, color: AppColors.accent)),
                    ),
                  ),
                  SizedBox(
                    height: 22,
                    child: TextButton(
                      onPressed: () => _vm.toggleSubscription(e.key, e.value),
                      child: Text('取消訂閱', style: TextStyle(fontSize: 10, color: Colors.red[300])),
                    ),
                  ),
                ]),
              )),
            ]),
          ),
        ],
        if (_vm.searchResults.isNotEmpty && _vm.episodes.isEmpty)
          Expanded(flex: 5, child: ListView.builder(
            itemCount: _vm.searchResults.length,
            itemBuilder: (ctx, i) {
              final pod = _vm.searchResults[i];
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
                child: ListTile(
                  dense: true,
                  leading: Container(width: 40, height: 40, decoration: BoxDecoration(color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.podcasts, size: 20, color: AppColors.textMuted)),
                  title: Text(pod.title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(pod.author, style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                  trailing: Icon(Icons.chevron_right, size: 16, color: AppColors.textMuted),
                  onTap: () => _selectPodcast(pod),
                ),
              );
            },
          )),
        if (_vm.podcastTitle.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(_vm.podcastTitle, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                SizedBox(
                  height: 26,
                  child: ElevatedButton.icon(
                    onPressed: () => _vm.toggleSubscription(_vm.podcastTitle, _vm.currentRssUrl),
                    icon: Icon(_vm.isSubscribed(_vm.podcastTitle) ? Icons.notifications_off : Icons.notifications_none, size: 12),
                    label: Text(_vm.isSubscribed(_vm.podcastTitle) ? '訂閱中' : '訂閱', style: const TextStyle(fontSize: 10)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _vm.isSubscribed(_vm.podcastTitle) ? AppColors.accentDim : AppColors.surfaceLight,
                      foregroundColor: _vm.isSubscribed(_vm.podcastTitle) ? AppColors.accent : AppColors.text,
                      padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact),
                  ),
                ),
                const SizedBox(width: 4),
                if (_vm.episodes.isNotEmpty) ...[
                  SizedBox(height: 28, child: DropdownButton<int>(
                    value: _vm.maxEpisodes, underline: const SizedBox(),
                    items: [
                      ...[50, 100, 200, 500].map((n) => DropdownMenuItem(value: n, child: Text('$n', style: const TextStyle(fontSize: 11)))),
                      DropdownMenuItem(value: _vm.episodes.length, child: const Text('全部', style: TextStyle(fontSize: 11))),
                    ],
                    onChanged: (v) { if (v != null) _vm.setMaxEpisodes(v); },
                  )),
                  TextButton.icon(
                    onPressed: _vm.selectAll,
                    icon: Icon(_vm.selected.length == _vm.displayEpisodes.length ? Icons.deselect : Icons.select_all, size: 14),
                    label: Text(_vm.selected.length == _vm.displayEpisodes.length ? t('download.deselect_all') : t('download.select_all'), style: const TextStyle(fontSize: 11)),
                  ),
                  if (_vm.selected.isNotEmpty)
                    _ActionBtn('${t('download.dl_selected')} (${_vm.selected.length})', Icons.download, _vm.downloadSelected, false, isPrimary: true),
                ],
              ]),
              Text('${_vm.episodes.length} 集  · 顯示 ${_vm.displayEpisodes.length} 集', style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
            ]),
          ),
        if (_vm.episodes.isNotEmpty)
          Expanded(flex: 3, child: ListView.builder(
            itemCount: _vm.displayEpisodes.length,
            itemBuilder: (ctx, i) {
              // _vm.displayEpisodes 恆為 _vm.episodes 前綴：直接用 i，不 take().toList() + indexOf。
              final ep = _vm.episodes[i];
              final origIndex = i;
              final alreadyDl = _vm.isDownloaded(origIndex);
              final selected = _vm.selected.contains(origIndex);
              final isActive = activeJobs.any((j) => j.title == ep.title);
              final job = _vm.jobs.where((j) => j.title == ep.title).lastOrNull;
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: AppColors.card, borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: selected ? AppColors.accent.withValues(alpha: 0.4) : (alreadyDl ? AppColors.accent.withValues(alpha: 0.15) : AppColors.border)),
                ),
                child: ListTile(
                  dense: true,
                  leading: isActive
                      ? Container(width: 32, height: 32, decoration: BoxDecoration(color: AppColors.accentDim, borderRadius: BorderRadius.circular(8)),
                          child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, value: job!.progress)))
                      : GestureDetector(
                          onTap: () => _vm.toggleSelect(origIndex),
                          child: Container(width: 32, height: 32,
                            decoration: BoxDecoration(color: alreadyDl ? AppColors.accentDim : (selected ? AppColors.accentDim : AppColors.surfaceLight),
                                borderRadius: BorderRadius.circular(8),
                                border: selected ? Border.all(color: AppColors.accent, width: 2) : null),
                            child: Icon(alreadyDl ? Icons.check_circle : (selected ? Icons.check : Icons.headphones),
                                size: 16, color: alreadyDl ? AppColors.accent : (selected ? AppColors.accent : AppColors.textMuted)),
                          ),
                        ),
                  title: Row(children: [
                    Expanded(child: Text(ep.title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    if (alreadyDl) Container(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(color: AppColors.accentDim, borderRadius: BorderRadius.circular(4)),
                        child: const Text('✓', style: TextStyle(color: AppColors.accent, fontSize: 9))),
                  ]),
                  subtitle: ep.pubDate != null ? Text(ep.pubDate!, style: TextStyle(fontSize: 10, color: AppColors.textMuted)) : null,
                  trailing: isActive
                      ? Text('${(job!.progress * 100).toStringAsFixed(0)}%', style: const TextStyle(color: AppColors.accent, fontSize: 10))
                      : (alreadyDl ? const Icon(Icons.check_circle, size: 16, color: AppColors.accent)
                          : IconButton(icon: const Icon(Icons.download, size: 18), color: AppColors.accent, onPressed: () => _vm.downloadEpisode(origIndex))),
                  onTap: () => _vm.toggleSelect(origIndex),
                ),
              );
            },
          )),
        if (_vm.episodes.isEmpty && _vm.searchResults.isEmpty)
          Expanded(flex: 3, child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.podcasts, size: 48, color: AppColors.textMuted.withValues(alpha: 0.3)),
            const SizedBox(height: 8),
            Text(t('download.podcast_search_empty'), style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
          ]))),
        if (activeCount > 0) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _vm.jobs.fold(0.0, (sum, j) => sum + j.progress) / (_vm.jobs.isNotEmpty ? _vm.jobs.length : 1),
              backgroundColor: AppColors.surfaceLight,
              valueColor: const AlwaysStoppedAnimation(AppColors.accent),
              minHeight: 8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${_vm.jobs.where((j) => j.done || j.failed).length}/${_vm.jobs.length}  正在下載: ${activeJobs.firstOrNull?.title ?? ''}',
            style: TextStyle(color: AppColors.textMuted, fontSize: 11),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (activeCount > 0 || _vm.jobs.where((j) => j.done || j.failed).isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.download, size: 14, color: AppColors.accent),
                const SizedBox(width: 6),
                Text('下載佇列 (${_vm.jobs.length})', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const Spacer(),
                if (activeCount > 0)
                  SizedBox(height: 24, child: ElevatedButton.icon(
                    onPressed: _vm.cancelAllDownloads, icon: const Icon(Icons.stop_rounded, size: 12),
                    label: const Text('取消全部', style: TextStyle(fontSize: 10)),
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact))),
                if (activeCount == 0) TextButton(onPressed: _vm.clearCompletedJobs, child: const Text('清除已完成', style: TextStyle(fontSize: 10))),
              ]),
              const SizedBox(height: 6),
              ..._vm.jobs.reversed.take(10).map((j) {
                final icon = j.failed ? '❌' : (j.done ? (j.skipped ? '⏭️' : '✅') : '⬇️');
                return Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: Row(children: [
                  Text(icon, style: const TextStyle(fontSize: 10)),
                  const SizedBox(width: 4),
                  Expanded(child: Text(j.title, style: const TextStyle(fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  if (!j.done && !j.failed) SizedBox(width: 40, child: LinearProgressIndicator(value: j.progress, backgroundColor: AppColors.surfaceLight, minHeight: 4)),
                ]));
              }),
            ]),
          ),
        ],
        if (_vm.episodes.isNotEmpty || _vm.searchResults.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(t('download.log'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Expanded(flex: 2, child: Container(
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
            clipBehavior: Clip.antiAlias,
            child: _vm.logs.isEmpty
                ? Center(child: Text(t('download.log_empty'), style: TextStyle(color: AppColors.textMuted, fontSize: 11)))
                : ListView.builder(controller: _scrollCtrl, padding: const EdgeInsets.all(8), itemCount: _vm.logs.length,
                    itemBuilder: (ctx, i) => Padding(padding: const EdgeInsets.symmetric(vertical: 1),
                      child: Text(_vm.logs[i], style: TextStyle(fontSize: 12, fontFamily: 'Consolas', color: AppColors.textMuted, height: 1.4)))),
          )),
        ],
        const SizedBox(height: 12),
      ],
    );
  }
}

class _SongDownloadTab extends StatefulWidget {
  const _SongDownloadTab();
  @override
  State<_SongDownloadTab> createState() => _SongDownloadTabState();
}

class _SongDownloadTabState extends State<_SongDownloadTab> {
  final _queryCtrl = TextEditingController();
  late final SongDownloadViewModel _vm;
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _vm = SongDownloadViewModel();
    _vm.addListener(_onVm);
    _vm.onLogsFlushed = _scrollLogs;
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _queryCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  void _scrollLogs() {
    if (_scrollCtrl.hasClients) {
      final pos = _scrollCtrl.position;
      if (pos.hasContentDimensions && pos.maxScrollExtent - pos.pixels <= 200) {
        try { _scrollCtrl.jumpTo(pos.maxScrollExtent); } catch (_) {}
      }
    }
  }

  Future<void> _startDownload() => _vm.startDownload(_queryCtrl.text);

  Future<void> _startYtDownload() => _vm.startYtDownload(_queryCtrl.text);

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(child: Column(children: [
      // Manual download section
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
        child: Column(children: [
          Row(children: [
            Expanded(child: TextField(controller: _queryCtrl,
              decoration: InputDecoration(hintText: t('download.song_hint'), prefixIcon: const Icon(Icons.search, size: 18), border: const OutlineInputBorder()),
              style: const TextStyle(fontSize: 13))),
            const SizedBox(width: 8),
            _ActionBtn(t('download.dl_song'), Icons.download, _startDownload, _vm.running, isPrimary: true),
          ]),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: Text(t('download.or_enter_yt'), style: TextStyle(color: AppColors.textMuted, fontSize: 11))),
          const SizedBox(height: 4),
          SizedBox(width: double.infinity, child: _ActionBtn(t('download.dl_yt_url'), Icons.link, _startYtDownload, _vm.running)),
        ]),
      ),
      if (_vm.running) ...[
        const SizedBox(height: 10),
        ClipRRect(borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: _vm.progress, backgroundColor: AppColors.surfaceLight, valueColor: const AlwaysStoppedAnimation(AppColors.accent), minHeight: 6)),
        const SizedBox(height: 6),
        Text('${(_vm.progress * 100).toStringAsFixed(0)}%', style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
      ],
      const SizedBox(height: 16),
      // MP3 batch section
      _buildBatchSection('mp3', Icons.music_note_rounded, AppColors.chartMp3,
        _vm.mp3Missing, _vm.mp3Scanning, _vm.mp3Downloading, _vm.mp3Current, _vm.mp3Total, _vm.mp3CurrentSong),
      const SizedBox(height: 16),
      Text(t('download.log'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      SizedBox(
        height: 200,
        child: Container(
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
          clipBehavior: Clip.antiAlias,
          child: _vm.logs.isEmpty
              ? Center(child: Text(t('download.log_empty'), style: TextStyle(color: AppColors.textMuted, fontSize: 11)))
              : ListView.builder(controller: _scrollCtrl, padding: const EdgeInsets.all(8), itemCount: _vm.logs.length,
                  itemBuilder: (ctx, i) => Padding(padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Text(_vm.logs[i], style: TextStyle(fontSize: 12, fontFamily: 'Consolas', color: AppColors.textMuted, height: 1.4))))),
      ),
      const SizedBox(height: 12),
    ]));
  }

  Widget _buildBatchSection(String format, IconData icon, Color color,
      List<MissingFlacSong> songs, bool scanning, bool downloading,
      int current, int total, String currentSong) {
    final label = format.toUpperCase();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Text('$label 批次下載', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          const Spacer(),
          if (scanning)
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          if (!scanning && !downloading)
            _ActionBtn('掃描', Icons.refresh, () => _vm.scanMissing(format), false),
        ]),
        if (downloading) ...[
          const SizedBox(height: 10),
          ClipRRect(borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: total > 0 ? current / total : 0,
              backgroundColor: AppColors.surfaceLight, valueColor: AlwaysStoppedAnimation(color), minHeight: 6)),
          const SizedBox(height: 6),
          Text('$current / $total  $currentSong',
            style: TextStyle(color: AppColors.textMuted, fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
        if (songs.isNotEmpty && !downloading) ...[
          const SizedBox(height: 10),
          Text('${songs.length} 首歌曲缺少 $label', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
          const SizedBox(height: 6),
          SizedBox(
            height: 120,
            child: ListView.separated(
              itemCount: songs.length.clamp(0, 20),
              separatorBuilder: (_, __) => Divider(height: 1, color: AppColors.border),
              itemBuilder: (ctx, i) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text('${i + 1}. ${songs[i].name}',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
          if (songs.length > 20)
            Padding(padding: const EdgeInsets.only(top: 4),
              child: Text('...還有 ${songs.length - 20} 首', style: TextStyle(color: AppColors.textMuted, fontSize: 10))),
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: _ActionBtn('下載全部 $label (${songs.length})', Icons.download,
              () => _vm.startBatch(format), false, isPrimary: true)),
        ],
        if (songs.isEmpty && !scanning)
          Padding(padding: const EdgeInsets.only(top: 8),
            child: Text('✅ 所有歌曲已有 $label 版本', style: TextStyle(color: AppColors.success, fontSize: 12))),
      ]),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final String label; final IconData icon; final VoidCallback onPressed; final bool disabled; final bool isPrimary;
  const _ActionBtn(this.label, this.icon, this.onPressed, this.disabled, {this.isPrimary = false});

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: disabled ? null : onPressed,
      icon: Icon(icon, size: 15),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: ElevatedButton.styleFrom(
        backgroundColor: isPrimary ? AppColors.accent : AppColors.surfaceLight,
        foregroundColor: isPrimary ? AppColors.accentInk : AppColors.text,
        disabledBackgroundColor: AppColors.surfaceLight.withValues(alpha: 0.5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      ),
    );
  }
}
