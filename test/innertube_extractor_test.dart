import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yt_offline/data/innertube_extractor.dart';

Map<String, dynamic> _playerJson({String status = 'OK'}) => {
      'playabilityStatus': {'status': status, 'reason': 'Sign in'},
      'responseContext': {'visitorData': 'VISITOR'},
      'videoDetails': {
        'videoId': 'abcdefghijk',
        'title': 'Titre',
        'author': 'Artiste',
        'lengthSeconds': '200',
      },
      'streamingData': {
        'formats': [
          {
            'itag': 18,
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=18',
            'mimeType': 'video/mp4; codecs="avc1"',
            'bitrate': 500000,
          }
        ],
        'adaptiveFormats': [
          {
            'itag': 251,
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=251',
            'mimeType': 'audio/webm; codecs="opus"',
            'bitrate': 160000,
            'contentLength': '25000000',
          },
          {
            'itag': 140,
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'bitrate': 130000,
            'contentLength': '25000000',
          },
          {
            'itag': 140,
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=140&xtags=drc',
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'bitrate': 140000,
            'isDrc': true,
          },
        ],
      },
    };

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('yt'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('parse : AAC original préféré, DRC écarté', () {
    final r = PlayerResponse.parse(_playerJson(), InnertubeClient.visionOs);
    expect(r.title, 'Titre');
    expect(r.durationSec, 200);
    expect(r.bestAudio!.itag, 140);
    expect(r.bestAudio!.isDrc, isFalse);
    expect(r.bestAudio!.extension, 'm4a');
    expect(r.bestMuxed!.itag, 18);
  });

  test('player : réessaie avec le visitorData en cas de LOGIN_REQUIRED', () async {
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      final body = jsonDecode(req.body) as Map;
      final visitor = body['context']['client']['visitorData'];
      expect(req.headers['user-agent'], InnertubeClient.visionOs.userAgent);
      return http.Response(
          jsonEncode(_playerJson(
              status: visitor == 'VISITOR' ? 'OK' : 'LOGIN_REQUIRED')),
          200);
    });
    final ex = InnertubeExtractor(client: client);
    final r = await ex.player('abcdefghijk', InnertubeClient.visionOs);
    expect(calls, 2);
    expect(r.audio, isNotEmpty);
  });

  test('download : morceaux de 10 Mo avec Range et bon User-Agent', () async {
    const total = 25000000;
    final ranges = <String>[];
    final client = MockClient.streaming((req, _) async {
      expect(req.headers['user-agent'], 'UA');
      final range = req.headers['range']!;
      ranges.add(range);
      final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
      final len = int.parse(m.group(2)!) - int.parse(m.group(1)!) + 1;
      return http.StreamedResponse(
          Stream.value(List<int>.filled(len, 7)), 206);
    });
    final ex = InnertubeExtractor(client: client);
    final progress = <double?>[];
    final f = await ex.download(
      const MediaStream(
        itag: 140,
        url: 'https://rr1.googlevideo.com/videoplayback?itag=140',
        mimeType: 'audio/mp4',
        bitrate: 1,
        contentLength: total,
        userAgent: 'UA',
      ),
      File('${tmp.path}/a.m4a'),
      onProgress: progress.add,
    );
    expect(f.lengthSync(), total);
    expect(ranges, [
      'bytes=0-10485759',
      'bytes=10485760-20971519',
      'bytes=20971520-24999999',
    ]);
    expect(progress.last, 1.0);
    expect(File('${tmp.path}/a.m4a.part').existsSync(), isFalse);
  });

  test('download : bascule sur &range= si l’en-tête Range est refusé', () async {
    final client = MockClient.streaming((req, _) async {
      if (req.headers.containsKey('range')) {
        return http.StreamedResponse(const Stream.empty(), 403);
      }
      expect(req.url.queryParameters['range'], '0-99');
      return http.StreamedResponse(Stream.value(List<int>.filled(100, 1)), 200);
    });
    final ex = InnertubeExtractor(client: client);
    final f = await ex.download(
      const MediaStream(
        itag: 140,
        url: 'https://rr1.googlevideo.com/videoplayback',
        mimeType: 'audio/mp4',
        bitrate: 1,
        contentLength: 100,
        userAgent: 'UA',
      ),
      File('${tmp.path}/b.m4a'),
    );
    expect(f.lengthSync(), 100);
  });

  test('download : refuse un hôte qui n’est pas googlevideo.com', () async {
    final ex = InnertubeExtractor(
        client: MockClient((_) async => http.Response('x', 200)));
    expect(
      () => ex.download(
        const MediaStream(
          itag: 1,
          url: 'https://evil.example.com/file',
          mimeType: 'audio/mp4',
          bitrate: 1,
          userAgent: 'UA',
        ),
        File('${tmp.path}/c.m4a'),
      ),
      throwsA(isA<ExtractionException>()),
    );
  });

  test('download : 403 définitif => pas de fichier laissé', () async {
    final ex = InnertubeExtractor(
        client: MockClient.streaming(
            (_, __) async => http.StreamedResponse(const Stream.empty(), 403)));
    await expectLater(
      ex.download(
        const MediaStream(
          itag: 1,
          url: 'https://rr1.googlevideo.com/v',
          mimeType: 'audio/mp4',
          bitrate: 1,
          contentLength: 100,
          userAgent: 'UA',
        ),
        File('${tmp.path}/d.m4a'),
      ),
      throwsA(isA<StreamHttpException>()),
    );
    expect(tmp.listSync(), isEmpty);
  });
}
