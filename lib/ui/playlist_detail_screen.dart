import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/models.dart';
import '../data/playlist_model.dart';
import '../playback/player_service.dart';
import 'widgets/track_tile.dart';

class PlaylistDetailScreen extends StatefulWidget {
  final Playlist playlist;
  const PlaylistDetailScreen({super.key, required this.playlist});

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<Track> _tracks = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final tracks = await context.read<PlaylistModel>().tracksOf(widget.playlist.id);
    if (mounted) setState(() {
      _tracks = tracks;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.playlist.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Supprimer la playlist',
            onPressed: () async {
              await context.read<PlaylistModel>().delete(widget.playlist.id);
              if (mounted) Navigator.of(context).pop();
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_tracks.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        children: [
                          FilledButton.icon(
                            onPressed: () => context
                                .read<PlayerService>()
                                .playQueue(_tracks, 0),
                            icon: const Icon(Icons.play_arrow),
                            label: const Text('Tout lire'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            onPressed: () => context
                                .read<PlayerService>()
                                .playQueue(List.of(_tracks)..shuffle(), 0),
                            icon: const Icon(Icons.shuffle),
                            label: const Text('Aléatoire'),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: _tracks.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              'Playlist vide.\nAjoute des morceaux depuis la bibliothèque (icône +).',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(8, 0, 4, 24),
                          itemCount: _tracks.length,
                          itemBuilder: (ctx, i) {
                            final t = _tracks[i];
                            return TrackTile(
                              removeLabel: 'Retirer de la playlist',
                              removeIcon: Icons.remove_circle_outline,
                              track: t,
                              onTap: () => context
                                  .read<PlayerService>()
                                  .playQueue(_tracks, i),
                              onRemove: () async {
                                await context
                                    .read<PlaylistModel>()
                                    .removeTrack(widget.playlist.id, t.id);
                                _load();
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

