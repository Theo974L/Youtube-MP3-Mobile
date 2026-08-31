import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/library_model.dart';
import '../data/models.dart';
import '../data/playlist_import_model.dart';
import '../data/playlist_model.dart';
import '../data/youtube_service.dart';

/// Détail d'une playlist YouTube : liste ses morceaux et permet de tous les
/// télécharger d'un coup dans une nouvelle playlist locale.
class YoutubePlaylistScreen extends StatefulWidget {
  final YoutubePlaylist playlist;
  const YoutubePlaylistScreen({super.key, required this.playlist});

  @override
  State<YoutubePlaylistScreen> createState() => _YoutubePlaylistScreenState();
}

class _YoutubePlaylistScreenState extends State<YoutubePlaylistScreen> {
  List<SearchResult>? _videos;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final videos =
          await context.read<YoutubeService>().playlistVideos(widget.playlist.id);
      if (!mounted) return;
      setState(() {
        _videos = videos;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Impossible de lire cette playlist';
        _loading = false;
      });
    }
  }

  Future<void> _startImport() async {
    final videos = _videos;
    if (videos == null || videos.isEmpty) return;

    final importer = context.read<PlaylistImportModel>();
    final messenger = ScaffoldMessenger.of(context);

    final id = await importer.import(
      name: widget.playlist.title,
      videos: videos,
    );

    if (!mounted) return;
    await context.read<PlaylistModel>().refresh();
    await context.read<LibraryModel>().refresh();

    final message = importer.message;
    if (message != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
      importer.consumeMessage();
    }
    if (id != null && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final importer = context.watch<PlaylistImportModel>();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.playlist.title,
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: Column(
        children: [
          if (importer.importing) _ImportProgress(importer: importer),
          Expanded(child: _body()),
        ],
      ),
      bottomNavigationBar: _bottomBar(importer),
    );
  }

  Widget? _bottomBar(PlaylistImportModel importer) {
    final videos = _videos;
    if (videos == null || videos.isEmpty) return null;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: importer.importing
            ? OutlinedButton.icon(
                onPressed: importer.cancelRequested ? null : importer.cancel,
                icon: const Icon(Icons.stop),
                label: Text(importer.cancelRequested
                    ? 'Arrêt en cours…'
                    : 'Arrêter l’import'),
              )
            : FilledButton.icon(
                onPressed: _startImport,
                icon: const Icon(Icons.download),
                label: Text('Télécharger les ${videos.length} morceaux'),
              ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _load,
              child: const Text('Réessayer'),
            ),
          ],
        ),
      );
    }
    final videos = _videos ?? const <SearchResult>[];
    if (videos.isEmpty) {
      return const Center(child: Text('Cette playlist ne contient aucun morceau'));
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: videos.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) => _VideoRow(index: i + 1, video: videos[i]),
    );
  }
}

class _ImportProgress extends StatelessWidget {
  final PlaylistImportModel importer;
  const _ImportProgress({required this.importer});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // On intègre l'avancement du morceau en cours pour une barre qui progresse
    // en continu plutôt que par paliers.
    final overall = importer.total == 0
        ? 0.0
        : ((importer.done + (importer.currentProgress ?? 0)) / importer.total)
            .clamp(0.0, 1.0);

    return Material(
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Téléchargement ${importer.done}/${importer.total}'
              '${importer.failed > 0 ? " · ${importer.failed} échec(s)" : ""}',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: scheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
            ),
            if (importer.currentTitle != null) ...[
              const SizedBox(height: 2),
              Text(
                importer.currentTitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onPrimaryContainer),
              ),
            ],
            const SizedBox(height: 8),
            LinearProgressIndicator(value: overall),
          ],
        ),
      ),
    );
  }
}

class _VideoRow extends StatelessWidget {
  final int index;
  final SearchResult video;
  const _VideoRow({required this.index, required this.video});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 26,
          child: Text('$index',
              style: Theme.of(context).textTheme.labelSmall,
              textAlign: TextAlign.center),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 64,
            height: 40,
            child: video.thumbnailUrl != null
                ? CachedNetworkImage(
                    imageUrl: video.thumbnailUrl!,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => const Icon(Icons.music_note),
                  )
                : Container(color: scheme.surfaceVariant),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(video.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium),
              Text(
                [
                  if (video.author != null) video.author!,
                  if (video.durationSec > 0) formatDuration(video.durationSec),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
