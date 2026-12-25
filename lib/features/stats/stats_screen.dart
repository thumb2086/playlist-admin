import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../services/groq_service.dart';
import '../../services/i18n.dart';
import '../../services/history_recorder.dart';
import '../../widgets/dark_theme.dart';
import 'stats_viewmodel.dart';

class StatsPage extends StatefulWidget {
  const StatsPage({super.key});
  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  late final StatsViewModel _vm;

  @override
  void initState() {
    super.initState();
    I18N.instance.addListener(_onI18n);
    _vm = StatsViewModel();
    _vm.addListener(_onVmChanged);
  }

  void _onI18n() { if (mounted) setState(() {}); }

  void _onVmChanged() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    I18N.instance.removeListener(_onI18n);
    _vm.removeListener(_onVmChanged);
    _vm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_vm.loading) return const Center(child: CircularProgressIndicator());
    final total = _vm.mp3 + _vm.flac + _vm.txt;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: ListView(children: [
        // Metric cards
        Row(children: [
          Expanded(child: _MetricCard(t('stats.total_files'), '$total', Icons.audio_file_rounded, AppColors.text, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.mp3'), '${_vm.mp3}', Icons.music_note_rounded, AppColors.chartMp3, _vm.loading)),
          if (_vm.flac > 0) ...[
            const SizedBox(width: 10),
            Expanded(child: _MetricCard(t('stats.flac'), '${_vm.flac}', Icons.library_music_rounded, AppColors.chartFlac, _vm.loading)),
          ],
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.txt'), '${_vm.txt}', Icons.description_outlined, AppColors.chartTxt, _vm.loading)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _MetricCard(t('stats.storage'), '${_vm.sizeGb.toStringAsFixed(1)} GB', Icons.storage_rounded, AppColors.accent, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.saved'), '${_vm.savedGb.toStringAsFixed(1)} GB', Icons.save_alt_rounded, AppColors.chartMp3, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.duplicates'), '${_vm.duplicates}', Icons.copy_rounded, AppColors.chartCoral, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.cross_dup'), '${_vm.crossDup}', Icons.filter_none_rounded, AppColors.gold, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.playlists'), '${_vm.playlists}', Icons.playlist_play_rounded, AppColors.chartMp3, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.entries'), '${_vm.entries}', Icons.list_alt_rounded, AppColors.chartFlac, _vm.loading)),
          const SizedBox(width: 10),
          Expanded(child: _MetricCard(t('stats.podcast'), '${_vm.podcast}', Icons.podcasts, AppColors.chartCoral, _vm.loading)),
        ]),
        const SizedBox(height: 24),
        // History charts
        if (_vm.history.length >= 2) ...[
          _ChartCard('總檔案數變化', total, _buildFileChart()),
          const SizedBox(height: 14),
          _ChartCard('歌曲完成度變化', _vm.entries, _buildPlaylistChart()),
          const SizedBox(height: 14),
        ],
        _buildGroqRpmChart(),
        const SizedBox(height: 14),
        if (total > 0) ...[
          Text(t('stats.format_distribution'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.card, borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(children: [
              Row(children: [
                Expanded(
                  flex: 3,
                  child: SizedBox(
                    height: 180,
                    child: PieChart(PieChartData(
                      sections: [
                        if (_vm.mp3 > 0) PieChartSectionData(value: _vm.mp3.toDouble(), color: AppColors.chartMp3, title: '', radius: 50),
                        if (_vm.flac > 0) PieChartSectionData(value: _vm.flac.toDouble(), color: AppColors.chartFlac, title: '', radius: 50),
                        if (_vm.txt > 0) PieChartSectionData(value: _vm.txt.toDouble(), color: AppColors.chartTxt, title: '', radius: 50),
                      ],
                      centerSpaceRadius: 30,
                      sectionsSpace: 3,
                    )),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  flex: 2,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _Legend('MP3', '${_vm.mp3}', AppColors.chartMp3),
                    if (_vm.flac > 0) ...[
                      const SizedBox(height: 6),
                      _Legend('FLAC', '${_vm.flac}', AppColors.chartFlac),
                    ],
                    const SizedBox(height: 6),
                    _Legend('TXT', '${_vm.txt}', AppColors.chartTxt),
                  ]),
                ),
              ]),
              if (_vm.txt > 0 || _vm.mp3 > 0 || _vm.flac > 0) ...[
                const Divider(height: 24),
                _buildTextDistribution(),
                if (_vm.lufsReady) ...[
                  if (_vm.mp3Lufs.isNotEmpty) _buildLufsSection('MP3', _vm.mp3Lufs),
                ],
              ],
            ]),
          ),
        ],
        const SizedBox(height: 16),
        Center(
          child: TextButton.icon(
            onPressed: () async {
              await HistoryRecorder.record();
              setState(() => _vm.history = HistoryRecorder.load());
              await _vm.load();
            },
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(t('stats.refresh')),
          ),
        ),
        const SizedBox(height: 24),
        _buildPlaybackStats(),
        const SizedBox(height: 14),
        _buildDownloadStats(),
        const SizedBox(height: 24),
      ]),
    );
  }

  Widget _buildDownloadStats() {
    final runs = _vm.dlRuns;
    if (runs.isEmpty) return const SizedBox.shrink();
    final totalOk = runs.fold<int>(0, (s, r) => s + ((r['ok'] as num?)?.toInt() ?? 0));
    final totalFail = runs.fold<int>(0, (s, r) => s + ((r['fail'] as num?)?.toInt() ?? 0));
    final totalAll = totalOk + totalFail;
    final rate = totalAll > 0 ? (totalOk / totalAll * 100).toStringAsFixed(1) : '0';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('⬇️ 下載統計', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _miniStat('總下載', '$totalAll', Icons.download_rounded)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('成功', '$totalOk', Icons.check_circle_outline)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('失敗', '$totalFail', Icons.error_outline)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('成功率', '$rate%', Icons.percent_rounded)),
        ]),
        const SizedBox(height: 12),
        ...runs.reversed.take(10).map((r) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Expanded(
                  child: Text(_shortTime(r['time'] as String? ?? ''),
                      style: TextStyle(fontSize: 11, color: AppColors.textMuted, fontFamily: 'Consolas')),
                ),
                Text('${r['ok']}/${r['total']} (${r['success_rate']}%)',
                    style: const TextStyle(fontSize: 11)),
              ]),
            )),
      ]),
    );
  }

  static String _shortTime(String iso) {
    if (iso.length < 16) return iso.replaceAll('T', ' ');
    return iso.substring(0, 16).replaceAll('T', ' ');
  }

  /// R16 聽歌統計：只讀 viewmodel 聚合欄位（服務查詢全在 load()／
  /// setHistoryWindow() 完成，build 逐幀重算禁止）。
  Widget _buildPlaybackStats() {
    final totals = _vm.listenTotals;
    final dailyMax =
        _vm.dailyPlays.fold<int>(0, (m, d) => d.plays > m ? d.plays : m);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('🎵 聽歌統計', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const Spacer(),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('全部')),
              ButtonSegment(value: 7, label: Text('7天')),
              ButtonSegment(value: 30, label: Text('30天')),
            ],
            selected: {_vm.historyWindowDays},
            onSelectionChanged: (s) => _vm.setHistoryWindow(s.first),
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _miniStat('總播放', '${totals.plays}', Icons.play_circle_outline)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('聆聽分鐘', '${totals.minutes}', Icons.timer_outlined)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('聽過曲目', '${totals.tracks}', Icons.music_note_rounded)),
          const SizedBox(width: 8),
          Expanded(child: _miniStat('聽過歌手', '${totals.artists}', Icons.person_outline_rounded)),
        ]),
        if (!_vm.hasHistory)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('還沒有播放記錄，聽幾首歌再回來', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 4),
              Text('播放超過一半（或 4 分鐘）會自動記錄',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
            ]),
          )
        else ...[
          if (_vm.topArtists.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text('選定時間窗內沒有播放記錄', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
            )
          else ...[
            const SizedBox(height: 14),
            const Text('最常聽的歌手', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            _buildRankedBars(
              _vm.topArtists.map((a) => (label: a.name, count: a.count)).toList(),
              AppColors.chartCoral,
            ),
            const SizedBox(height: 14),
            const Text('最常聽的歌曲', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            _buildRankedBars(
              _vm.topTracks.map((t) => (label: t.display, count: t.count)).toList(),
              AppColors.chartMp3,
            ),
          ],
          const SizedBox(height: 14),
          const Text('每日收聽（14 天）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          SizedBox(height: 140, child: _buildDailyChart(dailyMax)),
          if (_vm.recentPlays.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('最近播放', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            ..._vm.recentPlays.map((r) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    Expanded(
                      child: Text('${r.title}${r.artist.isNotEmpty ? ' - ${r.artist}' : ''}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
                    ),
                    Text('${r.playedAt.month}/${r.playedAt.day} ${r.playedAt.hour}:${r.playedAt.minute.toString().padLeft(2, '0')}',
                        style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                  ]),
                )),
          ],
        ],
      ]),
    );
  }

  /// 排名榜水平條圖（最常聽的歌手／歌曲）：列名過長 ellipsis、
  /// 等比水平條＋次數（照格式明細的條列水平條模式）。
  Widget _buildRankedBars(List<({String label, int count})> rows, Color color) {
    final max = rows.fold<int>(0, (m, r) => r.count > m ? r.count : m);
    return Column(children: [
      for (final (i, r) in rows.indexed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(
                width: 22,
                child: Text('${i + 1}',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 11, fontFamily: 'Consolas'))),
            Expanded(
              flex: 5,
              child: Text(r.label,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: max > 0 ? r.count / max : 0,
                  backgroundColor: AppColors.surfaceLight,
                  valueColor: AlwaysStoppedAnimation(color),
                  minHeight: 8,
                ),
              ),
            ),
            SizedBox(
                width: 44,
                child: Text('${r.count} 次',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 11),
                    textAlign: TextAlign.right)),
          ]),
        ),
    ]);
  }

  /// 每日收聽 14 天垂直柱狀（照 LUFS 圖建法：BarChart＋峰值高亮＋觸控提示；
  /// 補零天＝0 高度柱，360px 下底部日期只放偶數位）。
  Widget _buildDailyChart(int dailyMax) {
    final data = _vm.dailyPlays;
    final peakIdx =
        dailyMax > 0 ? data.indexWhere((d) => d.plays == dailyMax) : -1;
    return BarChart(BarChartData(
      alignment: BarChartAlignment.spaceEvenly,
      maxY: (dailyMax > 0 ? dailyMax * 1.15 : 1).ceilToDouble(),
      groupsSpace: 2,
      baselineY: 0,
      barTouchData: BarTouchData(enabled: true,
        touchTooltipData: BarTouchTooltipData(
          tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          getTooltipItem: (group, i, v, d) {
            final day = data[group.x.toInt()];
            return BarTooltipItem(
              '${day.day.month}/${day.day.day} ${day.plays} 次',
              const TextStyle(color: Colors.white, fontSize: 13, height: 1.5));
          })),
      titlesData: FlTitlesData(
        leftTitles: AxisTitles(sideTitles: SideTitles(
          showTitles: true, reservedSize: 28,
          getTitlesWidget: (v, _) {
            if (v == 0) return const SizedBox.shrink();
            return Text('${v.toInt()}', style: TextStyle(fontSize: 10, color: AppColors.textMuted));
          })),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 16,
          getTitlesWidget: (v, _) {
            final i = v.toInt();
            if (i < 0 || i >= data.length) return const SizedBox.shrink();
            if (i % 2 != 0) return const SizedBox(width: 0);
            final day = data[i].day;
            return Text('${day.month}/${day.day}',
                style: TextStyle(fontSize: 8, color: AppColors.textMuted));
          })),
      ),
      gridData: FlGridData(show: true, drawVerticalLine: false,
        getDrawingHorizontalLine: (v) => FlLine(
          color: v == 0 ? AppColors.border : AppColors.border.withValues(alpha: 0.12),
          strokeWidth: v == 0 ? 1.0 : 0.5)),
      borderData: FlBorderData(show: false),
      barGroups: List.generate(data.length, (i) =>
        BarChartGroupData(x: i, barRods: [
          BarChartRodData(toY: data[i].plays.toDouble(),
            color: i == peakIdx
                ? AppColors.accent
                : AppColors.accent.withValues(alpha: 0.55),
            width: 16,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
        ]),
      ),
    ));
  }

  Widget _miniStat(String label, String value, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        Icon(icon, color: AppColors.accent, size: 16),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          Text(label, style: TextStyle(color: AppColors.textMuted, fontSize: 10)),
        ]),
      ]),
    );
  }

  Widget _buildFileChart() {
    final spots = <FlSpot>[];
    double minY = double.infinity, maxY = 0;
    for (int i = 0; i < _vm.history.length; i++) {
      final v = (_vm.history[i].mp3 + _vm.history[i].flac).toDouble();
      spots.add(FlSpot(i.toDouble(), v));
      if (v < minY) minY = v; if (v > maxY) maxY = v;
    }
    final yRange = (maxY - minY).clamp(50, double.infinity);
    return LineChart(LineChartData(
      gridData: FlGridData(show: true, drawVerticalLine: false,
        getDrawingHorizontalLine: (_) => FlLine(color: AppColors.border.withValues(alpha: 0.2), strokeWidth: 1)),
      titlesData: FlTitlesData(
        leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 50,
          getTitlesWidget: (v, _) => Text('${v.toInt()}', style: TextStyle(color: AppColors.textMuted, fontSize: 9)))),
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 20,
          getTitlesWidget: (v, _) {
            final idx = v.toInt();
            if (idx < 0 || idx >= _vm.history.length) return const SizedBox();
            return Text('${_vm.history[idx].time.month}/${_vm.history[idx].time.day}',
                style: TextStyle(color: AppColors.textMuted, fontSize: 9));
          })),
      ),
      borderData: FlBorderData(show: false),
      minY: (minY - yRange * 0.05).clamp(0, double.infinity),
      maxY: maxY + yRange * 0.05,
      lineBarsData: [
        LineChartBarData(spots: spots, isCurved: true,
          color: AppColors.accent, barWidth: 2,
          dotData: FlDotData(show: _vm.history.length < 20,
            getDotPainter: (_, __, ___, ____) => FlDotCirclePainter(radius: 2, color: AppColors.accent)),
          belowBarData: BarAreaData(show: true, color: AppColors.accent.withValues(alpha: 0.1))),
      ],
    ));
  }

  Widget _buildTextDistribution() {
    final items = <MapEntry<String, int>>[];
    if (_vm.mp3 > 0) items.add(MapEntry('MP3', _vm.mp3));
    if (_vm.flac > 0) items.add(MapEntry('FLAC', _vm.flac));
    if (_vm.txt > 0) items.add(MapEntry('TXT', _vm.txt));
    final totalItems = items.fold(0, (sum, e) => sum + e.value);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('📄 ${t('stats.format_breakdown')}',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        ...items.map((e) {
          final pct = totalItems > 0 ? (e.value / totalItems * 100) : 0.0;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              SizedBox(
                width: 40,
                child: Text(e.key, style: TextStyle(color: AppColors.textMuted, fontSize: 10, fontFamily: 'Consolas')),
              ),
              SizedBox(
                width: 50,
                child: Text('${e.value}', style: TextStyle(color: AppColors.text, fontSize: 10, fontFamily: 'Consolas')),
              ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: pct / 100,
                    backgroundColor: AppColors.surfaceLight,
                    valueColor: AlwaysStoppedAnimation(_colorForFormat(e.key)),
                    minHeight: 8,
                  ),
                ),
              ),
              SizedBox(
                width: 45,
                child: Text('${pct.toStringAsFixed(1)}%',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 10, fontFamily: 'Consolas'), textAlign: TextAlign.right),
              ),
            ]),
          );
        }),
        const SizedBox(height: 4),
        Text('${t('stats.total_files')}: $totalItems',
            style: TextStyle(color: AppColors.textMuted, fontSize: 10, fontFamily: 'Consolas')),
      ]),
    );
  }

  Color _colorForFormat(String fmt) {
    switch (fmt) {
      case 'MP3': return AppColors.chartMp3;
      case 'FLAC': return AppColors.chartFlac;
      case 'TXT': return AppColors.chartTxt;
      default: return AppColors.textMuted;
    }
  }

  Widget _buildLufsSection(String label, List<double> values) {
    if (values.isEmpty) return const SizedBox.shrink();
    final sorted = List<double>.from(values)..sort();
    final avg = sorted.reduce((a, b) => a + b) / values.length;
    final minV = sorted.first;
    final maxV = sorted.last;
    final p10 = sorted[(values.length * 0.1).toInt()];
    final p90 = sorted[(values.length * 0.9).clamp(0, values.length - 1).toInt()];
    final accent = label == 'MP3' ? AppColors.chartMp3 : AppColors.gold;

    // Narrower buckets centered around -14 for better distribution visibility
    final ranges = [const [-35.0, -16.0], const [-16.0, -15.5], const [-15.5, -15.0],
                    const [-15.0, -14.5], const [-14.5, -14.0], const [-14.0, -13.5],
                    const [-13.5, -13.0], const [-13.0, -12.5], const [-12.5, -12.0],
                    const [-12.0, -11.5], const [-11.5, -11.0], const [-11.0, -10.5],
                    const [-10.5, -10.0], const [-10.0, 0.0]];
    final labels = ['-16', '-15.5', '-15', '-14.5', '-14', '-13.5', '-13', '-12.5',
                    '-12', '-11.5', '-11', '-10.5', '-10', '-9'];
    final buckets = List<int>.filled(ranges.length, 0);
    for (final v in values) {
      bool found = false;
      for (int i = 0; i < ranges.length; i++) {
        if (v >= ranges[i][0] && v < ranges[i][1]) { buckets[i]++; found = true; break; }
      }
      if (!found) buckets[ranges.length - 1]++;
    }
    final maxCount = buckets.reduce((a, b) => a > b ? a : b);
    final peakIdx = buckets.indexOf(maxCount);

    return Padding(padding: const EdgeInsets.only(top: 16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('$label LUFS 分佈 (${values.length} 個檔案)', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 2),
          Text('平均 ${avg.toStringAsFixed(1)}  |  ${p10.toStringAsFixed(1)} ~ ${p90.toStringAsFixed(1)} (P10-P90)  |  ${minV.toStringAsFixed(1)} ~ ${maxV.toStringAsFixed(1)}',
            style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
          const SizedBox(height: 10),
          SizedBox(
            height: 200,
            child: BarChart(BarChartData(
              alignment: BarChartAlignment.spaceEvenly,
              maxY: (maxCount * 1.15).ceilToDouble(),
              groupsSpace: 2,
              baselineY: 0,
              barTouchData: BarTouchData(enabled: true,
                touchTooltipData: BarTouchTooltipData(
                  tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  getTooltipItem: (group, i, v, d) {
                    final pct = (buckets[group.x.toInt()] / values.length * 100).toStringAsFixed(1);
                    return BarTooltipItem('${labels[group.x.toInt()]}\n${buckets[group.x.toInt()]} 個 ($pct%)',
                      const TextStyle(color: Colors.white, fontSize: 13, height: 1.5));
                  })),
              titlesData: FlTitlesData(
                leftTitles: AxisTitles(sideTitles: SideTitles(
                  showTitles: true, reservedSize: 32,
                  getTitlesWidget: (v, _) {
                    if (v == 0) return const SizedBox.shrink();
                    return Text('${v.toInt()}', style: TextStyle(fontSize: 12, color: AppColors.textMuted));
                  })),
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 16,
                  getTitlesWidget: (v, _) {
                    final i = v.toInt();
                    if (i < 0 || i >= labels.length) return const SizedBox.shrink();
                    if (i > 0 && i < labels.length - 1 && i % 2 != 0) return const SizedBox(width: 0);
                    return Text(labels[i], style: TextStyle(
                      fontSize: 10, color: i == peakIdx ? accent : AppColors.textMuted,
                      fontWeight: i == peakIdx ? FontWeight.bold : FontWeight.normal));
                  })),
              ),
              gridData: FlGridData(show: true, drawVerticalLine: false,
                getDrawingHorizontalLine: (v) => FlLine(
                  color: v == 0 ? AppColors.border : AppColors.border.withValues(alpha: 0.12),
                  strokeWidth: v == 0 ? 1.0 : 0.5)),
              borderData: FlBorderData(show: false),
              extraLinesData: label == 'MP3' ? ExtraLinesData(horizontalLines: [
                HorizontalLine(y: 14, color: AppColors.text.withValues(alpha: 0.35),
                  strokeWidth: 1, dashArray: [4, 4]),
              ]) : null,
              barGroups: List.generate(ranges.length, (i) =>
                BarChartGroupData(x: i, barRods: [
                  BarChartRodData(toY: buckets[i].toDouble(),
                    color: i == peakIdx ? accent : accent.withValues(alpha: 0.55),
                    width: 32,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
                ]),
              ),
            )),
          ),
        ]),
      ),
    );
  }

  Widget _buildPlaylistChart() {
    // 方向 C 圖表色序（第一色是產品主燈音樂綠；只做資料編碼，不參與 UI 主燈）。
    const colors = AppColors.chartSeries;
    final plNames = <String>{};
    for (final s in _vm.history) {
      plNames.addAll(s.playlistMatched.keys);
    }
    final plList = plNames.take(8).toList();

    return Row(children: [
      Expanded(flex: 3, child: LineChart(LineChartData(
        gridData: FlGridData(show: true, drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => FlLine(color: AppColors.border.withValues(alpha: 0.2), strokeWidth: 1)),
        titlesData: FlTitlesData(
          leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 35,
            getTitlesWidget: (v, _) => Text('${v.toInt()}', style: TextStyle(color: AppColors.textMuted, fontSize: 9)))),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 20,
            getTitlesWidget: (v, _) {
              final idx = v.toInt();
              if (idx < 0 || idx >= _vm.history.length) return const SizedBox();
              return Text('${_vm.history[idx].time.month}/${_vm.history[idx].time.day}',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 9));
            })),
        ),
        borderData: FlBorderData(show: false),
        lineBarsData: plList.asMap().entries.map((entry) {
          final pi = entry.key;
          final name = entry.value;
          final spots = <FlSpot>[];
          for (int i = 0; i < _vm.history.length; i++) {
            final matched = _vm.history[i].playlistMatched[name] ?? 0;
            spots.add(FlSpot(i.toDouble(), matched.toDouble()));
          }
          return LineChartBarData(spots: spots, isCurved: true,
            color: colors[pi % colors.length], barWidth: 1.5,
            dotData: const FlDotData(show: false));
        }).toList(),
      ))),
      const SizedBox(width: 12),
      Expanded(flex: 2, child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start,
        children: plList.asMap().entries.map((e) => Padding(padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: colors[e.key % colors.length], shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Expanded(child: Text(e.value, style: TextStyle(color: AppColors.textSecondary, fontSize: 9), overflow: TextOverflow.ellipsis)),
          ]),
        )).toList(),
      )),
    ]);
  }

  Widget _buildGroqRpmChart() {
    final rpm = GroqService.instance.rpmHistory;
    final maxRpm = rpm.fold<int>(0, (m, e) => e[1] > m ? e[1] : m);
    return _ChartCard('Groq RPM (最近60分鐘)', maxRpm, SizedBox(
      height: 140,
      child: maxRpm == 0 ? Center(child: Text('尚無 Groq 呼叫紀錄', style: TextStyle(color: AppColors.textMuted, fontSize: 11)))
      : LineChart(LineChartData(
        gridData: FlGridData(show: true, drawVerticalLine: false,
          horizontalInterval: (maxRpm > 4 ? (maxRpm / 4).ceilToDouble() : 1)),
        titlesData: FlTitlesData(leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 24, getTitlesWidget: (v, _) => Text('${v.toInt()}', style: TextStyle(fontSize: 8, color: AppColors.textMuted)))),
          bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, interval: 10, getTitlesWidget: (v, _) => Text('${-60 + v.toInt()}', style: TextStyle(fontSize: 8, color: AppColors.textMuted)))),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false))),
        borderData: FlBorderData(show: false),
        lineBarsData: [LineChartBarData(spots: rpm.map((e) => FlSpot(e[0].toDouble(), e[1].toDouble())).toList(),
          isCurved: true, color: AppColors.accent, barWidth: 2, dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(show: true, color: AppColors.accent.withValues(alpha: 0.15)))],
        minY: 0,
      )),
    ));
  }
}

class _ChartCard extends StatelessWidget {
  final String title;
  final int currentValue;
  final Widget chart;
  const _ChartCard(this.title, this.currentValue, this.chart);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const Spacer(),
          Text('目前 $currentValue', style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
        ]),
        const SizedBox(height: 12),
        SizedBox(height: 140, child: chart),
      ]),
    );
  }
}

class _MetricCard extends StatelessWidget {
  final String label; final String value; final IconData icon; final Color color; final bool loading;
  const _MetricCard(this.label, this.value, this.icon, this.color, this.loading);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.card, borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(height: 10),
        Text(value, style: TextStyle(color: color, fontSize: 22, fontWeight: FontWeight.bold)),
        Text(label, style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
      ]),
    );
  }
}

class _Legend extends StatelessWidget {
  final String label; final String count; final Color color;
  const _Legend(this.label, this.count, this.color);

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
      const SizedBox(width: 6),
      Text('$label ', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
      Text(count, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
    ]);
  }
}
