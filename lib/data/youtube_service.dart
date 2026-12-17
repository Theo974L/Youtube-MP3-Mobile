import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
// On masque SearchResult/Playlist/Video de la lib pour éviter la collision avec nos modèles.
import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    hide SearchResult, Playlist, Video;

import 'innertube_extractor.dart';
import 'models.dart';

/// Extraction + recherche + téléchargement via youtube_explode_dart (Android + iOS).
class YoutubeService {
  final YoutubeExplode _yt = YoutubeExplode();

  void dispose() {
    _yt.close();
    _innertube.close();
  }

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

  /// Extracteur principal (clients VISIONOS / ANDROID_VR, voir
  /// [InnertubeExtractor] pour le pourquoi).
  final InnertubeExtractor _innertube = InnertubeExtractor();

  /// Extrait l'id (11 caractères) d'un lien YouTube / YouTube Music, ou null.
  static String? videoIdOf(String source) {
    try {
      return VideoId(source.trim()).value;
    } catch (_) {
      return null;
    }
  }

  /// Télécharge la piste audio (m4a AAC de préférence) dans le stockage privé
  /// de l'app. [onProgress] : 0.0 -> 1.0 (null si taille inconnue).
  Future<Track> downloadAudio(
    String videoIdOrUrl, {
    void Function(double? progress)? onProgress,
  }) async {
    final videoId = videoIdOf(videoIdOrUrl);
    if (videoId == null) {
      throw const ExtractionException('Lien YouTube invalide');
    }
    final dir = await getApplicationDocumentsDirectory();
    final musicDir = Directory(p.join(dir.path, 'music'))
      ..createSync(recursive: true);
    File target(String ext) => File(p.join(musicDir.path, '$videoId.$ext'));

    final failures = <Object>[];

    // 1) Méthode principale : clients InnerTube sans PO token, par morceaux.
    for (final client in InnertubeExtractor.clients) {
      try {
        final info = await _innertube.player(videoId, client);
        final stream = info.bestAudio;
        if (stream == null) {
          failures.add(ExtractionException('${client.label} : aucun flux audio'));
          continue;
        }
        final file = await _innertube.download(
            stream, target(stream.extension),
            onProgress: onProgress);
        return Track(
          youtubeId: videoId,
          title: info.title,
          artist: info.author,
          durationSec: info.durationSec,
          filePath: file.path,
          fileSizeBytes: file.lengthSync(),
          thumbnailUrl: _thumbnailUrl(videoId),
        );
      } on ExtractionException catch (e) {
        failures.add(e);
        if (e.blocked) break; // Insister aggraverait le blocage.
      } catch (e) {
        failures.add(e);
      }
    }

    // 2) Secours : youtube_explode_dart (autres clients), même téléchargement
    //    par morceaux.
    try {
      final video = await _yt.videos.get(videoId);
      final file = await _downloadWithExplode<AudioOnlyStreamInfo>(
        video.id,
        select: (m) => m.audioOnly.toList()
          ..sort((a, b) {
            // AAC d'abord (lisible partout), puis meilleur débit.
            final ca = a.container == StreamContainer.mp4 ? 1 : 0;
            final cb = b.container == StreamContainer.mp4 ? 1 : 0;
            if (ca != cb) return cb - ca;
            return b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond);
          }),
        target: (s) => target(s.container == StreamContainer.mp4
            ? 'm4a'
            : s.container.name),
        onProgress: onProgress,
      );
      return Track(
        youtubeId: videoId,
        title: video.title,
        artist: video.author,
        durationSec: video.duration?.inSeconds ?? 0,
        filePath: file.path,
        fileSizeBytes: file.lengthSync(),
        thumbnailUrl: _thumbnailUrl(videoId),
      );
    } catch (e) {
      failures.add(e);
    }

    throw ExtractionException(_summarize(failures),
        blocked: failures.any((f) => f is ExtractionException && f.blocked));
  }

  /// Télécharge la vidéo complète (flux "muxed" MP4 : vidéo+audio déjà
  /// assemblés par YouTube, 360p, lisible directement). La miniature est mise
  /// en cache pour un visionnage 100 % hors-ligne.
  Future<Video> downloadVideo(
    String videoIdOrUrl, {
    void Function(double? progress)? onProgress,
  }) async {
    final videoId = videoIdOf(videoIdOrUrl);
    if (videoId == null) {
      throw const ExtractionException('Lien YouTube invalide');
    }
    final dir = await getApplicationDocumentsDirectory();
    final videosDir = Directory(p.join(dir.path, 'videos'))
      ..createSync(recursive: true);
    File target(String ext) => File(p.join(videosDir.path, '$videoId.$ext'));

    final failures = <Object>[];
    String title = videoId;
    String? author;
    int durationSec = 0;
    File? file;

    for (final client in InnertubeExtractor.clients) {
      try {
        final info = await _innertube.player(videoId, client);
        title = info.title;
        author = info.author;
        durationSec = info.durationSec;
        final stream = info.bestMuxed;
        if (stream == null) {
          failures.add(ExtractionException('${client.label} : aucun flux MP4'));
          continue;
        }
        file = await _innertube.download(stream, target('mp4'),
            onProgress: onProgress);
        break;
      } on ExtractionException catch (e) {
        failures.add(e);
        if (e.blocked) break;
      } catch (e) {
        failures.add(e);
      }
    }

    if (file == null) {
      try {
        final video = await _yt.videos.get(videoId);
        title = video.title;
        author = video.author;
        durationSec = video.duration?.inSeconds ?? 0;
        file = await _downloadWithExplode<MuxedStreamInfo>(
          video.id,
          select: (m) => m.muxed
              .where((s) => s.container == StreamContainer.mp4)
              .toList()
            ..sort((a, b) =>
                b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond)),
          target: (_) => target('mp4'),
          onProgress: onProgress,
        );
      } catch (e) {
        failures.add(e);
        throw ExtractionException(_summarize(failures),
            blocked:
                failures.any((f) => f is ExtractionException && f.blocked));
      }
    }

    final thumbnailPath =
        await _cacheThumbnail(videoId, _thumbnailUrl(videoId));

    return Video(
      youtubeId: videoId,
      title: title,
      author: author,
      durationSec: durationSec,
      filePath: file.path,
      fileSizeBytes: file.lengthSync(),
      thumbnailPath: thumbnailPath,
    );
  }

  /// Miniature 480x360 : toujours présente (contrairement à maxresdefault).
  static String _thumbnailUrl(String videoId) =>
      'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

  /// Clients youtube_explode_dart utilisés en secours.
  static final _explodeClients = <List<YoutubeApiClient>>[
    [YoutubeApiClient.tv],
    [YoutubeApiClient.ios],
  ];

  /// Secours : obtient les liens via youtube_explode_dart, puis télécharge
  /// avec notre téléchargeur par morceaux (le GET d'un bloc est refusé).
  Future<File> _downloadWithExplode<T extends StreamInfo>(
    VideoId videoId, {
    required List<T> Function(StreamManifest manifest) select,
    required File Function(T stream) target,
    void Function(double? progress)? onProgress,
  }) async {
    Object? lastError;
    for (final clients in _explodeClients) {
      try {
        final manifest = await _yt.videos.streamsClient
            .getManifest(videoId, ytClients: clients);
        final streams = select(manifest);
        if (streams.isEmpty) continue;
        final s = streams.first;
        return await _innertube.download(
          MediaStream(
            itag: s.tag,
            url: s.url.toString(),
            mimeType: s.codec.mimeType,
            bitrate: s.bitrate.bitsPerSecond,
            contentLength: s.size.totalBytes,
            userAgent: _explodeUserAgent(clients.first),
          ),
          target(s),
          onProgress: onProgress,
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? const ExtractionException('Aucun flux de secours');
  }

  static String _explodeUserAgent(YoutubeApiClient client) {
    final ua = (client.payload['context']?['client']?['userAgent']) as String?;
    return ua ?? _browserUserAgent;
  }

  /// Message lisible à partir de la liste des échecs (le premier est en
  /// général le plus parlant : c'est la méthode principale).
  static String _summarize(List<Object> failures) {
    if (failures.isEmpty) return 'Téléchargement impossible';
    if (failures.any((f) => f is ExtractionException && f.blocked)) {
      return describeDownloadError(
          failures.firstWhere((f) => f is ExtractionException && f.blocked));
    }
    return describeDownloadError(failures.first);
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
