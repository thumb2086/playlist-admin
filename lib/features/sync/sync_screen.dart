import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../../services/sync_client.dart';
import '../../services/sync_server.dart';
import '../../services/config_service.dart';
import '../../widgets/dark_theme.dart';
import 'sync_viewmodel.dart';

/// 手機一鍵同步：從區網電腦把 mp3 拉下來（全程區網、不耗行動數據）。
/// 電腦端先在「設定 → 手機同步（區網）」打開開關。
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  final _ipCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '${SyncServer.httpPortBase}');
  final _tokenCtrl = TextEditingController(
      text: ConfigService.instance.config.syncServerToken);
  late final SyncViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = SyncViewModel();
    _vm.onTokenSynced = (t) => _tokenCtrl.text = t;
    _vm.addListener(_onVm);
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _ipCtrl.dispose();
    _portCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _discover() => _vm.discover(_tokenCtrl.text);

  Future<void> _connect(SyncHost h) => _vm.connect(h);

  Future<void> _connectManual() => _vm.connectManual(
        raw: _ipCtrl.text,
        portText: _portCtrl.text,
        tokenText: _tokenCtrl.text,
      );

  /// 掃電腦設定頁的 QR（內容就是 http://ip:port）：掃到→ping→連線。
  /// 相機被拒/掃到別的東西都有文字回報，不靜默失敗。
  Future<void> _scanQr() async {
    if (_vm.busy) return;
    String? code;
    try {
      code = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const _ScanPage()),
      );
    } catch (e) {
      _vm.say('開相機失敗：$e（檢查相機權限）');
      return;
    }
    if (!mounted || code == null || code.isEmpty) return;
    await _vm.handleScannedCode(code, tokenText: _tokenCtrl.text);
  }

  Future<void> _diff() => _vm.diff();

  Future<void> _syncPlaylists() => _vm.syncPlaylists();

  /// 清除非歌單歌曲：確認後只刪 App 音樂資料夾內的檔案（含歌詞與單曲封面）。
  Future<void> _cleanupExtras() async {
    if (_vm.busy || _vm.extraFiles.isEmpty) return;
    final mb = (_vm.extraBytes / 1048576).toStringAsFixed(1);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('清除非歌單歌曲？'),
        content: Text(
            '將刪除手機 App 音樂資料夾中 ${_vm.extraFiles.length} 首不在任何歌單的歌曲（約 $mb MB），連同它們的歌詞檔與單曲封面快取。\n\n只刪 App 資料夾內的檔案，不影響電腦端的音樂庫。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消')),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: AppColors.accentInk),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _vm.cleanupExtras();
  }

  Future<void> _syncAll() async {
    final msg = await _vm.syncAll();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = _vm.host;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('從電腦同步',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        backgroundColor: AppColors.bg,
      ),
      body: Padding(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('掃電腦配對 QR 一鍵連線：同區網自動直連，不在區網走遠端隧道。電腦端先開「設定 → 手機同步」。',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _vm.busy ? null : _scanQr,
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                  label: const Text('掃 QR 配對'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: AppColors.accentInk,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _vm.busy ? null : _discover,
                  icon: _vm.busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.radar_rounded, size: 16),
                  label: const Text('搜尋區網電腦'),
                ),
              ),
            ]),
            if (_vm.hosts.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final host in _vm.hosts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: InkWell(
                    onTap: _vm.busy ? null : () => _connect(host),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: h?.ip == host.ip && h?.port == host.port
                            ? AppColors.accentDim
                            : AppColors.surfaceLight,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(children: [
                        Icon(Icons.computer_rounded,
                            size: 16, color: AppColors.textMuted),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text('$host',
                                style: const TextStyle(fontSize: 13))),
                        if (h?.ip == host.ip && h?.port == host.port)
                          const Icon(Icons.check_circle,
                              size: 16, color: AppColors.accent),
                      ]),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 4),
            // 手動連線收進進階區：主流程是掃 QR 配對，手輸只當備援。
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('手動連線（進階）',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              children: [
                Row(children: [
                  Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _ipCtrl,
                        keyboardType: TextInputType.text,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          hintText: 'IP 或遠端網址（https://…）',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      )),
                  const SizedBox(width: 8),
                  Expanded(
                      flex: 1,
                      child: TextField(
                        controller: _portCtrl,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          hintText: 'port',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly
                        ],
                      )),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _vm.busy ? null : _connectManual,
                    child: const Text('連線'),
                  ),
                ]),
                const SizedBox(height: 8),
                TextField(
                  controller: _tokenCtrl,
                  obscureText: true,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    hintText: 'Token（掃 QR 配對後自動帶入；手輸時才填）',
                    isDense: true,
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.key_rounded, size: 16),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
            const SizedBox(height: 12),
            if (_vm.status.isNotEmpty)
              Text(_vm.status,
                  style: TextStyle(
                      fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 8),
            if (h != null) ...[
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _vm.busy ? null : _diff,
                    icon: const Icon(Icons.compare_arrows_rounded, size: 16),
                    label: Text(_vm.missing.isEmpty ? '比對差異' : '重新比對'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: (_vm.busy || _vm.missing.isEmpty) ? null : _syncAll,
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: Text(_vm.missing.isEmpty
                        ? '一鍵同步'
                        : '一鍵同步（${_vm.missing.length}）'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: AppColors.accentInk,
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              // 歌單同步：m3u8 拉回來＋urlNames 補上，音樂庫卡片才長得出來。
              // （之前只同步音樂檔，手機音乐庫永遠是空的。）
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _vm.busy ? null : _syncPlaylists,
                  icon: const Icon(Icons.playlist_add_check_rounded, size: 16),
                  label: Text(_vm.plsTotal > 0
                      ? '同步歌單（${_vm.plsDone}/${_vm.plsTotal}）'
                      : '同步歌單'),
                ),
              ),
              if (_vm.extraFiles.isNotEmpty) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _vm.busy ? null : _cleanupExtras,
                    icon: const Icon(Icons.delete_sweep_rounded, size: 16),
                    label: Text('清除非歌單歌曲（${_vm.extraFiles.length}）'),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.error),
                  ),
                ),
              ],
              if (_vm.busy && _vm.total > 0) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: _vm.total > 0 ? _vm.done / _vm.total : 0,
                    minHeight: 5,
                    backgroundColor: AppColors.surfaceLight,
                    valueColor:
                        const AlwaysStoppedAnimation(AppColors.accent),
                  ),
                ),
                const SizedBox(height: 4),
                Text('${_vm.done}/${_vm.total}${_vm.failed > 0 ? '（失敗 ${_vm.failed}）' : ''} · ${_vm.current}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11, color: AppColors.textMuted)),
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: () => _vm.cancelRun(),
                  icon: const Icon(Icons.stop_rounded, size: 14),
                  label: const Text('取消',
                      style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// QR 掃描頁（同步電腦用）：對準電腦設定頁的 QR 即自動回傳網址。
class _ScanPage extends StatefulWidget {
  const _ScanPage();
  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  final _ctl = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);
  bool _done = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('掃電腦 QR', style: TextStyle(fontSize: 15)),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: MobileScanner(
        controller: _ctl,
        onDetect: (cap) {
          if (_done || cap.barcodes.isEmpty) return;
          final v = cap.barcodes.first.rawValue;
          if (v == null || v.isEmpty) return;
          _done = true;
          Navigator.of(context).pop(v);
        },
      ),
    );
  }
}
