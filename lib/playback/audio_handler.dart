import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models.dart';

/// Pont entre le lecteur (just_audio) et le système (audio_service) :
/// notification média, contrôles écran verrouillé/casque, lecture en fond.
/// Gère aussi la file d'attente modifiable (lire ensuite, ajouter, déplacer,
/// retirer) et les effets audio Android (égaliseur, amplification).
class AudioPlayerHandler extends BaseAudioHandler with SeekHandler {
  /// Égaliseur système (Android uniquement, null ailleurs).
  final AndroidEqualizer? equalizer =
      Platform.isAndroid ? AndroidEqualizer() : null;

  /// Amplification du volume (Android uniquement, null ailleurs).
  final AndroidLoudnessEnhancer? loudness =
      Platform.isAndroid ? AndroidLoudnessEnhancer() : null;

  late final AudioPlayer player = AudioPlayer(
    audioPipeline: Platform.isAndroid
        ? AudioPipeline(androidAudioEffects: [equalizer!, loudness!])
        : null,
  );

  /// Pas de saut pour les boutons avance / retour rapide.
  static const skipInterval = Duration(seconds: 10);

  List<Track> _tracks = [];
  ConcatenatingAudioSource? _playlist;

  /// Morceaux de la file, dans l'ordre de la source (pas de l'aléatoire).
  List<Track> get tracks => List.unmodifiable(_tracks);

  AudioPlayerHandler() {
    // Diffuse l'état du player vers le système.
    player.playbackEventStream.map(_transform).pipe(playbackState);
    // Met à jour la notification quand on change de piste / connaît la durée.
    player.currentIndexStream.listen((i) {
      if (i != null && i < _tracks.length) mediaItem.add(_item(_tracks[i]));
    });
    player.durationStream.listen((d) {
      final i = player.currentIndex;
      if (i != null && i < _tracks.length) mediaItem.add(_item(_tracks[i], d));
    });
  }

  Track? get currentTrack {
    final i = player.currentIndex;
    if (i == null || i < 0 || i >= _tracks.length) return null;
    return _tracks[i];
  }

  Future<void> playTracks(List<Track> tracks, int index) async {
    _tracks = List.of(tracks);
    _playlist = ConcatenatingAudioSource(
      children: _tracks.map(_source).toList(),
    );
    _publishQueue();
    await player.setAudioSource(_playlist!, initialIndex: index);
    player.play();
  }

  /// Insère [track] juste après le morceau en cours.
  Future<void> playNext(Track track) async {
    final playlist = _playlist;
    if (playlist == null) return playTracks([track], 0);
    final at = (player.currentIndex ?? -1) + 1;
    _tracks.insert(at, track);
    await playlist.insert(at, _source(track));
    _publishQueue();
  }

  /// Ajoute [track] à la fin de la file.
  Future<void> addToQueue(Track track) async {
    final playlist = _playlist;
    if (playlist == null) return playTracks([track], 0);
    _tracks.add(track);
    await playlist.add(_source(track));
    _publishQueue();
  }

  Future<void> removeFromQueue(int index) async {
    final playlist = _playlist;
    if (playlist == null || index < 0 || index >= _tracks.length) return;
    _tracks.removeAt(index);
    await playlist.removeAt(index);
    _publishQueue();
  }

  Future<void> moveInQueue(int from, int to) async {
    final playlist = _playlist;
    if (playlist == null || from == to) return;
    final t = _tracks.removeAt(from);
    _tracks.insert(to, t);
    await playlist.move(from, to);
    _publishQueue();
  }

  AudioSource _source(Track t) => AudioSource.uri(Uri.file(t.filePath));

  void _publishQueue() => queue.add(_tracks.map((t) => _item(t)).toList());

  MediaItem _item(Track t, [Duration? duration]) => MediaItem(
        id: t.id.toString(),
        title: t.title,
        artist: t.artist,
        duration: duration ?? Duration(seconds: t.durationSec),
        artUri: t.thumbnailUrl != null ? Uri.tryParse(t.thumbnailUrl!) : null,
      );

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> seek(Duration position) => player.seek(position);

  @override
  Future<void> skipToNext() => player.seekToNext();

  /// Comme sur tous les lecteurs : après 3 s, « précédent » revient au début
  /// du morceau ; avant, il passe au morceau précédent.
  @override
  Future<void> skipToPrevious() async {
    if (player.position > const Duration(seconds: 3) ||
        !player.hasPrevious) {
      await player.seek(Duration.zero);
    } else {
      await player.seekToPrevious();
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    await player.seek(Duration.zero, index: index);
    if (!player.playing) player.play();
  }

  @override
  Future<void> fastForward() => _skipBy(skipInterval);

  @override
  Future<void> rewind() => _skipBy(-skipInterval);

  Future<void> _skipBy(Duration offset) async {
    var target = player.position + offset;
    final duration = player.duration;
    if (target < Duration.zero) target = Duration.zero;
    if (duration != null && target > duration) target = duration;
    await player.seek(target);
  }

  @override
  Future<void> setSpeed(double speed) => player.setSpeed(speed);

  @override
  Future<void> stop() async {
    await player.stop();
    await super.stop();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode mode) async {
    final enabled = mode == AudioServiceShuffleMode.all;
    if (enabled) await player.shuffle();
    await player.setShuffleModeEnabled(enabled);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode mode) async {
    await player.setLoopMode(const {
      AudioServiceRepeatMode.none: LoopMode.off,
      AudioServiceRepeatMode.one: LoopMode.one,
      AudioServiceRepeatMode.all: LoopMode.all,
      AudioServiceRepeatMode.group: LoopMode.all,
    }[mode]!);
  }

  PlaybackState _transform(PlaybackEvent event) {
    final playing = player.playing;
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        MediaControl.rewind,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.fastForward,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.skipToQueueItem,
        MediaAction.setShuffleMode,
        MediaAction.setRepeatMode,
      },
      androidCompactActionIndices: const [0, 2, 4],
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[player.processingState]!,
      playing: playing,
      updatePosition: player.position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
      queueIndex: event.currentIndex,
      shuffleMode: player.shuffleModeEnabled
          ? AudioServiceShuffleMode.all
          : AudioServiceShuffleMode.none,
      repeatMode: const {
        LoopMode.off: AudioServiceRepeatMode.none,
        LoopMode.one: AudioServiceRepeatMode.one,
        LoopMode.all: AudioServiceRepeatMode.all,
      }[player.loopMode]!,
    );
  }
}
