import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models.dart';
import 'audio_handler.dart';

/// Façade UI par-dessus l'AudioPlayerHandler (audio_service).
/// Garde exactement la même API qu'avant -> aucun écran à modifier.
class PlayerService extends ChangeNotifier {
  final AudioPlayerHandler handler;

  PlayerService(this.handler) {
    _p.playerStateStream.listen((_) => notifyListeners());
    _p.currentIndexStream.listen((_) => notifyListeners());
    _p.sequenceStateStream.listen((_) => notifyListeners());
  }

  AudioPlayer get _p => handler.player;

  Stream<Duration> get positionStream => _p.positionStream;

  bool get hasMedia => handler.currentTrack != null;
  Track? get current => handler.currentTrack;
  bool get isPlaying => _p.playing;
  Duration get duration => _p.duration ?? Duration.zero;
  bool get shuffle => _p.shuffleModeEnabled;
  LoopMode get loopMode => _p.loopMode;

  /// Position courante (lecture directe, sans passer par le flux) : utilisée
  /// par la synchronisation des Rooms qui interroge à intervalle régulier.
  Duration get position => _p.position;

  /// Vitesse de lecture. Les Rooms l'ajustent très légèrement (±2 %) pour
  /// rattraper un décalage sans provoquer de saut audible.
  double get speed => _p.speed;
  Future<void> setSpeed(double value) => _p.setSpeed(value);

  /// Vrai quand le morceau est arrivé à son terme : c'est ce qui déclenche
  /// l'enchaînement automatique de la file d'attente dans une Room.
  bool get isCompleted => _p.processingState == ProcessingState.completed;

  Future<void> playQueue(List<Track> tracks, int index) =>
      handler.playTracks(tracks, index);

  Future<void> play() => handler.play();
  Future<void> pause() => handler.pause();

  void toggle() => _p.playing ? handler.pause() : handler.play();
  void next() => handler.skipToNext();
  void previous() => handler.skipToPrevious();
  void seek(Duration position) => handler.seek(position);
  void toggleShuffle() => _p.setShuffleModeEnabled(!_p.shuffleModeEnabled);

  void cycleLoop() {
    const modes = [LoopMode.off, LoopMode.all, LoopMode.one];
    final next = modes[(modes.indexOf(_p.loopMode) + 1) % modes.length];
    _p.setLoopMode(next);
  }

  // Le player appartient au handler (durée de vie de l'app) : on ne le dispose pas ici.
}
