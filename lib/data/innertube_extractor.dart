import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Extraction des flux YouTube « à la yt-dlp », sans dépendre de
/// youtube_explode_dart pour l'étape critique.
///
/// Pourquoi : depuis mi-2026, YouTube exige un « PO token » pour les liens
/// HTTPS des clients ANDROID / IOS (ceux qu'utilise youtube_explode_dart par
/// défaut) et refuse (403) les requêtes qui demandent le fichier d'un bloc
/// (« SABR enforcement »). Résultat : tous les téléchargements échouaient.
///
/// Ce qui marche aujourd'hui (même stratégie que yt-dlp) :
///  1. demander le lecteur avec le client VISIONOS (Apple Vision Pro), qui
///     renvoie des liens directs sans signature à déchiffrer ni PO token ;
///     ANDROID_VR (Quest) en secours ;
///  2. télécharger le flux par morceaux de 10 Mo (`Range`), avec le même
///     User-Agent que le client qui a obtenu le lien.
class InnertubeExtractor {
  InnertubeExtractor({http.Client? client}) : _http = client ?? http.Client();

  final http.Client _http;

  static const _playerUrl =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';

  /// Taille d'un morceau : YouTube bride ou refuse les requêtes plus grosses.
  static const chunkSize = 10 << 20;

  /// Clients essayés dans l'ordre. Peu de clients volontairement : enchaîner
  /// trop de requêtes fait passer pour un bot (blocage temporaire de l'IP).
  static const clients = [InnertubeClient.visionOs, InnertubeClient.androidVr];

  void close() => _http.close();

  /// Demande la réponse `player` de la vidéo à [client].
  Future<PlayerResponse> player(String videoId, InnertubeClient client) async {
    String? visitor;
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await _http
          .post(
            Uri.parse(_playerUrl),
            headers: {
              'content-type': 'application/json',
              'user-agent': client.userAgent,
              'x-youtube-client-name': '${client.id}',
              'x-youtube-client-version': client.version,
              'origin': 'https://www.youtube.com',
              if (visitor != null) 'x-goog-visitor-id': visitor,
            },
            body: jsonEncode({
              'context': {
                'client': {
                  'clientName': client.name,
                  'clientVersion': client.version,
                  'userAgent': client.userAgent,
                  'hl': 'en',
                  'gl': 'US',
                  'timeZone': 'UTC',
                  'utcOffsetMinutes': 0,
                  if (visitor != null) 'visitorData': visitor,
                  ...client.extra,
                },
              },
              'videoId': videoId,
              'contentCheckOk': true,
              'racyCheckOk': true,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw ExtractionException('${client.label} : réponse ${res.statusCode}');
      }
      final data =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final status = (data['playabilityStatus'] as Map?) ?? const {};
      if (status['status'] == 'OK') {
        return PlayerResponse.parse(data, client);
      }
      // « Sign in to confirm you're not a bot » : souvent levé en rejouant
      // la requête avec le visitorData que YouTube vient de nous attribuer.
      final next = (data['responseContext'] as Map?)?['visitorData'];
      if (attempt == 0 && next is String && next.isNotEmpty) {
        visitor = next;
        continue;
      }
      throw ExtractionException(
          '${client.label} : ${status['status']} ${status['reason'] ?? ''}'
              .trim(),
          blocked: status['status'] == 'LOGIN_REQUIRED');
    }
    throw ExtractionException('${client.label} : aucune réponse');
  }

  /// Télécharge [stream] dans [target] (via un fichier `.part` renommé à la
  /// fin : jamais de fichier tronqué dans la bibliothèque).
  Future<File> download(
    MediaStream stream,
    File target, {
    void Function(double? progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final uri = Uri.parse(stream.url);
    // Sécurité : on ne suit que des liens HTTPS vers les serveurs vidéo de
    // Google, jamais une URL arbitraire injectée dans la réponse.
    if (uri.scheme != 'https' || !uri.host.endsWith('.googlevideo.com')) {
      throw ExtractionException('Lien de flux inattendu (${uri.host})');
    }

    final part = File('${target.path}.part');
    if (part.existsSync()) part.deleteSync();
    final sink = part.openWrite();
    try {
      final total = stream.contentLength;
      if (total == null || total <= 0) {
        // Taille inconnue (rare) : un seul GET borné par `range=0-`.
        await _fetch(uri, stream.userAgent, null, sink, (n) {
          onProgress?.call(null);
        });
      } else {
        var start = 0;
        var useQueryRange = false;
        while (start < total) {
          if (isCancelled?.call() ?? false) {
            throw const ExtractionException('Téléchargement annulé');
          }
          final end = (start + chunkSize < total ? start + chunkSize : total) - 1;
          var tries = 0;
          while (true) {
            try {
              final got = await _fetch(
                uri,
                stream.userAgent,
                (start, end),
                sink,
                (n) => onProgress?.call((start + n) / total),
                queryRange: useQueryRange,
              );
              if (got == 0) throw const StreamHttpException(0);
              start += got;
              break;
            } on StreamHttpException catch (e) {
              // Certains serveurs refusent l'en-tête Range mais acceptent le
              // paramètre `&range=` (c'est ce que fait le site web).
              if (e.status == 403 && start == 0 && !useQueryRange) {
                useQueryRange = true;
                continue;
              }
              if (e.status == 0 && ++tries < 4) continue;
              rethrow;
            } on ExtractionException {
              rethrow;
            } catch (_) {
              // Coupure réseau : on reprend le morceau là où on en était.
              if (++tries >= 4) rethrow;
              await Future<void>.delayed(Duration(seconds: tries));
            }
          }
        }
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }

    final size = part.lengthSync();
    final expected = stream.contentLength;
    if (size == 0 || (expected != null && expected > 0 && size < expected)) {
      part.deleteSync();
      throw ExtractionException('Fichier incomplet ($size/$expected octets)');
    }
    if (target.existsSync()) target.deleteSync();
    return part.rename(target.path);
  }

  /// Récupère un morceau (ou tout le flux si [range] est null) et renvoie le
  /// nombre d'octets écrits.
  Future<int> _fetch(
    Uri uri,
    String userAgent,
    (int, int)? range,
    IOSink sink,
    void Function(int received) progress, {
    bool queryRange = false,
  }) async {
    var url = uri;
    if (range != null && queryRange) {
      url = uri.replace(queryParameters: {
        ...uri.queryParameters,
        'range': '${range.$1}-${range.$2}',
      });
    }
    final req = http.Request('GET', url)..headers['user-agent'] = userAgent;
    if (range != null && !queryRange) {
      req.headers['range'] = 'bytes=${range.$1}-${range.$2}';
    }
    final res = await _http.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200 && res.statusCode != 206) {
      await res.stream.drain<void>();
      throw StreamHttpException(res.statusCode);
    }
    var got = 0;
    try {
      await for (final bytes
          in res.stream.timeout(const Duration(seconds: 30))) {
        sink.add(bytes);
        got += bytes.length;
        progress(got);
      }
    } catch (_) {
      // Coupure en cours de morceau : on garde ce qui a été reçu, le morceau
      // suivant repartira de là.
      if (got == 0) rethrow;
    }
    return got;
  }
}

/// Un client de l'API interne de YouTube (InnerTube).
class InnertubeClient {
  const InnertubeClient(
      this.name, this.id, this.version, this.userAgent, this.extra);

  final String name;
  final int id;
  final String version;
  final String userAgent;
  final Map<String, Object> extra;

  String get label => '$name $version';

  /// Client par défaut de yt-dlp (fin 2026) pour les requêtes sans compte :
  /// liens directs, sans signature ni PO token.
  static const visionOs = InnertubeClient(
    'VISIONOS',
    101,
    '1.02',
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
        '(KHTML, like Gecko) Version/26.0 Safari/605.1.15',
    {
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice17,1',
      'osName': 'visionOS',
      'osVersion': '26.5.23O471',
    },
  );

  /// Client du casque Quest : secours quand VISIONOS est refusé.
  static const androidVr = InnertubeClient(
    'ANDROID_VR',
    28,
    '1.65.10',
    'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; '
        'eureka-user Build/SQ3A.220605.009.A1) gzip',
    {
      'deviceMake': 'Oculus',
      'deviceModel': 'Quest 3',
      'androidSdkVersion': 32,
      'osName': 'Android',
      'osVersion': '12L',
    },
  );
}

/// Les infos utiles d'une réponse `player`.
class PlayerResponse {
  PlayerResponse({
    required this.videoId,
    required this.title,
    required this.author,
    required this.durationSec,
    required this.audio,
    required this.muxed,
  });

  final String videoId;
  final String title;
  final String? author;
  final int durationSec;

  /// Flux audio seuls (versions originales, hors doublages / DRC si possible).
  final List<MediaStream> audio;

  /// Flux vidéo+audio déjà assemblés (360p en général).
  final List<MediaStream> muxed;

  factory PlayerResponse.parse(
      Map<String, dynamic> data, InnertubeClient client) {
    final details = (data['videoDetails'] as Map?) ?? const {};
    final streaming = (data['streamingData'] as Map?) ?? const {};

    MediaStream? toStream(Object? f) {
      if (f is! Map) return null;
      final url = f['url'];
      final mime = f['mimeType'];
      if (url is! String || mime is! String) return null;
      final track = f['audioTrack'];
      return MediaStream(
        itag: (f['itag'] as num?)?.toInt() ?? 0,
        url: url,
        mimeType: mime,
        bitrate: ((f['averageBitrate'] ?? f['bitrate'] ?? 0) as num).toInt(),
        contentLength: int.tryParse('${f['contentLength'] ?? ''}'),
        userAgent: client.userAgent,
        isOriginal: track is! Map || track['audioIsDefault'] == true,
        isDrc: f['isDrc'] == true,
      );
    }

    final adaptive = ((streaming['adaptiveFormats'] as List?) ?? const [])
        .map(toStream)
        .whereType<MediaStream>()
        .where((s) => s.mimeType.startsWith('audio/'))
        .toList();
    final plain = adaptive.where((s) => s.isOriginal && !s.isDrc).toList();

    final muxed = ((streaming['formats'] as List?) ?? const [])
        .map(toStream)
        .whereType<MediaStream>()
        .where((s) => s.mimeType.startsWith('video/'))
        .toList();

    return PlayerResponse(
      videoId: (details['videoId'] as String?) ?? '',
      title: (details['title'] as String?) ?? 'Sans titre',
      author: details['author'] as String?,
      durationSec: int.tryParse('${details['lengthSeconds'] ?? ''}') ?? 0,
      audio: plain.isNotEmpty ? plain : adaptive,
      muxed: muxed,
    );
  }

  /// Meilleur flux audio : AAC (m4a, lisible partout, iOS compris), sinon Opus.
  MediaStream? get bestAudio {
    if (audio.isEmpty) return null;
    final aac = audio.where((s) => s.isMp4).toList();
    final pool = aac.isNotEmpty ? aac : audio;
    return pool.reduce((a, b) => b.bitrate > a.bitrate ? b : a);
  }

  /// Meilleur flux muxé MP4.
  MediaStream? get bestMuxed {
    final mp4 = muxed.where((s) => s.isMp4).toList();
    if (mp4.isEmpty) return null;
    return mp4.reduce((a, b) => b.bitrate > a.bitrate ? b : a);
  }
}

/// Un flux téléchargeable et l'User-Agent avec lequel il doit être récupéré.
class MediaStream {
  const MediaStream({
    required this.itag,
    required this.url,
    required this.mimeType,
    required this.bitrate,
    required this.userAgent,
    this.contentLength,
    this.isOriginal = true,
    this.isDrc = false,
  });

  final int itag;
  final String url;
  final String mimeType;
  final int bitrate;
  final int? contentLength;
  final String userAgent;
  final bool isOriginal;
  final bool isDrc;

  bool get isMp4 => mimeType.contains('/mp4');

  /// Extension du fichier : m4a pour l'audio AAC, mp4 pour la vidéo, webm sinon.
  String get extension {
    if (mimeType.startsWith('audio/mp4')) return 'm4a';
    if (mimeType.startsWith('video/mp4')) return 'mp4';
    return 'webm';
  }
}

/// Erreur d'extraction, avec un message lisible (sans URL interminable).
class ExtractionException implements Exception {
  const ExtractionException(this.message, {this.blocked = false});
  final String message;

  /// YouTube considère la connexion comme un bot : inutile d'insister.
  final bool blocked;

  @override
  String toString() => message;
}

/// Le serveur de flux a répondu par un code d'erreur (0 = réponse vide).
class StreamHttpException implements Exception {
  const StreamHttpException(this.status);
  final int status;

  @override
  String toString() => status == 0 ? 'réponse vide' : 'refusé ($status)';
}

/// Résume une erreur en une phrase pour l'utilisateur.
String describeDownloadError(Object e) {
  if (e is ExtractionException) {
    if (e.blocked) {
      return 'YouTube bloque temporairement cette connexion. '
          'Réessaie dans quelques minutes ou change de réseau (Wi-Fi/4G).';
    }
    return e.message;
  }
  if (e is StreamHttpException) {
    return e.status == 429
        ? 'Trop de requêtes : YouTube demande de patienter quelques minutes.'
        : 'YouTube a refusé le flux (${e.status}).';
  }
  if (e is SocketException || e is http.ClientException) {
    return 'Pas de connexion à YouTube : vérifie le réseau (VPN/DNS privé ?).';
  }
  if (e is TimeoutException) return 'YouTube ne répond pas (délai dépassé).';
  var text = '$e'.replaceAll(RegExp(r'https?://\S+'), '…');
  if (text.length > 140) text = '${text.substring(0, 140)}…';
  return text;
}
