import 'dart:io';

import 'package:flutter/foundation.dart';

import 'database.dart';
import 'innertube_extractor.dart';
import 'models.dart';
import 'youtube_service.dart';

/// État de la bibliothèque + logique de téléchargement (ChangeNotifier).
class LibraryModel extends ChangeNotifier {
  final AppDatabase _db;
  final YoutubeService _yt;

  LibraryModel(this._db, this._yt) {
    refresh();
  }

  List<Track> tracks = [];
  int totalBytes = 0;
  final Set<String> _downloading = {};
  final Map<String, double?> _progress = {};
  String? message;

  bool isDownloading(String videoId) => _downloading.contains(videoId);
  double? progressOf(String videoId) => _progress[videoId];

  Future<void> refresh() async {
    tracks = await _db.allTracks();
    totalBytes = await _db.totalBytes();
    notifyListeners();
  }

  Future<void> download(String videoId) async {
    if (_downloading.contains(videoId)) return;
    if (await _db.existsByYoutubeId(videoId)) {
      message = 'Déjà dans la bibliothèque';
      notifyListeners();
      return;
    }
    _downloading.add(videoId);
    _progress[videoId] = null;
    notifyListeners();
    try {
      final track = await _yt.downloadAudio(
        videoId,
        onProgress: (p) {
          _progress[videoId] = p;
          notifyListeners();
        },
      );
      await _db.insertTrack(track);
      message = '« ${track.title} » ajouté';
      await refresh();
    } catch (e) {
      message = 'Échec du téléchargement : ${describeDownloadError(e)}';
    } finally {
      _downloading.remove(videoId);
      _progress.remove(videoId);
      notifyListeners();
    }
  }

  /// Vrai si le morceau [trackId] est en favori.
  bool isFavorite(int trackId) =>
      tracks.any((t) => t.id == trackId && t.favorite);

  Future<void> toggleFavorite(int trackId) async {
    final i = tracks.indexWhere((t) => t.id == trackId);
    if (i < 0) return;
    final updated = tracks[i].copyWith(favorite: !tracks[i].favorite);
    tracks = List.of(tracks)..[i] = updated;
    notifyListeners();
    await _db.setFavorite(trackId, updated.favorite);
  }

  /// Morceaux filtrés / triés pour l'affichage.
  List<Track> view({
    String query = '',
    bool favoritesOnly = false,
    TrackSort sort = TrackSort.recent,
  }) {
    final q = query.trim().toLowerCase();
    final out = tracks.where((t) {
      if (favoritesOnly && !t.favorite) return false;
      if (q.isEmpty) return true;
      return t.title.toLowerCase().contains(q) ||
          (t.artist?.toLowerCase().contains(q) ?? false);
    }).toList();
    switch (sort) {
      case TrackSort.recent:
        break; // déjà trié par date d'ajout décroissante
      case TrackSort.title:
        out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      case TrackSort.artist:
        out.sort((a, b) => (a.artist ?? '')
            .toLowerCase()
            .compareTo((b.artist ?? '').toLowerCase()));
      case TrackSort.duration:
        out.sort((a, b) => a.durationSec.compareTo(b.durationSec));
    }
    return out;
  }

  Future<void> delete(Track t) async {
    try {
      final f = File(t.filePath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    await _db.deleteTrack(t.id);
    await refresh();
  }

  void consumeMessage() {
    message = null;
  }
}

/// Tri de la bibliothèque.
enum TrackSort {
  recent('Ajout récent'),
  title('Titre'),
  artist('Artiste'),
  duration('Durée');

  const TrackSort(this.label);
  final String label;
}
