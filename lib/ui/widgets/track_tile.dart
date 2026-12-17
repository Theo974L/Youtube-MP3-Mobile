import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/library_model.dart';
import '../../data/models.dart';
import '../../playback/player_service.dart';

/// Pochette carrée arrondie (miniature YouTube recadrée au centre).
class Artwork extends StatelessWidget {
  final String? url;
  final double size;
  final double radius;
  final IconData fallback;

  const Artwork({
    super.key,
    required this.url,
    this.size = 44,
    this.radius = 8,
    this.fallback = Icons.music_note,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      color: scheme.primaryContainer,
      alignment: Alignment.center,
      child: Icon(fallback,
          size: size * 0.5, color: scheme.onPrimaryContainer),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: url == null
            ? placeholder
            : CachedNetworkImage(
                imageUrl: url!,
                fit: BoxFit.cover,
                placeholder: (_, __) => placeholder,
                errorWidget: (_, __, ___) => placeholder,
              ),
      ),
    );
  }
}

/// Actions possibles depuis le menu « ⋮ » d'un morceau.
enum TrackAction { playNext, addToQueue, addToPlaylist, favorite, remove }

/// Ligne compacte d'un morceau : pochette 44 px, titre, artiste · durée,
/// indicateur de lecture et menu d'actions.
class TrackTile extends StatelessWidget {
  final Track track;
  final VoidCallback onTap;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onRemove;
  final String removeLabel;
  final IconData removeIcon;
  final Widget? trailing;

  const TrackTile({
    super.key,
    required this.track,
    required this.onTap,
    this.onAddToPlaylist,
    this.onRemove,
    this.removeLabel = 'Supprimer',
    this.removeIcon = Icons.delete_outline,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final player = context.watch<PlayerService>();
    final lib = context.watch<LibraryModel>();
    final isCurrent = player.current?.id == track.id;
    final favorite = lib.isFavorite(track.id);

    final subtitle = [
      if (track.artist != null && track.artist!.isNotEmpty) track.artist!,
      if (track.durationSec > 0) formatDuration(track.durationSec),
    ].join(' · ');

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                Artwork(url: track.thumbnailUrl),
                if (isCurrent)
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.black45,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      player.isPlaying ? Icons.graphic_eq : Icons.pause,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: isCurrent ? scheme.primary : null,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            if (favorite)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Icon(Icons.favorite, size: 16, color: scheme.primary),
              ),
            if (trailing != null) trailing!,
            PopupMenuButton<TrackAction>(
              tooltip: 'Options',
              icon: const Icon(Icons.more_vert, size: 20),
              onSelected: (a) => _onAction(context, a),
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: TrackAction.playNext,
                  child: _MenuRow(Icons.playlist_play, 'Lire ensuite'),
                ),
                const PopupMenuItem(
                  value: TrackAction.addToQueue,
                  child: _MenuRow(Icons.queue_music, 'Ajouter à la file'),
                ),
                if (onAddToPlaylist != null)
                  const PopupMenuItem(
                    value: TrackAction.addToPlaylist,
                    child: _MenuRow(Icons.playlist_add, 'Ajouter à une playlist'),
                  ),
                PopupMenuItem(
                  value: TrackAction.favorite,
                  child: _MenuRow(
                    favorite ? Icons.favorite : Icons.favorite_border,
                    favorite ? 'Retirer des favoris' : 'Ajouter aux favoris',
                  ),
                ),
                if (onRemove != null)
                  PopupMenuItem(
                    value: TrackAction.remove,
                    child: _MenuRow(removeIcon, removeLabel),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _onAction(BuildContext context, TrackAction action) {
    final player = context.read<PlayerService>();
    final messenger = ScaffoldMessenger.of(context);
    void toast(String msg) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(msg), duration: const Duration(seconds: 2)));

    switch (action) {
      case TrackAction.playNext:
        player.playNext(track);
        toast('Lu juste après le morceau en cours');
      case TrackAction.addToQueue:
        player.addToQueue(track);
        toast('Ajouté à la file d’attente');
      case TrackAction.addToPlaylist:
        onAddToPlaylist?.call();
      case TrackAction.favorite:
        context.read<LibraryModel>().toggleFavorite(track.id);
      case TrackAction.remove:
        onRemove?.call();
    }
  }
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  const _MenuRow(this.icon, this.label);

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Text(label),
        ],
      );
}
