import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database.dart';
import 'models.dart';

/// Résultat d'un import : combien de morceaux ont été ajoutés / ignorés
/// (déjà présents dans la bibliothèque).
class ImportResult {
  final int added;
  final int skipped;
  const ImportResult({required this.added, required this.skipped});
}

/// Sauvegarde/restauration de la bibliothèque musicale (morceaux audio
/// uniquement) sous forme d'une archive .zip auto-suffisante :
/// fichiers audio + métadonnées, pour transférer la bibliothèque sans
/// avoir à retélécharger quoi que ce soit.
///
/// Tout est écrit/lu sur disque au fil de l'eau (InputFileStream /
/// ZipFileEncoder) plutôt que chargé en mémoire d'un bloc : une bibliothèque
/// de plusieurs centaines de Mo ferait sinon planter l'app (dépassement de
/// la limite de transaction Android / OutOfMemory).
class BackupService {
  final AppDatabase _db;
  BackupService(this._db);

  /// Construit l'archive et laisse l'utilisateur choisir où l'enregistrer.
  /// Retourne le chemin choisi, ou null si l'utilisateur a annulé.
  Future<String?> exportLibrary() async {
    final tracks = await _db.allTracks();

    final tmpDir = await getTemporaryDirectory();
    final zipFile = File(p.join(tmpDir.path,
        'yt_offline_backup_${DateTime.now().millisecondsSinceEpoch}.zip'));

    final encoder = ZipFileEncoder();
    encoder.create(zipFile.path);
    try {
      final manifest = {
        'version': 1,
        'tracks': [
          for (final t in tracks)
            {
              'youtubeId': t.youtubeId,
              'title': t.title,
              'artist': t.artist,
              'durationSec': t.durationSec,
              'thumbnailUrl': t.thumbnailUrl,
              'file': 'music/${p.basename(t.filePath)}',
            },
        ],
      };
      encoder.addArchiveFile(ArchiveFile.string(
        'manifest.json',
        const JsonEncoder.withIndent('  ').convert(manifest),
      ));

      for (final t in tracks) {
        final file = File(t.filePath);
        if (!file.existsSync()) continue;
        await encoder.addFile(file, 'music/${p.basename(t.filePath)}');
      }
    } finally {
      await encoder.close();
    }

    final fileName =
        'yt_offline_backup_${DateTime.now().toIso8601String().split('T').first}.zip';
    try {
      return await FilePicker.platform.saveFile(
        dialogTitle: 'Exporter la bibliothèque',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        bytes: await zipFile.readAsBytes(),
      );
    } finally {
      if (zipFile.existsSync()) await zipFile.delete();
    }
  }

  /// Laisse l'utilisateur choisir un .zip exporté précédemment et réimporte
  /// les morceaux qu'il contient (les doublons, par youtubeId, sont ignorés).
  /// Retourne null si l'utilisateur a annulé.
  Future<ImportResult?> importLibrary() async {
    // Pas de `withData: true` : pour un gros fichier, faire transiter tous
    // les octets par le canal de la plateforme (Android) plante l'app.
    // On ne récupère que le chemin, puis on lit le fichier au fil de l'eau.
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Importer une bibliothèque',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = picked?.files.single.path;
    if (path == null) return null;

    // Le flux doit rester OUVERT tant qu'on lit les entrées : le décodeur ne
    // charge pas l'archive en mémoire, chaque fichier est décompressé à la
    // demande depuis ce flux. Le fermer trop tôt fait échouer toutes les
    // lectures suivantes ("Filter error, bad data").
    final input = InputFileStream(path);
    try {
      final archive = ZipDecoder().decodeBuffer(input);

      final manifestFile = archive.findFile('manifest.json');
      if (manifestFile == null) {
        throw const FormatException('Archive invalide : manifest.json manquant');
      }
      final manifest =
          jsonDecode(utf8.decode(manifestFile.content as List<int>))
              as Map<String, Object?>;
      final entries = (manifest['tracks'] as List).cast<Map<String, Object?>>();

      final dir = await getApplicationDocumentsDirectory();
      final musicDir = Directory(p.join(dir.path, 'music'))
        ..createSync(recursive: true);

      var added = 0;
      var skipped = 0;
      for (final entry in entries) {
        final youtubeId = entry['youtubeId'] as String;
        if (await _db.existsByYoutubeId(youtubeId)) {
          skipped++;
          continue;
        }
        final relPath = entry['file'] as String;
        final zipEntry = archive.findFile(relPath);
        if (zipEntry == null) {
          skipped++;
          continue;
        }
        final outFile = File(p.join(musicDir.path, p.basename(relPath)));
        await outFile.writeAsBytes(zipEntry.content as List<int>);
        // Libère la mémoire décompressée avant de passer au morceau suivant.
        zipEntry.clear();

        await _db.insertTrack(Track(
          youtubeId: youtubeId,
          title: entry['title'] as String,
          artist: entry['artist'] as String?,
          durationSec: entry['durationSec'] as int,
          filePath: outFile.path,
          fileSizeBytes: outFile.lengthSync(),
          thumbnailUrl: entry['thumbnailUrl'] as String?,
        ));
        added++;
      }

      return ImportResult(added: added, skipped: skipped);
    } finally {
      await input.close();
    }
  }
}
