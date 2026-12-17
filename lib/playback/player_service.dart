import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models.dart';
import 'audio_handler.dart';

/// Ce que fait la minuterie de mise en veille.
enum SleepMode { off, timer, endOfTrack }

/// Façade UI par-dessus l'AudioPlayerHandler (audio_service).
class PlayerService extends ChangeNotifier {
  final AudioPlayerHandler handler;

  PlayerService(this.handler) {
    _p.playerStateStream.listen((_) => notifyListeners());
    _p.currentIndexStream.listen((_) => notifyListeners());
    _p.positionDiscontinuityStream.listen(_onDiscontinuity);
    _p.sequenceStateStream.listen((_) => notifyListeners());
    _p.speedStream.listen((_) => notifyListeners());
    _p.volumeStream.listen((_) => notifyListeners());
  }

  AudioPlayer get _p => handler.player;

  Stream<Duration> get positionStream => _p.positionStream;

  bool get hasMedia => handler.currentTrack != null;
  Track? get current => handler.currentTrack;
  bool get isPlaying => _p.playing;
  Duration get duration => _p.duration ?? Duration.zero;
  bool get shuffle => _p.shuffleModeEnabled;
  LoopMode get loopMode => _p.loopMode;
  double get volume => _p.volume;

  /// File de lecture (ordre de la source) et index du morceau en cours.
  List<Track> get queue => handler.tracks;
  int? get currentIndex => _p.currentIndex;

  /// Position courante (lecture directe, sans passer par le flux) : utilisée
  /// par la synchronisation des Rooms qui interroge à intervalle régulier.
  Duration get position => _p.position;

  /// Vitesse de lecture. Les Rooms l'ajustent très légèrement (±2 %) pour
  /// rattraper un décalage sans provoquer de saut audible.
  double get speed => _p.speed;
  Future<void> setSpeed(double value) => _p.setSpeed(value);

  Future<void> setVolume(double value) => _p.setVolume(value.clamp(0.0, 1.0));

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
  void forward() => handler.fastForward();
  void rewind() => handler.rewind();
  void toggleShuffle() => handler.setShuffleModeFromBool(!_p.shuffleModeEnabled);

  void cycleLoop() {
    const modes = [LoopMode.off, LoopMode.all, LoopMode.one];
    final next = modes[(modes.indexOf(_p.loopMode) + 1) % modes.length];
    _p.setLoopMode(next);
  }

  // ---- File d'attente ----
  Future<void> playNext(Track t) async {
    await handler.playNext(t);
    notifyListeners();
  }

  Future<void> addToQueue(Track t) async {
    await handler.addToQueue(t);
    notifyListeners();
  }

  Future<void> removeFromQueue(int index) async {
    await handler.removeFromQueue(index);
    notifyListeners();
  }

  Future<void> moveInQueue(int from, int to) async {
    await handler.moveInQueue(from, to);
    notifyListeners();
  }

  Future<void> jumpTo(int index) => handler.skipToQueueItem(index);

  // ---- Minuterie de mise en veille ----
  SleepMode _sleepMode = SleepMode.off;
  SleepMode get sleepMode => _sleepMode;
  DateTime? _sleepAt;
  Timer? _sleepTimer;

  /// Temps restant avant l'arrêt (mode minuterie), sinon null.
  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (_sleepMode != SleepMode.timer || at == null) return null;
    final left = at.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  void setSleepTimer(Duration duration) {
    cancelSleep(notify: false);
    _sleepMode = SleepMode.timer;
    _sleepAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () {
      handler.pause();
      cancelSleep();
    });
    notifyListeners();
  }

  /// Met en pause à la fin du morceau en cours.
  void sleepAtEndOfTrack() {
    cancelSleep(notify: false);
    _sleepMode = SleepMode.endOfTrack;
    notifyListeners();
  }

  void cancelSleep({bool notify = true}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepMode = SleepMode.off;
    if (notify) notifyListeners();
  }

  void _onDiscontinuity(PositionDiscontinuity d) {
    if (_sleepMode == SleepMode.endOfTrack &&
        d.reason == PositionDiscontinuityReason.autoAdvance) {
      // Le morceau vient de se terminer (enchaînement automatique) : on
      // s'arrête au tout début du suivant.
      handler.pause();
      _p.seek(Duration.zero);
      cancelSleep();
    }
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    super.dispose();
  }

  // Le player appartient au handler (durée de vie de l'app) : on ne le dispose pas ici.
}

extension on AudioPlayerHandler {
  Future<void> setShuffleModeFromBool(bool enabled) async {
    if (enabled) await player.shuffle();
    await player.setShuffleModeEnabled(enabled);
  }
}
