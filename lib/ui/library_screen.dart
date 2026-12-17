import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/library_model.dart';
import '../data/models.dart';
import '../data/playlist_model.dart';
import '../data/video_model.dart';
import '../playback/player_service.dart';
import 'game_home_screen.dart';
import 'settings_screen.dart';
import 'video_player_screen.dart';
import 'widgets/track_tile.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _searchController = TextEditingController();
  String _query = '';
  bool _favoritesOnly = false;
  TrackSort _sort = TrackSort.recent;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _showAddToPlaylist(BuildContext context, Track track) {
    showDialog<void>(
      context: context,
      builder: (_) => _AddToPlaylistDialog(track: track),
    );
  }

  Future<void> _confirmDelete(BuildContext context, Track track) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer ce morceau ?'),
        content: Text('« ${track.title} » sera effacé de l’appareil.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      await context.read<LibraryModel>().delete(track);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryModel>();
    final vid = context.watch<VideoModel>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final visible =
        lib.view(query: _query, favoritesOnly: _favoritesOnly, sort: _sort);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Bibliothèque',
                        style: text.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800)),
                    Text(
                      '${lib.tracks.length} '
                      '${lib.tracks.length > 1 ? "morceaux" : "morceau"} · '
                      '${formatSize(lib.totalBytes)}',
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Blind Test',
                icon: const Icon(Icons.quiz_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('Blind Test')),
                      body: const SafeArea(child: GameHomeScreen()),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Paramètres',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
              ),
            ],
          ),
        ),
        TabBar(
          controller: _tabController,
          dividerColor: Colors.transparent,
          tabs: [
            const Tab(height: 40, text: 'Musique'),
            Tab(
              height: 40,
              text: 'Vidéos'
                  '${vid.videos.isNotEmpty ? " (${vid.videos.length})" : ""}',
            ),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              lib.tracks.isEmpty
                  ? _empty(context, Icons.library_music, 'Aucun morceau',
                      'Ajoute un morceau depuis l’onglet « Ajouter »')
                  : CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(child: _toolbar(context, visible)),
                        if (visible.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _empty(
                                context,
                                _favoritesOnly
                                    ? Icons.favorite_border
                                    : Icons.search_off,
                                _favoritesOnly
                                    ? 'Aucun favori'
                                    : 'Aucun résultat',
                                _favoritesOnly
                                    ? 'Ajoute des favoris via le menu ⋮ d’un morceau'
                                    : 'Essaie un autre mot-clé'),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(8, 0, 4, 24),
                            sliver: SliverList.builder(
                              itemCount: visible.length,
                              itemBuilder: (ctx, i) {
                                final t = visible[i];
                                return TrackTile(
                                  track: t,
                                  onTap: () => ctx
                                      .read<PlayerService>()
                                      .playQueue(visible, i),
                                  onAddToPlaylist: () =>
                                      _showAddToPlaylist(ctx, t),
                                  onRemove: () => _confirmDelete(ctx, t),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
              vid.videos.isEmpty
                  ? _empty(context, Icons.movie_outlined, 'Aucune vidéo',
                      'Télécharge une vidéo en MP4 depuis l’onglet « Ajouter »')
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(8, 8, 4, 24),
                      itemCount: vid.videos.length,
                      itemBuilder: (ctx, i) {
                        final v = vid.videos[i];
                        return _VideoTile(
                          video: v,
                          onTap: () => Navigator.of(ctx).push(
                            MaterialPageRoute(
                              builder: (_) => VideoPlayerScreen(video: v),
                            ),
                          ),
                          onDelete: () => vid.delete(v),
                        );
                      },
                    ),
            ],
          ),
        ),
      ],
    );
  }

  /// Recherche locale + filtres + boutons Tout lire / Aléatoire.
  Widget _toolbar(BuildContext context, List<Track> visible) {
    final player = context.read<PlayerService>();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 44,
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Rechercher dans la bibliothèque',
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                filled: true,
                contentPadding: EdgeInsets.zero,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _searchController.clear();
                          _query = '';
                        }),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilterChip(
                visualDensity: VisualDensity.compact,
                avatar: Icon(
                    _favoritesOnly ? Icons.favorite : Icons.favorite_border,
                    size: 16),
                label: const Text('Favoris'),
                selected: _favoritesOnly,
                showCheckmark: false,
                onSelected: (v) => setState(() => _favoritesOnly = v),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<TrackSort>(
                tooltip: 'Trier',
                initialValue: _sort,
                onSelected: (s) => setState(() => _sort = s),
                itemBuilder: (_) => [
                  for (final s in TrackSort.values)
                    PopupMenuItem(value: s, child: Text(s.label)),
                ],
                child: Chip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.sort, size: 16),
                  label: Text(_sort.label),
                ),
              ),
              const Spacer(),
              IconButton.filledTonal(
                tooltip: 'Aléatoire',
                visualDensity: VisualDensity.compact,
                onPressed: visible.isEmpty
                    ? null
                    : () async {
                        final shuffled = List.of(visible)..shuffle();
                        await player.playQueue(shuffled, 0);
                      },
                icon: const Icon(Icons.shuffle, size: 20),
              ),
              const SizedBox(width: 4),
              IconButton.filled(
                tooltip: 'Tout lire',
                visualDensity: VisualDensity.compact,
                onPressed:
                    visible.isEmpty ? null : () => player.playQueue(visible, 0),
                icon: const Icon(Icons.play_arrow, size: 22),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _empty(
      BuildContext context, IconData icon, String title, String subtitle) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 56,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5)),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(subtitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _VideoTile extends StatelessWidget {
  final Video video;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  const _VideoTile({
    required this.video,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 78,
                height: 44,
                child: video.thumbnailPath != null
                    ? Image.file(File(video.thumbnailPath!), fit: BoxFit.cover)
                    : Container(
                        color: scheme.primaryContainer,
                        child: const Icon(Icons.movie_outlined),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(video.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge
                          ?.copyWith(fontWeight: FontWeight.w600)),
                  Text(
                    [
                      if (video.author != null) video.author!,
                      formatDuration(video.durationSec),
                      formatSize(video.fileSizeBytes),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Supprimer',
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddToPlaylistDialog extends StatefulWidget {
  final Track track;
  const _AddToPlaylistDialog({required this.track});

  @override
  State<_AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<_AddToPlaylistDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = context.watch<PlaylistModel>();
    return AlertDialog(
      title: const Text('Ajouter à une playlist'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...model.playlists.map(
              (pl) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.queue_music),
                title: Text(pl.name),
                onTap: () {
                  model.addTrack(pl.id, widget.track.id);
                  Navigator.pop(context);
                },
              ),
            ),
            const Divider(),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(hintText: 'Nouvelle playlist…'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fermer'),
        ),
        TextButton(
          onPressed: () {
            model.createAndAddTrack(_controller.text, widget.track.id);
            Navigator.pop(context);
          },
          child: const Text('Créer et ajouter'),
        ),
      ],
    );
  }
}
