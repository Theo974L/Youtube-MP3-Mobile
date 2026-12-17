import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';

import '../data/library_model.dart';
import '../data/models.dart';
import '../playback/player_service.dart';
import 'widgets/track_tile.dart';

class FullPlayerScreen extends StatefulWidget {
  const FullPlayerScreen({super.key});

  @override
  State<FullPlayerScreen> createState() => _FullPlayerScreenState();
}

class _FullPlayerScreenState extends State<FullPlayerScreen> {
  double? _dragMs;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Rafraîchit le compte à rebours de la minuterie de veille.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && context.read<PlayerService>().sleepMode != SleepMode.off) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final lib = context.watch<LibraryModel>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final favorite = track != null && lib.isFavorite(track.id);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Réduire',
          icon: const Icon(Icons.keyboard_arrow_down),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Lecture en cours', style: text.titleSmall),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'File d’attente',
            icon: const Icon(Icons.queue_music),
            onPressed: () => _showQueue(context),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final art = (c.maxWidth - 64).clamp(160.0, 340.0);
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  // Pochette
                  Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: scheme.shadow.withValues(alpha: 0.25),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Artwork(
                        url: track?.thumbnailUrl,
                        size: art.toDouble(),
                        radius: 20,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track?.title ?? '—',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            if (track?.artist != null)
                              Text(
                                track!.artist!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyLarge?.copyWith(
                                    color: scheme.onSurfaceVariant),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: favorite
                            ? 'Retirer des favoris'
                            : 'Ajouter aux favoris',
                        onPressed: track == null
                            ? null
                            : () => lib.toggleFavorite(track.id),
                        icon: Icon(
                          favorite ? Icons.favorite : Icons.favorite_border,
                          color: favorite ? scheme.primary : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SeekBar(
                    player: player,
                    dragMs: _dragMs,
                    onDrag: (v) => setState(() => _dragMs = v),
                    onDragEnd: (v) {
                      player.seek(Duration(milliseconds: v.round()));
                      setState(() => _dragMs = null);
                    },
                  ),
                  const SizedBox(height: 4),
                  // Commandes principales
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        tooltip: 'Aléatoire',
                        onPressed: player.toggleShuffle,
                        icon: Icon(Icons.shuffle,
                            color: player.shuffle
                                ? scheme.primary
                                : scheme.onSurfaceVariant),
                      ),
                      IconButton(
                        tooltip: 'Précédent',
                        iconSize: 36,
                        onPressed: player.previous,
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                      SizedBox(
                        width: 72,
                        height: 72,
                        child: IconButton.filled(
                          tooltip: player.isPlaying ? 'Pause' : 'Lecture',
                          iconSize: 40,
                          onPressed: player.toggle,
                          icon: Icon(player.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Suivant',
                        iconSize: 36,
                        onPressed: player.next,
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                      IconButton(
                        tooltip: switch (player.loopMode) {
                          LoopMode.off => 'Répéter : non',
                          LoopMode.all => 'Répéter : tout',
                          LoopMode.one => 'Répéter : ce morceau',
                        },
                        onPressed: player.cycleLoop,
                        icon: Icon(
                          player.loopMode == LoopMode.one
                              ? Icons.repeat_one
                              : Icons.repeat,
                          color: player.loopMode == LoopMode.off
                              ? scheme.onSurfaceVariant
                              : scheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Outils
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        IconButton(
                          tooltip: 'Reculer de 10 s',
                          onPressed: player.rewind,
                          icon: const Icon(Icons.replay_10),
                        ),
                        TextButton(
                          onPressed: () => _showSpeed(context),
                          child: Text('${_fmtSpeed(player.speed)}×'),
                        ),
                        _SleepButton(player: player),
                        if (player.handler.equalizer != null)
                          IconButton(
                            tooltip: 'Égaliseur',
                            onPressed: () => _showEqualizer(context),
                            icon: const Icon(Icons.equalizer),
                          ),
                        IconButton(
                          tooltip: 'Avancer de 10 s',
                          onPressed: player.forward,
                          icon: const Icon(Icons.forward_10),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.volume_down,
                          size: 20, color: scheme.onSurfaceVariant),
                      Expanded(
                        child: Slider(
                          value: player.volume,
                          onChanged: player.setVolume,
                        ),
                      ),
                      Icon(Icons.volume_up,
                          size: 20, color: scheme.onSurfaceVariant),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  static String _fmtSpeed(double s) =>
      s == s.roundToDouble() ? s.toStringAsFixed(1) : '$s';

  void _showSpeed(BuildContext context) {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final player = ctx.watch<PlayerService>();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Vitesse de lecture',
                    style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in speeds)
                      ChoiceChip(
                        label: Text('${_fmtSpeed(s)}×'),
                        selected: (player.speed - s).abs() < 0.01,
                        onSelected: (_) => player.setSpeed(s),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showQueue(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _QueueSheet(),
    );
  }

  void _showEqualizer(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _EqualizerSheet(),
    );
  }
}

/// Bouton de minuterie de mise en veille (affiche le temps restant).
class _SleepButton extends StatelessWidget {
  final PlayerService player;
  const _SleepButton({required this.player});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final remaining = player.sleepRemaining;
    final active = player.sleepMode != SleepMode.off;
    final label = switch (player.sleepMode) {
      SleepMode.timer when remaining != null =>
        '${remaining.inMinutes}:${(remaining.inSeconds % 60).toString().padLeft(2, '0')}',
      SleepMode.endOfTrack => 'Fin',
      _ => null,
    };

    return TextButton.icon(
      onPressed: () => _pick(context),
      icon: Icon(active ? Icons.bedtime : Icons.bedtime_outlined,
          color: active ? scheme.primary : scheme.onSurfaceVariant),
      label: Text(label ?? 'Veille',
          style: TextStyle(
              color: active ? scheme.primary : scheme.onSurfaceVariant)),
    );
  }

  void _pick(BuildContext context) {
    const minutes = [5, 15, 30, 45, 60, 90];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Arrêter la lecture…',
                  style: Theme.of(ctx).textTheme.titleMedium),
            ),
            for (final m in minutes)
              ListTile(
                dense: true,
                leading: const Icon(Icons.timer_outlined),
                title: Text('Dans $m minutes'),
                onTap: () {
                  player.setSleepTimer(Duration(minutes: m));
                  Navigator.pop(ctx);
                },
              ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.music_off_outlined),
              title: const Text('À la fin du morceau'),
              onTap: () {
                player.sleepAtEndOfTrack();
                Navigator.pop(ctx);
              },
            ),
            if (player.sleepMode != SleepMode.off)
              ListTile(
                dense: true,
                leading: const Icon(Icons.close),
                title: const Text('Désactiver la minuterie'),
                onTap: () {
                  player.cancelSleep();
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// File d'attente : toucher pour y aller, glisser pour réordonner,
/// balayer pour retirer.
class _QueueSheet extends StatelessWidget {
  const _QueueSheet();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final queue = player.queue;
    final current = player.currentIndex;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.7,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'File d’attente · ${queue.length} '
              '${queue.length > 1 ? "morceaux" : "morceau"}',
              style: text.titleMedium,
            ),
          ),
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              itemCount: queue.length,
              onReorder: (from, to) {
                if (to > from) to -= 1;
                player.moveInQueue(from, to);
              },
              itemBuilder: (ctx, i) {
                final Track t = queue[i];
                final isCurrent = i == current;
                return Dismissible(
                  key: ValueKey('q-$i-${t.id}'),
                  direction: isCurrent
                      ? DismissDirection.none
                      : DismissDirection.endToStart,
                  onDismissed: (_) => player.removeFromQueue(i),
                  background: Container(
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 20),
                    color: scheme.errorContainer,
                    child: Icon(Icons.delete_outline,
                        color: scheme.onErrorContainer),
                  ),
                  child: ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    onTap: () => player.jumpTo(i),
                    leading: Artwork(url: t.thumbnailUrl, size: 40),
                    title: Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: isCurrent ? scheme.primary : null,
                      ),
                    ),
                    subtitle: t.artist == null
                        ? null
                        : Text(t.artist!,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: ReorderableDragStartListener(
                      index: i,
                      child: Icon(
                          isCurrent ? Icons.graphic_eq : Icons.drag_handle,
                          color: isCurrent ? scheme.primary : null),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Égaliseur Android (bandes du système) + amplification du volume.
class _EqualizerSheet extends StatelessWidget {
  const _EqualizerSheet();

  @override
  Widget build(BuildContext context) {
    final handler = context.read<PlayerService>().handler;
    final eq = handler.equalizer!;
    final loud = handler.loudness!;
    final text = Theme.of(context).textTheme;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: StreamBuilder<bool>(
          stream: eq.enabledStream,
          builder: (context, enabledSnap) {
            final enabled = enabledSnap.data ?? false;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Égaliseur', style: text.titleMedium),
                  value: enabled,
                  onChanged: eq.setEnabled,
                ),
                FutureBuilder<AndroidEqualizerParameters>(
                  future: eq.parameters,
                  builder: (context, snap) {
                    final params = snap.data;
                    if (params == null) {
                      return const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                              'Lance un morceau pour régler l’égaliseur.'),
                        ),
                      );
                    }
                    return SizedBox(
                      height: 220,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          for (final band in params.bands)
                            Expanded(
                              child: StreamBuilder<double>(
                                stream: band.gainStream,
                                builder: (context, g) => Column(
                                  children: [
                                    Expanded(
                                      child: RotatedBox(
                                        quarterTurns: -1,
                                        child: Slider(
                                          min: params.minDecibels,
                                          max: params.maxDecibels,
                                          value: (g.data ?? band.gain).clamp(
                                              params.minDecibels,
                                              params.maxDecibels),
                                          onChanged: enabled
                                              ? band.setGain
                                              : null,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      _hz(band.centerFrequency),
                                      style: text.labelSmall,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),
                StreamBuilder<bool>(
                  stream: loud.enabledStream,
                  builder: (context, s) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Amplifier le volume'),
                    value: s.data ?? false,
                    onChanged: loud.setEnabled,
                  ),
                ),
                StreamBuilder<double>(
                  stream: loud.targetGainStream,
                  builder: (context, s) => Slider(
                    min: 0,
                    max: 10,
                    value: (s.data ?? 0).clamp(0.0, 10.0),
                    label: '+${(s.data ?? 0).toStringAsFixed(0)} dB',
                    divisions: 10,
                    onChanged: (v) => loud.setTargetGain(v),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  static String _hz(double hz) =>
      hz >= 1000 ? '${(hz / 1000).toStringAsFixed(1)}k' : '${hz.round()}';
}

class _SeekBar extends StatelessWidget {
  final PlayerService player;
  final double? dragMs;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onDragEnd;

  const _SeekBar({
    required this.player,
    required this.dragMs,
    required this.onDrag,
    required this.onDragEnd,
  });

  static String _fmt(Duration d) => formatDuration(d.inSeconds);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final duration = player.duration;
        final maxMs = duration.inMilliseconds > 0
            ? duration.inMilliseconds.toDouble()
            : 1.0;
        final posMs =
            (snapshot.data ?? Duration.zero).inMilliseconds.toDouble();
        final value = (dragMs ?? posMs).clamp(0.0, maxMs).toDouble();
        final style = Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: scheme.onSurfaceVariant);
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 16),
              ),
              child: Slider(
                value: value,
                max: maxMs,
                onChanged: onDrag,
                onChangeEnd: onDragEnd,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_fmt(Duration(milliseconds: value.round())),
                      style: style),
                  Text(
                    '-${_fmt(duration - Duration(milliseconds: value.round()))}',
                    style: style,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
