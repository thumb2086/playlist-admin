import 'package:flutter/material.dart';
import '../../widgets/dark_theme.dart';
import 'spotify_library_viewmodel.dart';

/// Spotify 官方音樂庫（PKCE 驗證）— 本機歌單之外的 browse / import 入口。
class SpotifyLibraryPage extends StatefulWidget {
  const SpotifyLibraryPage({super.key});
  @override
  State<SpotifyLibraryPage> createState() => _SpotifyLibraryPageState();
}

class _SpotifyLibraryPageState extends State<SpotifyLibraryPage> {
  final _clientIdCtrl = TextEditingController();
  late final SpotifyLibraryViewModel _vm;

  @override
  void initState() {
    super.initState();
    _vm = SpotifyLibraryViewModel();
    _vm.addListener(_onVm);
  }

  void _onVm() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final logged = _vm.loggedIn;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Spotify Library', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const Spacer(),
          if (logged) IconButton(onPressed: _vm.refresh, icon: const Icon(Icons.refresh_rounded), tooltip: '重新整理'),
          if (logged) IconButton(onPressed: _vm.logout, icon: const Icon(Icons.logout_rounded), tooltip: '登出'),
        ]),
        const SizedBox(height: 12),
        if (!logged) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: _clientIdCtrl, decoration: const InputDecoration(labelText: 'Spotify Client ID', hintText: 'from developer.spotify.com → Create app', border: OutlineInputBorder()), style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 8),
              ElevatedButton.icon(onPressed: _vm.loggingIn ? null : () => _vm.loginFlow(_clientIdCtrl.text), icon: _vm.loggingIn ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login_rounded), label: const Text('登入 Spotify (PKCE)')),
              const SizedBox(height: 8),
              Text('步驟：1) developer.spotify.com 建立 app → Redirect URI 註冊 http://127.0.0.1 (任意端口) → 複製 Client ID → 貼上上方。\n2) 按登入 → 瀏覽器授權 → 自動回傳 token。\nScopes：library/playlists read。', style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              if (_vm.status != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_vm.status!, style: const TextStyle(color: AppColors.accent, fontSize: 12))),
            ]),
          ),
        ] else ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in const [('playlists', '歌單'), ('tracks', '收藏'), ('albums', '專輯'), ('artists', '藝人'), ('shows', 'Podcast')])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(label: Text(f.$2, style: const TextStyle(fontSize: 12)), selected: _vm.tab == f.$1, onSelected: (_) => _vm.setTab(f.$1)),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          if (_vm.loading) const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_vm.status != null) Expanded(child: Center(child: Text(_vm.status!, style: const TextStyle(color: AppColors.error))))
          else Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_vm.tab == 'tracks' && _vm.items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: () {
                    final msg = _vm.enqueueLikedDownloads();
                    if (msg != null) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
                    }
                  },
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text('全部加入下載（${_vm.items.length} 首）', style: const TextStyle(fontSize: 12)),
                ),
              ),
            Expanded(child: ListView.builder(
            itemCount: _vm.items.length,
            itemBuilder: (ctx, i) {
              final it = _vm.items[i];
              final name = (it['name'] ?? it['track']?['name'] ?? '').toString();
              String sub = '';
              String? cover;
              String id = (it['id'] ?? '').toString();
              if (_vm.tab == 'playlists') {
                sub = '${it['tracks']?['total'] ?? '?'} 首 · ${(it['owner']?['display_name'] ?? '')}';
                cover = _cover(it['images']);
                id = (it['id'] ?? '').toString();
              } else if (_vm.tab == 'tracks') {
                final tr = it['track'] is Map ? it['track'] as Map : it;
                sub = (tr['artists'] is List && (tr['artists'] as List).isNotEmpty) ? (tr['artists'][0]['name'] ?? '').toString() : '';
                cover = _cover(tr['album']?['images']);
                id = '';
              } else if (_vm.tab == 'albums') {
                sub = (it['artists'] is List && (it['artists'] as List).isNotEmpty) ? (it['artists'][0]['name'] ?? '').toString() : '';
                cover = _cover(it['images']);
              } else if (_vm.tab == 'artists') {
                final followers = (it['followers'] is Map) ? (it['followers']['total'] as num?)?.toInt() : null;
                sub = followers != null ? '追蹤 $followers 人' : '藝人';
                cover = _cover(it['images']);
              } else if (_vm.tab == 'shows') {
                sub = (it['publisher'] ?? '').toString();
                cover = _cover(it['images']);
              }
              return ListTile(
                dense: true,
                leading: CachedCover(url: cover, width: 40, height: 40, radius: 4, label: name, subtitle: sub, icon: Icons.music_note_rounded),
                title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                trailing: _vm.tab == 'playlists'
                    ? IconButton(icon: const Icon(Icons.download_rounded, size: 18, color: AppColors.accent), tooltip: '匯入為本機歌單', onPressed: () async {
                      final msg = await _vm.importPlaylist(id, name);
                      if (msg != null && mounted) {
                        ScaffoldMessenger.of(context)
                            .showSnackBar(SnackBar(content: Text(msg)));
                      }
                    })
                    : _vm.tab == 'artists'
                        ? IconButton(icon: const Icon(Icons.play_arrow_rounded, size: 18, color: AppColors.accent), tooltip: '播放熱門曲目', onPressed: () async {
                          final msg = await _vm.playArtist(id, name);
                          if (msg != null && mounted) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(msg)));
                          }
                        })
                        : _vm.tab == 'tracks'
                            ? IconButton(icon: const Icon(Icons.download_rounded, size: 18, color: AppColors.accent), tooltip: '加入下載佇列', onPressed: () {
                              final msg = _vm.enqueueTrackDownload(it);
                              if (msg != null) {
                                ScaffoldMessenger.of(context)
                                    .showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
                              }
                            })
                            : null,
              );
            },
            )),
          ])),
        ],
      ]),
    );
  }

  String? _cover(dynamic images) {
    if (images is! List || images.isEmpty) return null;
    final first = images.first;
    if (first is Map) return first['url'] as String?;
    return null;
  }

  @override
  void dispose() {
    _vm.removeListener(_onVm);
    _vm.dispose();
    _clientIdCtrl.dispose();
    super.dispose();
  }
}
