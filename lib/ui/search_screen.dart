import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/library_model.dart';
import '../data/models.dart';
import '../data/video_model.dart';
import '../data/youtube_service.dart';
import 'youtube_playlist_screen.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

enum _SearchMode { tracks, playlists }

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  bool _loading = false;
  bool _searched = false;
  _SearchMode _mode = _SearchMode.tracks;
  List<SearchResult> _results = [];
  List<YoutubePlaylist> _playlistResults = [];
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _looksLikeUrl(String q) =>
      q.startsWith('http') ||
      q.contains('youtube.com') ||
      q.contains('youtu.be');

  Future<void> _search() async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    FocusScope.of(context).unfocus();

    // Un lien de playlist bascule automatiquement sur le mode playlists.
    if (YoutubeService.looksLikePlaylistUrl(q) &&
        _mode != _SearchMode.playlists) {
      setState(() => _mode = _SearchMode.playlists);
    }

    setState(() {
      _loading = true;
      _searched = true;
      _error = null;
      _results = [];
      _playlistResults = [];
    });
    try {
      final yt = context.read<YoutubeService>();
      if (_mode == _SearchMode.playlists) {
        final playlists = YoutubeService.looksLikePlaylistUrl(q)
            ? [await yt.resolvePlaylist(q)]
            : await yt.searchPlaylists(q);
        if (mounted) setState(() => _playlistResults = playlists);
      } else {
        final results =
            _looksLikeUrl(q) ? [await yt.resolve(q)] : await yt.search(q);
        if (mounted) setState(() => _results = results);
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Recherche échouée');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _changeMode(_SearchMode mode) {
    if (mode == _mode) return;
    setState(() {
      _mode = mode;
      _results = [];
      _playlistResults = [];
      _searched = false;
      _error = null;
    });
    if (_controller.text.trim().isNotEmpty) _search();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Ajouter',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      )),
              const SizedBox(height: 12),
              SegmentedButton<_SearchMode>(
                segments: const [
                  ButtonSegment(
                    value: _SearchMode.tracks,
                    icon: Icon(Icons.music_note),
                    label: Text('Morceaux'),
                  ),
                  ButtonSegment(
                    value: _SearchMode.playlists,
                    icon: Icon(Icons.queue_music),
                    label: Text('Playlists'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => _changeMode(s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: InputDecoration(
                  hintText: _mode == _SearchMode.playlists
                      ? 'Nom ou lien de playlist…'
                      : 'Titre ou lien YouTube…',
                  prefixIcon: const Icon(Icons.search),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  suffixIcon: _controller.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _controller.clear()),
                        ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(child: Text(_error!));
    }
    if (_mode == _SearchMode.playlists) {
      if (!_searched) {
        return _hint('Recherche une playlist',
            'Tape un nom, ou colle un lien de playlist YouTube.');
      }
      if (_playlistResults.isEmpty) {
        return _hint('Aucune playlist', 'Essaie d’autres mots-clés.');
      }
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: _playlistResults.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (ctx, i) => _PlaylistTile(playlist: _playlistResults[i]),
      );
    }

    if (!_searched) {
      return _hint(
          'Recherche un morceau', 'Tape un titre, ou colle un lien YouTube.');
    }
    if (_results.isEmpty) {
      return _hint('Aucun résultat', 'Essaie d’autres mots-clés.');
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (ctx, i) => _ResultTile(result: _results[i]),
    );
  }

  Widget _hint(String title, String subtitle) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search,
              size: 64, color: scheme.onSurfaceVariant.withOpacity(0.5)),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _PlaylistTile extends StatelessWidget {
  final YoutubePlaylist playlist;
  const _PlaylistTile({required this.playlist});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => YoutubePlaylistScreen(playlist: playlist),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 80,
                  height: 45,
                  child: playlist.thumbnailUrl != null
                      ? CachedNetworkImage(
                          imageUrl: playlist.thumbnailUrl!,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) =>
                              const Icon(Icons.queue_music),
                        )
                      : const Icon(Icons.queue_music),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(playlist.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    if (playlist.author != null)
                      Text(playlist.author!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall),
                    Text('${playlist.videoCount} morceaux',
                        style: Theme.of(context).textTheme.labelSmall),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final SearchResult result;
  const _ResultTile({required this.result});

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryModel>();
    final vid = context.watch<VideoModel>();
    final scheme = Theme.of(context).colorScheme;
    final downloadingAudio = lib.isDownloading(result.videoId);
    final downloadingVideo = vid.isDownloading(result.videoId);

    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 80,
                height: 45,
                child: result.thumbnailUrl != null
                    ? CachedNetworkImage(
                        imageUrl: result.thumbnailUrl!,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) =>
                            const Icon(Icons.music_note),
                      )
                    : const Icon(Icons.music_note),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(result.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w600)),
                  if (result.author != null)
                    Text(result.author!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall),
                  if (result.durationSec > 0)
                    Text(formatDuration(result.durationSec),
                        style: Theme.of(context).textTheme.labelSmall),
                ],
              ),
            ),
            const SizedBox(width: 4),
            if (lib.tracks.any((t) => t.youtubeId == result.videoId))
              const SizedBox(
                width: 40,
                height: 40,
                child: Tooltip(
                  message: 'Déjà dans la bibliothèque',
                  child: Icon(Icons.check_circle, size: 20),
                ),
              )
            else
              _FormatDownloadButton(
                tooltip: 'Télécharger l’audio (M4A)',
                icon: Icons.headphones,
                downloading: downloadingAudio,
                progress: lib.progressOf(result.videoId),
                onPressed: () => lib.download(result.videoId),
              ),
            _FormatDownloadButton(
              tooltip: 'Télécharger en MP4 (vidéo)',
              icon: Icons.movie_outlined,
              downloading: downloadingVideo,
              progress: vid.progressOf(result.videoId),
              onPressed: () => vid.download(result.videoId),
            ),
          ],
        ),
      ),
    );
  }
}

class _FormatDownloadButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool downloading;
  final double? progress;
  final VoidCallback onPressed;

  const _FormatDownloadButton({
    required this.tooltip,
    required this.icon,
    required this.downloading,
    required this.progress,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 40,
      height: 40,
      child: Center(
        child: downloading
            ? Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: progress,
                    ),
                  ),
                  if (progress != null)
                    Text(
                      '${(progress! * 100).round()}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            fontSize: 8,
                          ),
                    ),
                ],
              )
            : IconButton(
                tooltip: tooltip,
                icon: Icon(icon, size: 20),
                onPressed: onPressed,
              ),
      ),
    );
  }
}
