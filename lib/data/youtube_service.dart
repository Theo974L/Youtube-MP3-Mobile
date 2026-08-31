import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
// On masque SearchResult/Playlist/Video de la lib pour éviter la collision avec nos modèles.
import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    hide SearchResult, Playlist, Video;

import 'models.dart';

/// Extraction + recherche + téléchargement via youtube_explode_dart (Android + iOS).
class YoutubeService {
  final YoutubeExplode _yt = YoutubeExplode();

  void dispose() => _yt.close();

  /// Résout un lien (ou id) en un seul résultat.
  Future<SearchResult> resolve(String urlOrId) async {
    final v = await _yt.videos.get(urlOrId);
    return SearchResult(
      videoId: v.id.value,
      title: v.title,
      author: v.author,
      durationSec: v.duration?.inSeconds ?? 0,
      thumbnailUrl: v.thumbnails.highResUrl,
    );
  }

  Future<List<SearchResult>> search(String query) async {
    final results = await _yt.search.search(query);
    return results.map((v) {
      return SearchResult(
        videoId: v.id.value,
        title: v.title,
        author: v.author,
        durationSec: v.duration?.inSeconds ?? 0,
        thumbnailUrl: v.thumbnails.highResUrl,
      );
    }).toList();
  }

  /// Recherche des playlists YouTube correspondant à [query].
  Future<List<YoutubePlaylist>> searchPlaylists(String query) async {
    final results =
        await _yt.search.searchContent(query, filter: TypeFilters.playlist);
    return results.whereType<SearchPlaylist>().map((p) {
      return YoutubePlaylist(
        id: p.id.value,
        title: p.title,
        videoCount: p.videoCount,
        thumbnailUrl: p.thumbnails.isNotEmpty ? p.thumbnails.first.url.toString() : null,
      );
    }).toList();
  }

  /// Résout un lien (ou id) de playlist en métadonnées.
  Future<YoutubePlaylist> resolvePlaylist(String urlOrId) async {
    final id = PlaylistId(urlOrId);
    final pl = await _yt.playlists.get(id);
    return YoutubePlaylist(
      id: id.value,
      title: pl.title,
      author: pl.author.isEmpty ? null : pl.author,
      videoCount: pl.videoCount ?? 0,
      thumbnailUrl: pl.thumbnails.highResUrl,
    );
  }

  /// Vrai si [query] ressemble à un lien de playlist YouTube.
  static bool looksLikePlaylistUrl(String query) =>
      query.contains('list=') || RegExp(r'^(PL|OLAK|RD|UU|FL)[\w-]{10,}$').hasMatch(query);

  /// Énumère les vidéos d'une playlist.
  ///
  /// La méthode `playlists.getVideos()` de youtube_explode_dart ne renvoie plus
  /// rien : YouTube a migré ses pages playlist de l'ancien format
  /// `playlistVideoRenderer` vers `lockupViewModel`, que la librairie ne sait
  /// pas lire. On analyse donc la page nous-mêmes, en suivant les pages
  /// suivantes ("continuations") pour les playlists de plus de 100 titres.
  Future<List<SearchResult>> playlistVideos(
    String playlistId, {
    int maxVideos = 500,
  }) async {
    final response = await http.get(
      Uri.parse('https://www.youtube.com/playlist?list=$playlistId&hl=en'),
      headers: const {
        'user-agent': _browserUserAgent,
        'cookie': 'CONSENT=YES+cb',
        'accept-language': 'en-US,en;q=0.9',
      },
    );
    if (response.statusCode != 200) {
      throw HttpException('Playlist inaccessible (HTTP ${response.statusCode})');
    }

    final html = response.body;
    final initialData = _extractInitialData(html);
    if (initialData == null) {
      throw const FormatException('Playlist illisible : données introuvables');
    }

    final videos = <SearchResult>[];
    final seen = <String>{};
    _collectVideos(initialData, videos, seen, maxVideos);

    // Pages suivantes : YouTube n'en renvoie que 100 à la fois.
    final apiKey = RegExp(r'"INNERTUBE_API_KEY":"([^"]+)"').firstMatch(html)?.group(1);
    var token = _extractContinuationToken(initialData);
    var guard = 0;
    while (apiKey != null &&
        token != null &&
        videos.length < maxVideos &&
        guard++ < 20) {
      final next = await _fetchContinuation(apiKey, token);
      if (next == null) break;
      final before = videos.length;
      _collectVideos(next, videos, seen, maxVideos);
      if (videos.length == before) break; // plus rien de neuf : on s'arrête
      token = _extractContinuationToken(next);
    }

    return videos;
  }

  static const _browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  /// Récupère la page suivante via l'API interne de YouTube.
  Future<Map<String, dynamic>?> _fetchContinuation(
      String apiKey, String token) async {
    try {
      final resp = await http.post(
        Uri.parse('https://www.youtube.com/youtubei/v1/browse?key=$apiKey'),
        headers: const {
          'content-type': 'application/json',
          'user-agent': _browserUserAgent,
        },
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB',
              'clientVersion': '2.20240401.00.00',
              'hl': 'en',
            }
          },
          'continuation': token,
        }),
      );
      if (resp.statusCode != 200) return null;
      return jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Extrait le bloc JSON `ytInitialData` de la page HTML.
  static Map<String, dynamic>? _extractInitialData(String html) {
    for (final marker in const [
      'var ytInitialData = ',
      'window["ytInitialData"] = ',
    ]) {
      final start = html.indexOf(marker);
      if (start < 0) continue;
      final from = start + marker.length;
      var depth = 0;
      for (var i = from; i < html.length; i++) {
        final c = html[i];
        if (c == '{') depth++;
        if (c == '}') {
          depth--;
          if (depth == 0) {
            try {
              return jsonDecode(html.substring(from, i + 1))
                  as Map<String, dynamic>;
            } catch (_) {
              return null;
            }
          }
        }
      }
    }
    return null;
  }

  /// Parcourt l'arbre JSON et convertit chaque `lockupViewModel` vidéo.
  static void _collectVideos(
    dynamic node,
    List<SearchResult> out,
    Set<String> seen,
    int maxVideos, {
    int depth = 0,
  }) {
    if (depth > 40 || out.length >= maxVideos) return;
    if (node is Map) {
      final lockup = node['lockupViewModel'];
      if (lockup is Map && lockup['contentType'] == 'LOCKUP_CONTENT_TYPE_VIDEO') {
        final parsed = _parseLockup(lockup);
        if (parsed != null && seen.add(parsed.videoId)) out.add(parsed);
      }
      for (final v in node.values) {
        _collectVideos(v, out, seen, maxVideos, depth: depth + 1);
      }
    } else if (node is List) {
      for (final v in node) {
        _collectVideos(v, out, seen, maxVideos, depth: depth + 1);
      }
    }
  }

  /// Lit `map[key]` en tant que Map, ou null si absent/d'un autre type.
  static Map? _asMap(dynamic node, String key) {
    if (node is! Map) return null;
    final value = node[key];
    return value is Map ? value : null;
  }

  static SearchResult? _parseLockup(Map lockup) {
    final videoId = lockup['contentId'] as String?;
    if (videoId == null || videoId.isEmpty) return null;

    final lockupMeta = _asMap(lockup['metadata'], 'lockupMetadataViewModel');
    final titleNode = _asMap(lockupMeta, 'title');
    final title = titleNode?['content'] as String?;
    if (title == null || title.isEmpty) return null;

    // L'auteur est la 1re ligne de métadonnées (la 2e est vues/date).
    String? author;
    final contentMeta =
        _asMap(_asMap(lockupMeta, 'metadata'), 'contentMetadataViewModel');
    final rows = contentMeta?['metadataRows'];
    if (rows is List && rows.isNotEmpty) {
      final firstRow = rows.first;
      final parts = firstRow is Map ? firstRow['metadataParts'] : null;
      if (parts is List && parts.isNotEmpty) {
        author = _asMap(parts.first, 'text')?['content'] as String?;
      }
    }

    return SearchResult(
      videoId: videoId,
      title: title,
      author: author,
      durationSec: _parseDuration(_findBadgeText(lockup)),
      thumbnailUrl: 'https://img.youtube.com/vi/$videoId/hqdefault.jpg',
    );
  }

  /// Récupère le texte du badge de la miniature, qui porte la durée ("9:08").
  static String? _findBadgeText(dynamic node, {int depth = 0}) {
    if (depth > 12) return null;
    if (node is Map) {
      final badge = node['thumbnailBadgeViewModel'];
      if (badge is Map) {
        final text = badge['text'];
        if (text is String && RegExp(r'^\d+(:\d{2})+$').hasMatch(text)) return text;
      }
      for (final v in node.values) {
        final found = _findBadgeText(v, depth: depth + 1);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = _findBadgeText(v, depth: depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  /// "9:08" ou "1:02:03" -> secondes.
  static int _parseDuration(String? text) {
    if (text == null) return 0;
    final parts = text.split(':').map(int.tryParse).toList();
    if (parts.any((p) => p == null)) return 0;
    var seconds = 0;
    for (final p in parts) {
      seconds = seconds * 60 + p!;
    }
    return seconds;
  }

  /// Premier jeton de continuation non vide trouvé dans l'arbre.
  static String? _extractContinuationToken(dynamic node, {int depth = 0}) {
    if (depth > 40) return null;
    if (node is Map) {
      final cmd = node['continuationCommand'];
      if (cmd is Map) {
        final token = cmd['token'];
        if (token is String && token.isNotEmpty) return token;
      }
      for (final v in node.values) {
        final found = _extractContinuationToken(v, depth: depth + 1);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = _extractContinuationToken(v, depth: depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  /// Télécharge la piste audio (m4a/webm) dans le stockage privé de l'app.
  /// [onProgress] : 0.0 -> 1.0 (null si taille inconnue).
  Future<Track> downloadAudio(
    String videoIdOrUrl, {
    void Function(double? progress)? onProgress,
  }) async {
    final video = await _yt.videos.get(videoIdOrUrl);

    final dir = await getApplicationDocumentsDirectory();
    final musicDir = Directory(p.join(dir.path, 'music'))
      ..createSync(recursive: true);

    late File file;
    try {
      // Cas normal : un flux audio seul, léger (quelques Mo).
      await _downloadFirstWorking<AudioOnlyStreamInfo>(
        video.id,
        selectStreams: (manifest) => manifest.audioOnly.toList()
          ..sort((a, b) =>
              b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond)),
        download: (stream) async {
          final ext =
              stream.container.name == 'mp4' ? 'm4a' : stream.container.name;
          file = File(p.join(musicDir.path, '${video.id.value}.$ext'));
          await _downloadToFile(
              stream.url, file, stream.size.totalBytes, onProgress);
        },
      );
    } catch (_) {
      // Repli : sur certaines vidéos, YouTube refuse systématiquement (403)
      // tous les flux audio seuls, quel que soit le client, alors que le flux
      // "muxed" reste accessible. On récupère donc ce dernier : le fichier est
      // plus lourd (il embarque la vidéo 360p) mais le lecteur n'en joue que
      // la piste audio, donc l'écoute est identique.
      await _downloadFirstWorking<MuxedStreamInfo>(
        video.id,
        selectStreams: (manifest) => manifest.muxed.toList()
          ..sort((a, b) =>
              b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond)),
        download: (stream) async {
          file = File(
              p.join(musicDir.path, '${video.id.value}.${stream.container.name}'));
          await _downloadToFile(
              stream.url, file, stream.size.totalBytes, onProgress);
        },
      );
    }

    return Track(
      youtubeId: video.id.value,
      title: video.title,
      artist: video.author,
      durationSec: video.duration?.inSeconds ?? 0,
      filePath: file.path,
      fileSizeBytes: file.lengthSync(),
      thumbnailUrl: video.thumbnails.highResUrl,
    );
  }

  /// Télécharge la vidéo complète (flux "muxed" : vidéo+audio déjà fusionnés
  /// par YouTube, plafonné à 360p mais lisible directement — pas besoin de
  /// ré-encoder ni de fusionner deux flux, donc téléchargement rapide et léger).
  /// La miniature est aussi mise en cache localement pour un visionnage
  /// 100% hors-ligne. [onProgress] : 0.0 -> 1.0 (null si taille inconnue).
  Future<Video> downloadVideo(
    String videoIdOrUrl, {
    void Function(double? progress)? onProgress,
  }) async {
    final video = await _yt.videos.get(videoIdOrUrl);

    final dir = await getApplicationDocumentsDirectory();
    final videosDir = Directory(p.join(dir.path, 'videos'))
      ..createSync(recursive: true);

    late File file;
    await _downloadFirstWorking<MuxedStreamInfo>(
      video.id,
      selectStreams: (manifest) => manifest.muxed.toList()
        ..sort((a, b) =>
            b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond)),
      download: (stream) async {
        file = File(
            p.join(videosDir.path, '${video.id.value}.${stream.container.name}'));
        await _downloadToFile(
            stream.url, file, stream.size.totalBytes, onProgress);
      },
    );

    final thumbnailPath =
        await _cacheThumbnail(video.id.value, video.thumbnails.highResUrl);

    return Video(
      youtubeId: video.id.value,
      title: video.title,
      author: video.author,
      durationSec: video.duration?.inSeconds ?? 0,
      filePath: file.path,
      fileSizeBytes: file.lengthSync(),
      thumbnailPath: thumbnailPath,
    );
  }

  /// Clients essayés successivement : selon la vidéo, YouTube refuse les flux
  /// d'un client mais accepte ceux d'un autre. Plutôt que d'abandonner au
  /// premier refus, on parcourt plusieurs clients — et pour chacun plusieurs
  /// qualités — jusqu'à en trouver un qui se télécharge réellement.
  // `final` et non `const` : YoutubeApiClient.ios n'est pas une constante.
  static final _clientsToTry = <List<YoutubeApiClient>?>[
    [YoutubeApiClient.android],
    [YoutubeApiClient.androidSdkless],
    [YoutubeApiClient.ios],
    null, // client par défaut de la librairie
  ];

  /// Parcourt les clients puis les flux proposés par [selectStreams] et
  /// s'arrête au premier que [download] parvient à récupérer entièrement.
  /// [maxStreamsPerClient] borne le nombre de qualités testées par client,
  /// pour ne pas enchaîner trop de requêtes vouées à l'échec avant de passer
  /// à la solution de repli.
  Future<void> _downloadFirstWorking<T extends StreamInfo>(
    VideoId videoId, {
    required List<T> Function(StreamManifest manifest) selectStreams,
    required Future<void> Function(T stream) download,
    int maxStreamsPerClient = 2,
  }) async {
    Object? lastError;

    for (final clients in _clientsToTry) {
      final StreamManifest manifest;
      try {
        manifest = await _yt.videos.streamsClient
            .getManifest(videoId, ytClients: clients);
      } catch (e) {
        lastError = e; // Ce client ne sait pas lire cette vidéo : au suivant.
        continue;
      }

      final streams = selectStreams(manifest).take(maxStreamsPerClient);
      for (final stream in streams) {
        try {
          await download(stream);
          return;
        } catch (e) {
          lastError = e;
        }
      }
    }

    throw Exception(
      'Aucun flux téléchargeable pour cette vidéo (dernière erreur : $lastError)',
    );
  }

  /// Télécharge un flux vers un fichier local via une requête HTTP directe
  /// (sans passer par `streamsClient.get()` de youtube_explode_dart, dont le
  /// découpage par plages "Range" se bloque parfois juste avant la fin d'un
  /// gros fichier — un GET simple, lui, se termine toujours proprement).
  /// [onProgress] : 0.0 -> 1.0 (null si taille inconnue).
  Future<void> _downloadToFile(
    Uri url,
    File file,
    int expectedTotalBytes,
    void Function(double? progress)? onProgress,
  ) async {
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', url));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Le flux a répondu ${response.statusCode} (URL probablement expirée ou bridée)',
          uri: url,
        );
      }
      final total = response.contentLength ?? expectedTotalBytes;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in response.stream) {
          received += chunk.length;
          sink.add(chunk);
          if (onProgress != null) {
            onProgress(total > 0 ? received / total : null);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      // Un flux vide (ou nettement plus court qu'annoncé) signale un échec
      // silencieux côté serveur : mieux vaut échouer que garder un fichier
      // corrompu (0 Ko) dans la bibliothèque.
      if (received == 0 || (total > 0 && received < total * 0.95)) {
        await file.delete();
        throw HttpException(
          'Téléchargement incomplet : $received/$total octets reçus',
          uri: url,
        );
      }
    } finally {
      client.close();
    }
  }

  /// Télécharge une miniature et la stocke localement ; retourne son chemin
  /// (ou null si l'opération échoue, ce qui n'est pas bloquant).
  Future<String?> _cacheThumbnail(String youtubeId, String url) async {
    try {
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;
      final dir = await getApplicationDocumentsDirectory();
      final thumbDir = Directory(p.join(dir.path, 'thumbnails'))
        ..createSync(recursive: true);
      final file = File(p.join(thumbDir.path, '$youtubeId.jpg'));
      await file.writeAsBytes(response.bodyBytes);
      return file.path;
    } catch (_) {
      return null;
    }
  }
}
