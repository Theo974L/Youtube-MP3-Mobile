// Participant virtuel : rejoint une Room depuis le PC, sans émulateur.
//
//   dart run tool/room_guest.dart          -> rejoint la 1re room trouvée
//   dart run tool/room_guest.dart K3P9Z    -> rejoint la room de ce code
//
// Il ne joue aucun son, mais il se comporte comme un vrai invité : présence,
// réception des ordres de lecture, chat, file d'attente. Utile pour vérifier
// la mécanique des Rooms depuis un seul téléphone.
// ignore_for_file: depend_on_referenced_packages, avoid_print
import 'dart:async';
import 'dart:io';

import 'package:supabase/supabase.dart';
import 'package:yt_offline/core/supabase_config.dart';

const me = 'PC-Test';
const myId = 'pc-test-client';

int now() => DateTime.now().millisecondsSinceEpoch;
String hhmmss() => DateTime.now().toIso8601String().substring(11, 19);
void log(String s) => print('[${hhmmss()}] $s');

Future<bool> waitSubscribed(RealtimeChannel ch, String label) {
  final c = Completer<bool>();
  ch.subscribe((s, e) {
    if (s == RealtimeSubscribeStatus.subscribed) {
      if (!c.isCompleted) c.complete(true);
    } else if (s == RealtimeSubscribeStatus.channelError ||
        s == RealtimeSubscribeStatus.timedOut) {
      log('$label : échec ($s) ${e ?? ""}');
      if (!c.isCompleted) c.complete(false);
    }
  });
  return c.future.timeout(const Duration(seconds: 15), onTimeout: () {
    log('$label : délai dépassé');
    return false;
  });
}

Future<void> main(List<String> args) async {
  if (!isSupabaseConfigured) {
    print('Supabase non configuré (lib/core/supabase_config.dart).');
    exitCode = 1;
    return;
  }

  final client = SupabaseClient(supabaseUrl, supabasePublishableKey);
  String? targetCode = args.isNotEmpty ? args.first.toUpperCase() : null;

  try {
    // ---- 1. Salon d'accueil : trouver la room -------------------------
    log('Connexion au salon d\'accueil…');
    final lobby = client.channel('lobby');
    final found = Completer<String>();
    lobby.onPresenceSync((_) {
      final all = lobby.presenceState().expand((s) => s.presences).toList();
      log('Salon : ${all.length} présence(s)');
      for (final p in all) {
        // On affiche la charge utile brute : si une room est annoncée avec un
        // format inattendu, on le verra tout de suite.
        log('   → ${p.payload}');
        final c = p.payload['code'];
        if (c is! String || c.isEmpty) continue;
        if (targetCode == null || c == targetCode) {
          if (!found.isCompleted) {
            log('Room retenue : "${p.payload['name']}" ($c) '
                'hôte=${p.payload['hostName']}');
            found.complete(c);
          }
        }
      }
    });
    if (!await waitSubscribed(lobby, 'salon')) return;

    final code = await found.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        log(targetCode == null
            ? 'Aucune room active. Crée-la sur ton téléphone puis relance.'
            : 'Room $targetCode introuvable dans le salon.');
        return '';
      },
    );
    if (code.isEmpty) {
      exitCode = 1;
      return;
    }

    // ---- 2. Rejoindre la room -----------------------------------------
    log('Room $code : connexion…');
    final room = client.channel('room:$code',
        opts: const RealtimeChannelConfig(self: true));

    final offsets = <int>[];
    PlayInfo? lastPlay;

    room
      ..onBroadcast(
          event: 'play',
          callback: (p) {
            lastPlay = PlayInfo(
              title: (p['title'] as String?) ?? '',
              positionMs: (p['positionMs'] as num?)?.toInt() ?? 0,
              hostClockMs: (p['hostClockMs'] as num?)?.toInt() ?? now(),
              youtubeId: (p['youtubeId'] as String?) ?? '',
            );
            log('▶ PLAY  "${lastPlay!.title}" à ${lastPlay!.positionMs} ms '
                '(id=${lastPlay!.youtubeId})');
          })
      ..onBroadcast(
          event: 'pause',
          callback: (p) => log('⏸ PAUSE à ${p['positionMs']} ms'))
      ..onBroadcast(
          event: 'chat',
          callback: (p) => log('💬 ${p['author']} : ${p['text']}'))
      ..onBroadcast(
          event: 'queue_state',
          callback: (p) {
            final items = (p['items'] as List?) ?? [];
            if (items.isEmpty) {
              log('☰ File vide');
            } else {
              log('☰ File (${items.length}) : ' +
                  items
                      .map((e) => '${e['title']} [${e['addedBy']}]')
                      .join(' | '));
            }
          })
      ..onBroadcast(
          event: 'pong',
          callback: (p) {
            if (p['to'] != myId) return;
            final sent = (p['clientSendMs'] as num).toInt();
            final hostMs = (p['hostMs'] as num).toInt();
            final rtt = now() - sent;
            offsets.add(hostMs + rtt ~/ 2 - now());
            log('⏱ aller-retour ${rtt} ms  |  décalage horloge estimé '
                '${offsets.last} ms');
          })
      ..onPresenceSync((_) {
        final names = room
            .presenceState()
            .expand((s) => s.presences)
            .map((p) => '${p.payload['name']}${p.payload['isHost'] == true ? "★" : ""}')
            .toSet();
        log('👥 Participants : ${names.join(", ")}');
      });

    if (!await waitSubscribed(room, 'room')) return;
    await room.track({'userId': myId, 'name': me, 'isHost': false});
    log('Connecté en tant que « $me ». Ctrl+C pour quitter.');

    // Récupère la file existante et calibre la latence, comme l'app.
    await room.sendBroadcastMessage(event: 'queue_get', payload: {'from': myId});
    for (var i = 0; i < 5; i++) {
      await room.sendBroadcastMessage(
          event: 'ping', payload: {'from': myId, 'clientSendMs': now()});
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    await room.sendBroadcastMessage(event: 'chat', payload: {
      'userId': myId,
      'author': me,
      'text': 'Bonjour depuis le PC 👋',
    });

    // ---- 3. Suivi en continu -------------------------------------------
    // Affiche où en serait la lecture si ce client jouait vraiment.
    Timer.periodic(const Duration(seconds: 5), (_) async {
      await room.sendBroadcastMessage(
          event: 'ping', payload: {'from': myId, 'clientSendMs': now()});
      final p = lastPlay;
      if (p == null || offsets.isEmpty) return;
      final sorted = List<int>.from(offsets)..sort();
      final offset = sorted[sorted.length ~/ 2];
      final elapsed = (now() + offset) - p.hostClockMs;
      final pos = p.positionMs + (elapsed < 0 ? 0 : elapsed);
      log('   position attendue : ${(pos / 1000).toStringAsFixed(1)} s '
          'de "${p.title}"');
    });

    await Completer<void>().future; // reste connecté
  } catch (e) {
    log('ERREUR : $e');
    exitCode = 1;
  }
}

class PlayInfo {
  final String title;
  final String youtubeId;
  final int positionMs;
  final int hostClockMs;
  PlayInfo({
    required this.title,
    required this.youtubeId,
    required this.positionMs,
    required this.hostClockMs,
  });
}
