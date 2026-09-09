import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import '../core/supabase_config.dart';
import '../playback/player_service.dart';
import 'database.dart';
import 'library_model.dart';
import 'models.dart';
import 'room_models.dart';

/// Écoute synchronisée entre plusieurs appareils.
///
/// Principe : **aucun audio ne transite**. Le canal ne transporte que des
/// instructions (quoi jouer, à quelle position, à quel instant selon l'horloge
/// de l'hôte). Chaque téléphone lit son propre fichier local.
///
/// L'hôte fait autorité : les invités appliquent, ils ne décident jamais.
class RoomModel extends ChangeNotifier {
  final AppDatabase _db;
  final LibraryModel _library;
  final PlayerService _player;

  RoomModel(this._db, this._library, this._player);

  // --- Identité locale ---------------------------------------------------
  String _userId = '';
  String _nickname = '';
  String get nickname => _nickname;
  String get userId => _userId;

  void configureIdentity({required String userId, required String nickname}) {
    _userId = userId;
    _nickname = nickname;
  }

  // --- Salon d'accueil (liste des rooms actives) -------------------------
  RealtimeChannel? _lobby;
  Completer<bool>? _lobbyReady;
  List<RoomInfo> rooms = [];
  bool lobbyConnected = false;

  /// État lisible de l'annonce au salon, affiché dans l'app. Sans ça, un échec
  /// de `track()` (qui renvoie un statut au lieu de lever une exception) passe
  /// totalement inaperçu et la room reste invisible sans explication.
  String lobbyStatus = 'salon : inactif';

  void _setLobbyStatus(String s) {
    lobbyStatus = s;
    notifyListeners();
  }

  // --- Room courante -----------------------------------------------------
  RealtimeChannel? _room;
  String? code;
  String? roomName;
  bool isHost = false;
  List<RoomMember> members = [];
  List<ChatMessage> chat = [];
  SyncState syncState = SyncState.idle;
  String? nowPlayingTitle;

  /// File d'attente partagée. N'importe qui peut y ajouter un morceau, mais
  /// c'est l'hôte qui détient la liste de référence et la rediffuse : ça évite
  /// que deux ajouts simultanés donnent des files différentes selon l'appareil.
  List<QueueItem> queue = [];

  /// Décalage estimé entre l'horloge locale et celle de l'hôte, en ms.
  /// horlogeHôte ≈ horlogeLocale + [_clockOffsetMs].
  int _clockOffsetMs = 0;
  int get clockOffsetMs => _clockOffsetMs;

  /// Écart mesuré à la dernière correction (ms), pour l'affichage.
  int lastDriftMs = 0;

  final List<int> _offsetSamples = [];
  Timer? _syncTimer;
  Timer? _speedResetTimer;
  PlayCommand? _lastPlay;
  bool _hostPaused = false;

  String? message;
  bool get inRoom => _room != null;
  bool get isConfigured => isSupabaseConfigured;

  /// Client créé à la demande, sans passer par `supabase_flutter` : on évite
  /// ainsi son observateur de cycle de vie, qui coupait le temps réel dès que
  /// l'app passait en arrière-plan — incompatible avec la lecture de musique.
  SupabaseClient? _clientInstance;
  SupabaseClient get _sb =>
      _clientInstance ??= SupabaseClient(supabaseUrl, supabasePublishableKey);

  int get _now => DateTime.now().millisecondsSinceEpoch;

  /// Horloge de l'hôte telle qu'estimée localement.
  int get _hostNow => _now + _clockOffsetMs;

  // =======================================================================
  // Salon d'accueil
  // =======================================================================

  /// Se connecte au canal commun où les hôtes annoncent leurs rooms.
  ///
  /// Idempotent, et surtout **attendable** : renvoie `true` seulement une fois
  /// l'abonnement réellement effectif. C'est indispensable, car annoncer une
  /// room sur un canal pas encore abonné échoue silencieusement.
  Future<bool> connectLobby() async {
    if (!isSupabaseConfigured) return false;

    final pending = _lobbyReady;
    if (pending != null) return pending.future;

    final ready = Completer<bool>();
    _lobbyReady = ready;

    final channel = _sb.channel('lobby');
    _lobby = channel;

    // Un canal remplacé continue d'émettre (notamment « closed » au moment de
    // sa suppression). Sans ce garde-fou, ses événements écrasaient l'état du
    // canal courant et l'interface passait son temps à osciller entre
    // « abonné » et « déconnecté ».
    bool isStale() => !identical(_lobby, channel);

    void onPresenceChanged(_) {
      if (isStale()) return;
      _refreshLobby();
    }

    channel.onPresenceSync(onPresenceChanged);
    channel.onPresenceJoin(onPresenceChanged);
    channel.onPresenceLeave(onPresenceChanged);

    _setLobbyStatus('salon : connexion…');
    channel.subscribe((status, error) {
      if (isStale()) return;

      lobbyConnected = status == RealtimeSubscribeStatus.subscribed;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _publishFailures = 0;
        _setLobbyStatus('salon : abonné');
        // Après une reconnexion, la présence est perdue côté serveur : on la
        // ré-annonce ici plutôt que via une boucle périodique.
        if (isHost && code != null) {
          _lastPublished = null;
          _publishToLobby(force: true);
        }
      } else {
        _setLobbyStatus('salon : $status${error == null ? "" : " ($error)"}');
      }
      if (ready.isCompleted) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        ready.complete(true);
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        // On repart de zéro au prochain essai plutôt que de rester bloqué.
        _lobby = null;
        _lobbyReady = null;
        ready.complete(false);
      }
    });

    return ready.future.timeout(const Duration(seconds: 15), onTimeout: () {
      if (!isStale()) {
        _lobby = null;
        _lobbyReady = null;
        _setLobbyStatus('salon : délai dépassé');
      }
      return false;
    });
  }

  void _refreshLobby() {
    final channel = _lobby;
    if (channel == null) return;
    final found = <String, RoomInfo>{};
    for (final state in channel.presenceState()) {
      for (final presence in state.presences) {
        final info = RoomInfo.fromPresence(presence.payload);
        if (info != null) found[info.code] = info;
      }
    }
    rooms = found.values.toList()
      ..sort((a, b) => b.listeners.compareTo(a.listeners));
    notifyListeners();
  }

  /// Jette le canal du salon pour qu'il soit recréé à la prochaine tentative.
  ///
  /// La fermeture est **attendue** : recréer un canal du même nom alors que
  /// l'ancien n'est pas encore fermé côté serveur fait rejeter le nouveau
  /// (deux abonnements au même sujet sur la même connexion), ce qui relançait
  /// aussitôt le cycle d'échec.
  Future<void> _resetLobby() async {
    final dead = _lobby;
    _lobby = null;
    _lobbyReady = null;
    lobbyConnected = false;
    if (dead == null) return;
    try {
      await _sb.removeChannel(dead);
    } catch (_) {
      // Canal déjà mort : rien à faire, il est de toute façon abandonné.
    }
  }

  Future<void> disconnectLobby() async {
    final channel = _lobby;
    _lobby = null;
    _lobbyReady = null;
    lobbyConnected = false;
    if (channel != null) await _sb.removeChannel(channel);
  }

  /// Annonce (ou met à jour) la room de l'hôte dans le salon d'accueil.
  /// Nombre d'annonces consécutives ayant échoué. On ne recrée le canal
  /// qu'après plusieurs échecs : détruire au moindre incident provoquait un
  /// cycle destruction/reconnexion permanent.
  int _publishFailures = 0;

  /// Évite que deux annonces se chevauchent (la boucle de 5 s et les
  /// changements de participants peuvent tomber en même temps).
  bool _publishing = false;

  /// Dernière charge utile annoncée, pour ne rien renvoyer d'identique.
  String? _lastPublished;
  DateTime _lastPublishAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _publishDebounce;

  /// Supabase limite la fréquence des mises à jour de présence : dépasser ce
  /// quota fait fermer le canal par le serveur. La présence étant persistante,
  /// on n'annonce que sur changement réel, et jamais plus souvent que ça.
  static const _minPublishInterval = Duration(seconds: 15);

  Future<void> _publishToLobby({bool force = false}) async {
    if (!isHost || code == null || _publishing) return;

    final payload = RoomInfo(
      code: code!,
      name: roomName ?? 'Room $code',
      hostName: _nickname,
      listeners: members.isEmpty ? 1 : members.length,
      nowPlaying: nowPlayingTitle,
    ).toPresence();
    final encoded = jsonEncode(payload);

    // Rien de neuf à annoncer : inutile de consommer du quota.
    if (!force && encoded == _lastPublished) return;

    // Trop tôt : on reporte, en gardant la dernière version à envoyer.
    final since = DateTime.now().difference(_lastPublishAt);
    if (!force && since < _minPublishInterval) {
      _publishDebounce?.cancel();
      _publishDebounce = Timer(_minPublishInterval - since, () {
        _publishToLobby();
      });
      return;
    }

    _publishing = true;
    try {
      // On s'assure que le salon est bien abonné AVANT d'annoncer : sinon
      // l'annonce partait dans le vide et la room restait invisible. Comme
      // cette méthode est rappelée toutes les 5 s, une connexion tardive du
      // salon se rattrape toute seule.
      if (!await connectLobby()) {
        _setLobbyStatus('salon : non connecté, nouvel essai…');
        return;
      }

      // track() ne lève pas d'exception en cas d'échec : il renvoie un statut.
      // On l'inspecte, sinon une room peut rester invisible sans aucun signe.
      final response = await _lobby!.track(payload);

      final at = DateTime.now().toIso8601String().substring(11, 19);
      if (response == ChannelResponse.ok) {
        _publishFailures = 0;
        _lastPublished = encoded;
        _lastPublishAt = DateTime.now();
        _setLobbyStatus('salon : room annoncée ($at)');
      } else {
        await _onPublishFailed('annonce refusée ($response)', at);
      }
    } catch (e) {
      await _onPublishFailed(e.toString().split('\n').first, null);
    } finally {
      _publishing = false;
    }
  }

  /// Un échec isolé (petit hoquet réseau) ne justifie pas de tout reconstruire.
  /// La bibliothèque temps réel sait se reconnecter seule : on lui laisse
  /// plusieurs cycles avant d'intervenir, et on ne recrée le canal qu'en
  /// dernier recours.
  Future<void> _onPublishFailed(String reason, String? at) async {
    _publishFailures++;
    final suffix = at == null ? '' : ' ($at)';
    if (_publishFailures >= 3) {
      _publishFailures = 0;
      await _resetLobby();
      _setLobbyStatus('salon : $reason, reconnexion…$suffix');
    } else {
      _setLobbyStatus('salon : $reason, nouvel essai$suffix');
    }
  }

  // =======================================================================
  // Créer / rejoindre
  // =======================================================================

  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  static String generateCode() {
    final rnd = Random.secure();
    return List.generate(5, (_) => _alphabet[rnd.nextInt(_alphabet.length)])
        .join();
  }

  Future<bool> createRoom(String name) async {
    if (!isSupabaseConfigured) return false;
    return _openRoom(
      roomCode: generateCode(),
      name: name.trim().isEmpty ? 'Room de $_nickname' : name.trim(),
      asHost: true,
    );
  }

  Future<bool> joinRoom(String roomCode, {String? name}) async {
    if (!isSupabaseConfigured) return false;
    final normalized = roomCode.trim().toUpperCase();
    if (normalized.isEmpty) return false;
    return _openRoom(roomCode: normalized, name: name ?? 'Room $normalized', asHost: false);
  }

  Future<bool> _openRoom({
    required String roomCode,
    required String name,
    required bool asHost,
  }) async {
    if (_room != null) await leaveRoom();

    code = roomCode;
    roomName = name;
    isHost = asHost;
    members = [];
    chat = [];
    _offsetSamples.clear();
    _clockOffsetMs = 0;
    _lastPlay = null;
    _hostPaused = false;
    nowPlayingTitle = null;
    syncState = asHost ? SyncState.inSync : SyncState.calibrating;
    notifyListeners();

    final channel = _sb.channel(
      'room:$roomCode',
      opts: const RealtimeChannelConfig(self: true),
    );
    _room = channel;

    channel
      ..onBroadcast(event: 'play', callback: _onPlay)
      ..onBroadcast(event: 'pause', callback: _onPause)
      ..onBroadcast(event: 'chat', callback: _onChat)
      ..onBroadcast(event: 'ping', callback: _onPing)
      ..onBroadcast(event: 'pong', callback: _onPong)
      ..onBroadcast(event: 'queue_add', callback: _onQueueAdd)
      ..onBroadcast(event: 'queue_remove', callback: _onQueueRemove)
      ..onBroadcast(event: 'queue_get', callback: _onQueueGet)
      ..onBroadcast(event: 'queue_state', callback: _onQueueState)
      ..onPresenceSync((_) => _refreshMembers())
      ..onPresenceJoin((_) => _refreshMembers())
      ..onPresenceLeave((_) => _refreshMembers());

    final completer = Completer<bool>();
    channel.subscribe((status, error) async {
      if (status == RealtimeSubscribeStatus.subscribed) {
        await channel.track({
          'userId': _userId,
          'name': _nickname,
          'isHost': isHost,
        });
        if (isHost) {
          await _publishToLobby();
          _player.addListener(_onPlayerChanged);
        } else {
          _startCalibration();
          // On demande à l'hôte l'état actuel de la file.
          await channel.sendBroadcastMessage(
            event: 'queue_get',
            payload: {'from': _userId},
          );
        }
        _startSyncLoop();
        if (!completer.isCompleted) completer.complete(true);
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        message = 'Connexion à la room impossible';
        notifyListeners();
        if (!completer.isCompleted) completer.complete(false);
      }
    });

    return completer.future
        .timeout(const Duration(seconds: 10), onTimeout: () => false);
  }

  Future<void> leaveRoom() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _speedResetTimer?.cancel();
    _speedResetTimer = null;
    _publishDebounce?.cancel();
    _publishDebounce = null;
    _lastPublished = null;
    _electionTimer?.cancel();
    _electionTimer = null;
    if (isHost) _player.removeListener(_onPlayerChanged);

    final channel = _room;
    _room = null;
    if (channel != null) await _sb.removeChannel(channel);

    if (isHost && _lobby != null) {
      await _lobby!.untrack();
    }

    // On rend la main au lecteur : vitesse normale.
    if (_player.speed != 1.0) await _player.setSpeed(1.0);

    code = null;
    roomName = null;
    isHost = false;
    members = [];
    chat = [];
    queue = [];
    syncState = SyncState.idle;
    nowPlayingTitle = null;
    _lastPlay = null;
    notifyListeners();
  }

  void _refreshMembers() {
    final channel = _room;
    if (channel == null) return;
    final list = <RoomMember>[];
    for (final state in channel.presenceState()) {
      for (final p in state.presences) {
        final id = p.payload['userId'];
        if (id is! String) continue;
        list.add(RoomMember(
          userId: id,
          name: (p.payload['name'] as String?) ?? 'Invité',
          isHost: (p.payload['isHost'] as bool?) ?? false,
        ));
      }
    }
    // Un même utilisateur peut apparaître plusieurs fois (reconnexion).
    final unique = <String, RoomMember>{for (final m in list) m.userId: m};
    members = unique.values.toList()
      ..sort((a, b) => a.isHost == b.isHost ? 0 : (a.isHost ? -1 : 1));
    notifyListeners();
    _publishToLobby();
    _maybeElectNewHost();
  }

  // =======================================================================
  // Reprise du rôle d'hôte
  // =======================================================================

  Timer? _electionTimer;

  /// Si l'hôte a disparu, un invité prend le relais pour que la room survive.
  ///
  /// L'élection est **déterministe** (identifiant le plus petit) et non
  /// aléatoire : chaque appareil doit aboutir au même gagnant sans se
  /// concerter, sinon on obtiendrait deux hôtes qui se contredisent.
  void _maybeElectNewHost() {
    if (isHost || _room == null || code == null) return;

    // Un hôte est là : rien à faire, et on annule une élection en attente.
    if (members.any((m) => m.isHost)) {
      _electionTimer?.cancel();
      _electionTimer = null;
      return;
    }
    if (_electionTimer != null) return; // élection déjà programmée

    // Court délai avant de trancher : lors d'une reconnexion, la présence de
    // l'hôte peut disparaître une seconde puis revenir. Élire trop vite
    // créerait un second hôte pour rien.
    _electionTimer = Timer(const Duration(seconds: 3), () {
      _electionTimer = null;
      if (isHost || _room == null || code == null) return;
      if (members.any((m) => m.isHost)) return; // l'hôte est revenu

      final ids = members
          .map((m) => m.userId)
          .where((id) => id.isNotEmpty)
          .toList()
        ..sort();
      if (ids.isEmpty || ids.first != _userId) return; // ce n'est pas notre tour
      _promoteToHost();
    });
  }

  /// Devient l'hôte : reprend la file (dont on a déjà une copie locale), la
  /// diffusion de la position, et l'annonce de la room au salon.
  Future<void> _promoteToHost() async {
    isHost = true;

    // On était invité : ces états n'ont plus de sens, c'est nous la référence.
    _clockOffsetMs = 0;
    _offsetSamples.clear();
    lastDriftMs = 0;
    syncState = SyncState.inSync;
    _speedResetTimer?.cancel();
    _speedResetTimer = null;
    if (_player.speed != 1.0) await _player.setSpeed(1.0);

    // Enchaînement automatique de la file : c'est désormais notre travail.
    _player.addListener(_onPlayerChanged);

    message = 'L’hôte a quitté : tu prends le relais';
    notifyListeners();

    // On se ré-annonce comme hôte, puis on reprend l'annonce au salon pour
    // que la room reste visible et rejoignable.
    await _room?.track({
      'userId': _userId,
      'name': _nickname,
      'isHost': true,
    });
    _lastPublished = null;
    await _publishToLobby(force: true);
  }

  // =======================================================================
  // Émission (hôte)
  // =======================================================================

  /// Diffuse le morceau courant à toute la room.
  Future<void> hostPlay(Track track, {Duration? from}) async {
    if (!isHost || _room == null) return;
    final position = from ?? Duration.zero;
    nowPlayingTitle = track.title;
    _hostPaused = false;

    await _player.playQueue([track], 0);
    if (position > Duration.zero) _player.seek(position);

    _lastPlay = PlayCommand(
      youtubeId: track.youtubeId,
      title: track.title,
      positionMs: position.inMilliseconds,
      hostClockMs: _now,
    );
    await _room!.sendBroadcastMessage(
      event: 'play',
      payload: _lastPlay!.toJson(),
    );
    await _publishToLobby();
    notifyListeners();
  }

  /// Rediffuse la position courante (utile après un seek de l'hôte).
  Future<void> hostResync() async {
    if (!isHost || _room == null || _lastPlay == null) return;
    _lastPlay = PlayCommand(
      youtubeId: _lastPlay!.youtubeId,
      title: _lastPlay!.title,
      positionMs: _player.position.inMilliseconds,
      hostClockMs: _now,
    );
    await _room!.sendBroadcastMessage(
      event: 'play',
      payload: _lastPlay!.toJson(),
    );
  }

  Future<void> hostPause() async {
    if (!isHost || _room == null) return;
    _hostPaused = true;
    await _player.pause();
    await _room!.sendBroadcastMessage(
      event: 'pause',
      payload: {'positionMs': _player.position.inMilliseconds},
    );
    notifyListeners();
  }

  // =======================================================================
  // File d'attente partagée
  // =======================================================================

  /// Propose un morceau. Tout le monde peut le faire : la demande part vers
  /// l'hôte, qui l'ajoute à la liste de référence et la rediffuse à tous.
  /// Vrai s'il y a bien un hôte connecté. C'est lui qui tient la liste de
  /// référence : sans hôte, toute demande d'ajout part dans le vide.
  bool get hasHost => isHost || members.any((m) => m.isHost);

  /// Propose un morceau. Retourne `false` si la demande n'a pas pu partir
  /// (l'appelant ne doit alors surtout pas annoncer un succès).
  Future<bool> addToQueue(Track track) async {
    if (_room == null) {
      message = 'Tu n’es plus connecté à la room';
      notifyListeners();
      return false;
    }
    if (!hasHost) {
      message = 'Aucun hôte dans la room : impossible d’ajouter';
      notifyListeners();
      return false;
    }
    // La réponse est un statut, pas une exception : sans cette vérification,
    // un envoi refusé passait totalement inaperçu.
    final response = await _room!.sendBroadcastMessage(
      event: 'queue_add',
      payload: QueueItem(
        youtubeId: track.youtubeId,
        title: track.title,
        author: track.artist,
        addedBy: _nickname.isEmpty ? 'Invité' : _nickname,
      ).toJson(),
    );
    if (response != ChannelResponse.ok) {
      message = 'Ajout non transmis ($response)';
      notifyListeners();
      return false;
    }
    return true;
  }

  /// Retire un morceau de la file (demande envoyée à l'hôte).
  Future<void> removeFromQueue(int index) async {
    if (_room == null || index < 0 || index >= queue.length) return;
    final response = await _room!.sendBroadcastMessage(
      event: 'queue_remove',
      payload: {'youtubeId': queue[index].youtubeId, 'index': index},
    );
    if (response != ChannelResponse.ok) {
      message = 'Retrait non transmis ($response)';
      notifyListeners();
    }
  }

  /// Hôte : diffuse la liste de référence à toute la room.
  Future<void> _broadcastQueue() async {
    if (!isHost || _room == null) return;
    final response = await _room!.sendBroadcastMessage(
      event: 'queue_state',
      payload: {'items': queue.map((q) => q.toJson()).toList()},
    );
    if (response != ChannelResponse.ok) {
      // Sans ça, les invités gardaient une file périmée sans le savoir.
      message = 'File non diffusée aux invités ($response)';
      notifyListeners();
    }
  }

  void _onQueueAdd(Map<String, dynamic> payload) {
    if (!isHost) return; // seul l'hôte tient la liste de référence
    final item = QueueItem.fromJson(payload);
    if (item == null) return;
    queue.add(item);
    notifyListeners();
    _broadcastQueue();
  }

  void _onQueueRemove(Map<String, dynamic> payload) {
    if (!isHost) return;
    final id = payload['youtubeId'];
    final index = (payload['index'] as num?)?.toInt();
    // On vérifie l'id en plus de l'index : entre l'envoi et la réception, la
    // file a pu bouger, et on ne veut pas supprimer le mauvais morceau.
    if (index != null &&
        index >= 0 &&
        index < queue.length &&
        queue[index].youtubeId == id) {
      queue.removeAt(index);
    } else {
      queue.removeWhere((q) => q.youtubeId == id);
    }
    notifyListeners();
    _broadcastQueue();
  }

  void _onQueueGet(Map<String, dynamic> payload) {
    if (!isHost) return;
    _broadcastQueue();
  }

  void _onQueueState(Map<String, dynamic> payload) {
    if (isHost) return; // l'hôte a déjà la liste à jour
    final items = payload['items'];
    if (items is! List) return;
    queue = items
        .whereType<Map>()
        .map((m) => QueueItem.fromJson(Map<String, dynamic>.from(m)))
        .whereType<QueueItem>()
        .toList();
    notifyListeners();
  }

  /// Hôte : passe au morceau suivant de la file.
  Future<void> hostPlayNext() async {
    if (!isHost || queue.isEmpty) return;

    // On saute les morceaux qu'on ne parvient pas à récupérer, sans bloquer
    // la room : au pire la file se vide et la lecture s'arrête.
    while (queue.isNotEmpty) {
      final item = queue.removeAt(0);
      notifyListeners();
      await _broadcastQueue();

      final track = await _ensureTrack(PlayCommand(
        youtubeId: item.youtubeId,
        title: item.title,
        positionMs: 0,
        hostClockMs: _now,
      ));
      if (track != null) {
        await hostPlay(track);
        return;
      }
    }
  }

  /// Hôte : détecte la fin d'un morceau pour enchaîner sur la file.
  bool _advancing = false;
  void _onPlayerChanged() {
    if (!isHost || _advancing) return;
    if (!_player.isCompleted || queue.isEmpty) return;
    _advancing = true;
    hostPlayNext().whenComplete(() => _advancing = false);
  }

  Future<void> sendChat(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _room == null) return;
    await _room!.sendBroadcastMessage(
      event: 'chat',
      payload: {'userId': _userId, 'author': _nickname, 'text': trimmed},
    );
  }

  // =======================================================================
  // Réception (invités)
  // =======================================================================

  void _onChat(Map<String, dynamic> payload) {
    final text = payload['text'];
    if (text is! String) return;
    chat.add(ChatMessage(
      userId: (payload['userId'] as String?) ?? '',
      author: (payload['author'] as String?) ?? 'Invité',
      text: text,
      at: DateTime.now(),
    ));
    if (chat.length > 200) chat.removeRange(0, chat.length - 200);
    notifyListeners();
  }

  Future<void> _onPlay(Map<String, dynamic> payload) async {
    if (isHost) return; // l'hôte est la source, il ne s'applique pas ses ordres
    final cmd = PlayCommand.fromJson(payload);
    if (cmd == null) return;
    _lastPlay = cmd;
    _hostPaused = false;
    nowPlayingTitle = cmd.title;
    notifyListeners();

    final track = await _ensureTrack(cmd);
    if (track == null) return;

    final target = _expectedPosition(cmd);
    await _player.playQueue([track], 0);
    _player.seek(target);
    syncState = SyncState.inSync;
    notifyListeners();
  }

  Future<void> _onPause(Map<String, dynamic> payload) async {
    if (isHost) return;
    _hostPaused = true;
    await _player.pause();
    notifyListeners();
  }

  /// Position attendue maintenant, d'après l'ordre reçu et l'horloge de l'hôte.
  Duration _expectedPosition(PlayCommand cmd) {
    final elapsed = _hostNow - cmd.hostClockMs;
    final ms = cmd.positionMs + (elapsed < 0 ? 0 : elapsed);
    return Duration(milliseconds: ms);
  }

  /// Récupère le morceau en bibliothèque ; le télécharge s'il manque.
  Future<Track?> _ensureTrack(PlayCommand cmd) async {
    var track = await _db.trackByYoutubeId(cmd.youtubeId);
    if (track != null) return track;

    syncState = SyncState.downloading;
    notifyListeners();
    await _library.download(cmd.youtubeId);
    track = await _db.trackByYoutubeId(cmd.youtubeId);
    if (track == null) {
      syncState = SyncState.idle;
      message = 'Impossible de récupérer « ${cmd.title} »';
      notifyListeners();
    }
    return track;
  }

  // =======================================================================
  // Mesure de latence (ping / pong)
  // =======================================================================

  void _startCalibration() {
    _offsetSamples.clear();
    syncState = SyncState.calibrating;
    notifyListeners();
    for (var i = 0; i < 5; i++) {
      Timer(Duration(milliseconds: 250 * i), _sendPing);
    }
  }

  void _sendPing() {
    final channel = _room;
    if (channel == null || isHost) return;
    channel.sendBroadcastMessage(
      event: 'ping',
      payload: {'from': _userId, 'clientSendMs': _now},
    );
  }

  /// Côté hôte : on répond en joignant notre horloge.
  void _onPing(Map<String, dynamic> payload) {
    if (!isHost) return;
    _room?.sendBroadcastMessage(event: 'pong', payload: {
      'to': payload['from'],
      'clientSendMs': payload['clientSendMs'],
      'hostMs': _now,
    });
  }

  /// Côté invité : on en déduit le décalage d'horloge.
  void _onPong(Map<String, dynamic> payload) {
    if (isHost) return;
    if (payload['to'] != _userId) return;
    final sentAt = (payload['clientSendMs'] as num?)?.toInt();
    final hostMs = (payload['hostMs'] as num?)?.toInt();
    if (sentAt == null || hostMs == null) return;

    final rtt = _now - sentAt;
    // L'hôte a répondu à peu près à mi-chemin de l'aller-retour.
    final offset = hostMs + rtt ~/ 2 - _now;
    _offsetSamples.add(offset);

    if (_offsetSamples.length >= 3) {
      final sorted = List<int>.from(_offsetSamples)..sort();
      _clockOffsetMs = sorted[sorted.length ~/ 2]; // médiane
      if (syncState == SyncState.calibrating) syncState = SyncState.inSync;
      notifyListeners();
    }
  }

  // =======================================================================
  // Boucle de correction
  // =======================================================================

  void _startSyncLoop() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(seconds: 5), (_) => _correct());
  }

  Future<void> _correct() async {
    if (isHost) {
      // Pas d'annonce au salon ici : la présence Supabase est persistante et
      // sa mise à jour est soumise à un quota. La réannoncer toutes les 5 s
      // faisait fermer le canal par le serveur ("presence rate limit
      // exceeded"). Elle n'est mise à jour que sur changement réel.
      if (!_hostPaused && _player.isPlaying) await hostResync();
      return;
    }

    final cmd = _lastPlay;
    if (cmd == null || _hostPaused || !_player.isPlaying) return;

    // On recalibre régulièrement : la dérive d'horloge existe aussi.
    _sendPing();

    final expected = _expectedPosition(cmd).inMilliseconds;
    final actual = _player.position.inMilliseconds;
    final drift = actual - expected;
    lastDriftMs = drift;

    if (drift.abs() > 400) {
      // Trop loin : un saut est inévitable, il s'entend mais c'est le prix.
      syncState = SyncState.adjusting;
      _player.seek(Duration(milliseconds: expected));
      await _player.setSpeed(1.0);
      syncState = SyncState.inSync;
    } else if (drift.abs() > 50) {
      // Correction douce : 2 % de variation de tempo passe inaperçu (et le
      // moteur audio conserve la hauteur du son, donc aucun effet « voix
      // déformée »).
      //
      // À 2 %, on ne rattrape que 20 ms par seconde de lecture : la durée de
      // correction doit donc être proportionnelle au retard, sinon un décalage
      // de 300 ms mettrait une éternité à se résorber. On plafonne juste en
      // dessous de la période de vérification (5 s) pour que la correction se
      // termine avant le contrôle suivant.
      syncState = SyncState.adjusting;
      await _player.setSpeed(drift > 0 ? 0.98 : 1.02);
      final correctionMs = (drift.abs() * 50).clamp(500, 4500);
      _speedResetTimer?.cancel();
      _speedResetTimer =
          Timer(Duration(milliseconds: correctionMs), () async {
        await _player.setSpeed(1.0);
        syncState = SyncState.inSync;
        notifyListeners();
      });
    } else if (_player.speed != 1.0) {
      await _player.setSpeed(1.0);
      syncState = SyncState.inSync;
    }
    notifyListeners();
  }

  void consumeMessage() {
    message = null;
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _speedResetTimer?.cancel();
    _publishDebounce?.cancel();
    _electionTimer?.cancel();
    super.dispose();
  }
}
