import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../playback/player_service.dart';
import 'full_player_screen.dart';
import 'widgets/track_tile.dart';

/// Lecteur réduit, flottant au-dessus de la barre de navigation :
/// pochette, titre, lecture/pause, suivant et barre de progression.
/// Balayer vers le haut ouvre le lecteur plein écran ; à gauche/droite
/// change de morceau.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  void _open(BuildContext context) => Navigator.of(context).push(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const FullPlayerScreen(),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    if (!player.hasMedia) return const SizedBox.shrink();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context),
          child: GestureDetector(
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < -200) _open(context);
            },
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -300) player.next();
              if (v > 300) player.previous();
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 6, 4, 4),
                  child: Row(
                    children: [
                      Artwork(url: track?.thumbnailUrl, size: 40),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track?.title ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                            if (track?.artist != null)
                              Text(
                                track!.artist!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall?.copyWith(
                                  color: scheme.onSecondaryContainer
                                      .withValues(alpha: 0.75),
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: player.isPlaying ? 'Pause' : 'Lecture',
                        onPressed: player.toggle,
                        icon: Icon(player.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded),
                      ),
                      IconButton(
                        tooltip: 'Suivant',
                        onPressed: player.next,
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                    ],
                  ),
                ),
                StreamBuilder<Duration>(
                  stream: player.positionStream,
                  builder: (context, snap) {
                    final total = player.duration.inMilliseconds;
                    final pos = (snap.data ?? Duration.zero).inMilliseconds;
                    return LinearProgressIndicator(
                      minHeight: 2,
                      value: total > 0 ? (pos / total).clamp(0.0, 1.0) : 0,
                      backgroundColor: Colors.transparent,
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
