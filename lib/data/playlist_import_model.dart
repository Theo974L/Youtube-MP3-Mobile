import 'package:flutter/foundation.dart';

import 'database.dart';
import 'innertube_extractor.dart';
import 'models.dart';
import 'youtube_service.dart';

/// Import d'une playlist YouTube : télécharge chaque morceau puis crée la
/// playlist locale correspondante (ChangeNotifier pour suivre la progression).
///
/// Les morceaux déjà présents en bibliothèque ne sont pas retéléchargés, ils
/// sont simplement ajoutés à la playlist. Un morceau qui échoue n'interrompt
/// pas l'import : il est compté et on passe au suivant.
class PlaylistImportModel extends ChangeNotifier {
  final AppDatabase _db;
  final YoutubeService _yt;

  PlaylistImportModel(this._db, this._yt);

  bool importing = false;
  bool _cancelRequested = false;

  /// Nombre de morceaux traités / total à traiter.
  int done = 0;
  int total = 0;

  /// Morceaux réutilisés (déjà en bibliothèque) et morceaux en échec.
  int reused = 0;
  int failed = 0;

  /// Titre du morceau en cours de téléchargement, et sa progression (0..1).
  String? currentTitle;
  double? currentProgress;

  String? message;

  bool get cancelRequested => _cancelRequested;

  void cancel() {
    if (!importing) return;
    _cancelRequested = true;
    notifyListeners();
  }

  /// Télécharge [videos] et les regroupe dans une nouvelle playlist [name].
  /// Retourne l'id de la playlist créée, ou null si rien n'a pu être importé.
  Future<int?> import({
    required String name,
    required List<SearchResult> videos,
  }) async {
    if (importing || videos.isEmpty) return null;

    importing = true;
    _cancelRequested = false;
    done = 0;
    reused = 0;
    failed = 0;
    total = videos.length;
    currentTitle = null;
    currentProgress = null;
    notifyListeners();

    int? playlistId;
    String? lastError;
    try {
      playlistId = await _db.createPlaylist(name);

      for (final video in videos) {
        if (_cancelRequested) break;

        currentTitle = video.title;
        currentProgress = null;
        notifyListeners();

        try {
          // Déjà en bibliothèque : on réutilise le fichier existant.
          var track = await _db.trackByYoutubeId(video.videoId);
          int trackId;
          if (track != null) {
            trackId = track.id;
            reused++;
          } else {
            track = await _yt.downloadAudio(
              video.videoId,
              onProgress: (p) {
                // Le téléchargement émet un événement tous les ~8 Ko : on ne
                // rafraîchit l'écran que par pas de 1 %, sinon l'interface
                // passe son temps à se redessiner.
                if (p != null &&
                    currentProgress != null &&
                    (p - currentProgress!).abs() < 0.01) {
                  return;
                }
                currentProgress = p;
                notifyListeners();
              },
            );
            trackId = await _db.insertTrack(track);
          }
          await _db.addTrackToPlaylist(playlistId, trackId);
        } catch (e) {
          failed++;
          lastError = describeDownloadError(e);
          // YouTube nous prend pour un bot : continuer aggraverait le blocage.
          if (e is ExtractionException && e.blocked) _cancelRequested = true;
        } finally {
          done++;
          notifyListeners();
        }
      }

      final imported = done - failed;
      if (imported == 0) {
        // Rien n'a pu être récupéré : inutile de laisser une playlist vide.
        await _db.deletePlaylist(playlistId);
        playlistId = null;
        message = _cancelRequested
            ? 'Import annulé'
            : 'Aucun morceau n’a pu être téléchargé'
                '${lastError != null ? " ($lastError)" : ""}';
      } else if (_cancelRequested) {
        message = 'Import interrompu — $imported morceau(x) ajouté(s)';
      } else {
        message = '« $name » importée : $imported morceau(x)'
            '${failed > 0 ? ", $failed échec(s)" : ""}';
      }
    } catch (_) {
      message = 'Échec de l’import de la playlist';
      if (playlistId != null) {
        await _db.deletePlaylist(playlistId);
        playlistId = null;
      }
    } finally {
      importing = false;
      currentTitle = null;
      currentProgress = null;
      notifyListeners();
    }

    return playlistId;
  }

  void consumeMessage() {
    message = null;
  }
}
