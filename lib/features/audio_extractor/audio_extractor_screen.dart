import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../services/audio_extractor.dart';
import '../../widgets/dark_theme.dart';
import 'audio_extractor_viewmodel.dart';

/// 音軌抽取（DeepFilterNet 降噪）：從影片批次抽音軌 → m4a/wav/flac。
class AudioExtractorPage extends StatefulWidget {
  const AudioExtractorPage({super.key});
  @override
  State<AudioExtractorPage> createState() => _AudioExtractorPageState();
}

class _AudioExtractorPageState extends State<AudioExtractorPage> {
  late final AudioExtractorViewModel _vm;
  final _logCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _vm = AudioExtractorViewModel();
    _vm.addListener(_onVm);
    _vm.onLogsFlushed = _scrollLogs;
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  void _scrollLogs() {
    if (_logCtrl.hasClients) {
      final pos = _logCtrl.position;
      if (pos.hasContentDimensions && pos.maxScrollExtent - pos.pixels <= 200) {
        try { _logCtrl.jumpTo(pos.maxScrollExtent); } catch (_) {}
      }
    }
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _logCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickSource() async {
    final d = await FilePicker.getDirectoryPath();
    if (d == null) return;
    if (!mounted) return;
    _vm.applyPickedSource(d);
  }

  Future<void> _pickOut() async {
    final d = await FilePicker.getDirectoryPath();
    if (d != null) _vm.applyPickedOut(d);
  }

  Future<void> _start() async {
    final msg = await _vm.start();
    if (msg != null && mounted) _snack(msg);
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  void _showSettings() {
    int lufs = _vm.cfg.lufsTarget;
    int thr = _vm.cfg.silenceThreshold;
    int workers = _vm.cfg.workers;
    final pnameCtrl = TextEditingController(text: _vm.profile);
    final dfpCtrl = TextEditingController(text: _vm.cfg.deepFilterPath);
    final nameCtrls = <int, TextEditingController>{};
    final denoiseSel = <int, bool>{};
    for (int t = 1; t <= 6; t++) {
      nameCtrls[t] = TextEditingController(text: _vm.cfg.trackNames[t] ?? '');
      denoiseSel[t] = _vm.cfg.denoiseTracks.contains(t);
    }
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('抽取設定'),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('設定檔', style: Theme.of(ctx).textTheme.labelMedium),
                TextField(
                  controller: pnameCtrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    border: OutlineInputBorder(),
                  ),
                ),
                Text('改成新名稱存檔 = 另存為新設定檔',
                    style: Theme.of(ctx).textTheme.labelSmall?.copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 12),
                Text('LUFS 目標', style: Theme.of(ctx).textTheme.labelMedium),
                Slider(
                  value: lufs.toDouble(), min: -30, max: 0, divisions: 30,
                  label: '$lufs LUFS',
                  onChanged: (v) => setDlg(() => lufs = v.round()),
                ),
                Text('$lufs LUFS ${lufs == -14 ? '(YouTube)' : lufs == -16 ? '(Podcast)' : lufs == -23 ? '(Broadcast)' : ''}',
                    style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 12),
                Text('靜音閾值（bitrate，低於此視為靜音軌）', style: Theme.of(ctx).textTheme.labelMedium),
                DropdownButtonFormField<int>(
                  initialValue: thr,
                  items: [5000, 10000, 20000, 50000, 100000]
                      .map((v) => DropdownMenuItem(value: v, child: Text('$v bps')))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDlg(() => thr = v);
                  },
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                Text('並行 ffmpeg（deepFilter 自動序列化，記憶體安全）', style: Theme.of(ctx).textTheme.labelMedium),
                Slider(
                  value: workers.toDouble(), min: 1, max: 2, divisions: 1,
                  label: '$workers',
                  onChanged: (v) => setDlg(() => workers = v.round()),
                ),
                Text('$workers 個 ffmpeg 同時跑；降噪一次只跑 1 個', style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 12),
                Text('DeepFilterNet 降噪（deepFilter.exe 路徑）', style: Theme.of(ctx).textTheme.labelMedium),
                TextField(
                  controller: dfpCtrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: 'deepFilter（PATH 或完整路徑）',
                  ),
                ),
                const SizedBox(height: 12),
                Text('降噪裝置', style: Theme.of(ctx).textTheme.labelMedium),
                DropdownButtonFormField<String>(
                  initialValue: _vm.cfg.deepFilterDevice,
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('自動（GPU 忙就 CPU）')),
                    DropdownMenuItem(value: 'cuda', child: Text('只用 GPU')),
                    DropdownMenuItem(value: 'cpu', child: Text('只用 CPU（不打遊戲最穩）')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => _vm.cfg.deepFilterDevice = v);
                  },
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                Text('記憶體模式', style: Theme.of(ctx).textTheme.labelMedium),
                DropdownButtonFormField<String>(
                  initialValue: _vm.cfg.memoryMode,
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('自動（依可用 RAM：≥18G品質／≥9G均衡／其餘節能）')),
                    DropdownMenuItem(value: 'quality', child: Text('品質（DF3 fp32，建議可用 RAM ≥18GB，~8GB 佔用）')),
                    DropdownMenuItem(value: 'balanced', child: Text('均衡（DF3 fp16，建議 ≥9GB，~5GB 佔用）')),
                    DropdownMenuItem(value: 'eco', child: Text('節能（DF2 fp16，建議 ≥6GB，~3-4GB 佔用）')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDlg(() => _vm.cfg.memoryMode = v);
                  },
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                ),
                Text('結論：選「自動」最省心；想保證邊看影片邊跑就選「節能」',
                    style: Theme.of(ctx).textTheme.labelSmall?.copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 12),
                Text('音軌名稱（輸出檔名）｜勾選 = 降噪（通常只有 Mic 需要）', style: Theme.of(ctx).textTheme.labelMedium),
                for (int t = 1; t <= 6; t++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(children: [
                      SizedBox(width: 56, child: Text('Track $t', style: Theme.of(ctx).textTheme.bodySmall)),
                      Expanded(
                        child: TextField(
                          controller: nameCtrls[t],
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                            hintText: 'track$t',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Checkbox(
                        value: denoiseSel[t],
                        onChanged: (v) => setDlg(() => denoiseSel[t] = v ?? false),
                        visualDensity: VisualDensity.compact,
                      ),
                    ]),
                  ),
                Text('只對勾選的軌跑 DeepFilterNet（記憶體/速度都會快很多）',
                    style: Theme.of(ctx).textTheme.labelSmall?.copyWith(color: AppColors.textMuted)),
              ]),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                for (final c in nameCtrls.values) {
                  c.dispose();
                }
                dfpCtrl.dispose();
                Navigator.pop(ctx);
              },
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                _vm.cfg.lufsTarget = lufs;
                _vm.cfg.silenceThreshold = thr;
                _vm.cfg.workers = workers;
                _vm.cfg.deepFilterPath = dfpCtrl.text.trim().isEmpty ? 'deepFilter' : dfpCtrl.text.trim();
                _vm.cfg.trackNames = {
                  for (int t = 1; t <= 6; t++)
                    if (nameCtrls[t]!.text.trim().isNotEmpty) t: nameCtrls[t]!.text.trim()
                };
                _vm.cfg.denoiseTracks = {
                  for (int t = 1; t <= 6; t++)
                    if (denoiseSel[t] == true) t
                };
                final newName = pnameCtrl.text.trim();
                AudioExtractorStore.saveConfig(_vm.cfg, newName.isEmpty ? _vm.profile : newName);
                if (newName.isNotEmpty && newName != _vm.profile) {
                  _vm.profile = newName;
                  AudioExtractorStore.setActiveProfile(newName);
                }
                for (final c in nameCtrls.values) {
                  c.dispose();
                }
                dfpCtrl.dispose();
                pnameCtrl.dispose();
                setState(() {});
                Navigator.pop(ctx);
              },
              child: const Text('儲存'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('音軌抽取', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          SizedBox(width: 8),
          Text('影片音軌 → m4a/wav/flac（DeepFilterNet 降噪）',
              style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.settings, size: 18),
            tooltip: '設定',
            onPressed: _vm.running ? null : _showSettings,
          ),
        ]),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            Expanded(
              child: Text(
                _vm.cfg.sourceDir.isEmpty ? '(尚未選擇資料夾)' : _vm.cfg.sourceDir,
                style: const TextStyle(fontSize: 12),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _vm.running ? null : _pickSource,
              icon: const Icon(Icons.folder_open, size: 14),
              label: const Text('瀏覽'),
              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
            const SizedBox(width: 6),
            OutlinedButton.icon(
              onPressed: _vm.running ? null : _vm.scan,
              icon: _vm.scanning
                  ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 14),
              label: Text(_vm.scanning ? '掃描中…' : '掃描'),
              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          ]),
        ),
        if (_vm.files.isNotEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Text('選取: ', style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              _chip('全部', _vm.selAll),
              _chip('無', _vm.selNone),
              _chip('單音軌', () => _vm.selN(1)),
              _chip('5 音軌', () => _vm.selN(5)),
              const Spacer(),
              Text('${_vm.files.length} 檔 | 已選 ${_vm.sel.length}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
            ]),
          ),
        Expanded(
          child: _vm.files.isEmpty
              ? Center(
                  child: Text(_vm.scanning ? '掃描中…' : '選擇資料夾後按「掃描」',
                      style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                )
              : ListView.builder(
                  itemCount: _vm.files.length,
                  itemBuilder: (_, i) => _fileTile(i),
                ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            SizedBox(
              width: 110,
              child: DropdownButtonFormField<String>(
                initialValue: _vm.profile, key: ValueKey('pl_${_vm.profile}'),
                isDense: true,
                decoration: const InputDecoration(
                  labelText: '設定檔',
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  border: OutlineInputBorder(),
                ),
                items: AudioExtractorStore.listProfiles()
                    .map((pn) => DropdownMenuItem(
                        value: pn,
                        child: Text(pn, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: _vm.running ? null : (v) {
                  if (v != null) _vm.switchProfile(v);
                },
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 110,
              child: DropdownButtonFormField<String>(
                initialValue: _vm.cfg.format, key: ValueKey('fmt_${_vm.cfg.format}'),
                isDense: true,
                decoration: const InputDecoration(
                  labelText: '格式', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  border: OutlineInputBorder(),
                ),
                items: ['aac', 'wav', 'flac']
                    .map((f) => DropdownMenuItem(
                        value: f,
                        child: Text(f == 'aac' ? 'AAC (m4a)' : f.toUpperCase(), style: const TextStyle(fontSize: 13))))
                    .toList(),
                onChanged: _vm.running
                    ? null
                    : (v) {
                        _vm.cfg.format = v!;
                        _vm.cfg.bitrate = v == 'aac' ? '384k' : '-';
                        AudioExtractorStore.saveConfig(_vm.cfg, _vm.profile);
                        setState(() {});
                      },
              ),
            ),
            if (_vm.cfg.format == 'aac') ...[
              const SizedBox(width: 8),
              SizedBox(
                width: 90,
                child: DropdownButtonFormField<String>(
                  initialValue: _vm.cfg.bitrate, key: ValueKey('br_${_vm.cfg.bitrate}'),
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'Bitrate', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    border: OutlineInputBorder(),
                  ),
                  items: ['128k', '192k', '256k', '320k', '384k', '512k']
                      .map((b) => DropdownMenuItem(value: b, child: Text(b, style: const TextStyle(fontSize: 13))))
                      .toList(),
                  onChanged: _vm.running
                      ? null
                      : (v) {
                          _vm.cfg.bitrate = v!;
                          AudioExtractorStore.saveConfig(_vm.cfg, _vm.profile);
                          setState(() {});
                        },
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: _showSettings,
                child: Text('${_vm.cfg.lufsTarget} LUFS',
                    style: const TextStyle(fontSize: 12, color: AppColors.accent, decoration: TextDecoration.underline)),
              ),
            ],
            const Spacer(),
            FilledButton.icon(
              onPressed: _vm.running ? null : _start,
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('開始抽取'),
            ),
          ]),
        ),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: Text('輸出: ${_vm.cfg.outputDir.isEmpty ? '(未設定)' : _vm.cfg.outputDir}',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted), overflow: TextOverflow.ellipsis),
          ),
          TextButton(onPressed: _vm.running ? null : _pickOut, child: const Text('變更', style: TextStyle(fontSize: 11))),
        ]),
        if (_vm.running || _vm.done > 0) ...[
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: LinearProgressIndicator(value: _vm.total > 0 ? _vm.done / _vm.total : 0),
            ),
            const SizedBox(width: 8),
            Text('${_vm.done} / ${_vm.total} tracks', style: const TextStyle(fontSize: 11)),
            if (_vm.running) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => _vm.cancelRun(),
                icon: const Icon(Icons.stop, size: 14),
                label: const Text('取消', style: TextStyle(fontSize: 11)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
            ],
          ]),
        ],
        if (_vm.logs.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            height: 140,
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            padding: const EdgeInsets.all(6),
            child: ListView.builder(
              controller: _logCtrl,
              itemCount: _vm.logs.length,
              itemBuilder: (_, i) {
                final l = _vm.logs[i];
                return Text(l,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: l.startsWith('FAIL') ? Colors.redAccent : AppColors.textSecondary,
                    ));
              },
            ),
          ),
        ],
      ]),
    );
  }

  Widget _chip(String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(right: 4),
        child: ActionChip(
          label: Text(label, style: const TextStyle(fontSize: 11)),
          onPressed: _vm.running ? null : onTap,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4),
        ),
      );

  Widget _fileTile(int i) {
    final f = _vm.files[i];
    final checked = _vm.sel.contains(i);
    return InkWell(
      onTap: _vm.running ? null : () => _vm.toggleSel(i, !checked),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.border.withValues(alpha: 0.4))),
        ),
        child: Row(children: [
          Checkbox(
            value: checked,
            onChanged: _vm.running
                ? null
                : (v) => _vm.toggleSel(i, v == true),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.name, style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
              Text('${f.trackCount} tracks | ${f.sizeLabel} | ${f.durLabel}',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 11)),
              if (f.trackCount > 0)
                Text(f.tracks.map((t) => t.detail).join('  |  '),
                    style: TextStyle(color: AppColors.textMuted, fontSize: 10),
                    overflow: TextOverflow.ellipsis),
            ]),
          ),
        ]),
      ),
    );
  }
}