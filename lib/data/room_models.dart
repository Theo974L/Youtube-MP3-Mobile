/// Une room annoncée dans le salon d'accueil (canal Presence commun).
class RoomInfo {
  /// Code court saisissable à la main (ex: "K3P9Z").
  final String code;
  final String name;
  final String hostName;
  final int listeners;

  /// Titre en cours de lecture, si l'hôte en diffuse un.
  final String? nowPlaying;

  const RoomInfo({
    required this.code,
    required this.name,
    required this.hostName,
    required this.listeners,
    this.nowPlaying,
  });

  Map<String, Object?> toPresence() => {
        'code': code,
        'name': name,
        'hostName': hostName,
        'listeners': listeners,
        'nowPlaying': nowPlaying,
      };

  static RoomInfo? fromPresence(Map<String, dynamic> m) {
    final code = m['code'];
    if (code is! String || code.isEmpty) return null;
    return RoomInfo(
      code: code,
      name: (m['name'] as String?) ?? 'Room $code',
      hostName: (m['hostName'] as String?) ?? 'Hôte',
      listeners: (m['listeners'] as num?)?.toInt() ?? 1,
      nowPlaying: m['nowPlaying'] as String?,
    );
  }
}

/// Un participant présent dans une room.
class RoomMember {
  final String userId;
  final String name;
  final bool isHost;

  const RoomMember({
    required this.userId,
    required this.name,
    required this.isHost,
  });
}

/// Un message du chat de la room.
class ChatMessage {
  final String userId;
  final String author;
  final String text;
  final DateTime at;

  const ChatMessage({
    required this.userId,
    required this.author,
    required this.text,
    required this.at,
  });
}

/// Ce que l'hôte demande de jouer. Le champ [hostClockMs] est l'horloge de
/// l'hôte au moment de l'émission : c'est lui qui permet aux autres de
/// calculer la position réelle en tenant compte du temps de trajet réseau.
class PlayCommand {
  final String youtubeId;
  final String title;
  final int positionMs;
  final int hostClockMs;

  const PlayCommand({
    required this.youtubeId,
    required this.title,
    required this.positionMs,
    required this.hostClockMs,
  });

  Map<String, Object?> toJson() => {
        'youtubeId': youtubeId,
        'title': title,
        'positionMs': positionMs,
        'hostClockMs': hostClockMs,
      };

  static PlayCommand? fromJson(Map<String, dynamic> m) {
    final id = m['youtubeId'];
    if (id is! String || id.isEmpty) return null;
    return PlayCommand(
      youtubeId: id,
      title: (m['title'] as String?) ?? '',
      positionMs: (m['positionMs'] as num?)?.toInt() ?? 0,
      hostClockMs: (m['hostClockMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// Un morceau proposé dans la file d'attente partagée de la room.
///
/// Il est identifié par son id YouTube, jamais par un chemin local : c'est ce
/// qui permet à chaque appareil de retrouver (ou télécharger) le fichier de
/// son côté.
class QueueItem {
  final String youtubeId;
  final String title;
  final String? author;

  /// Pseudo de la personne qui l'a ajouté, affiché dans la file.
  final String addedBy;

  const QueueItem({
    required this.youtubeId,
    required this.title,
    this.author,
    required this.addedBy,
  });

  Map<String, Object?> toJson() => {
        'youtubeId': youtubeId,
        'title': title,
        'author': author,
        'addedBy': addedBy,
      };

  static QueueItem? fromJson(Map<String, dynamic> m) {
    final id = m['youtubeId'];
    if (id is! String || id.isEmpty) return null;
    return QueueItem(
      youtubeId: id,
      title: (m['title'] as String?) ?? 'Sans titre',
      author: m['author'] as String?,
      addedBy: (m['addedBy'] as String?) ?? 'Quelqu’un',
    );
  }
}

/// État de la synchronisation, affiché à l'utilisateur.
enum SyncState {
  /// Pas dans une room.
  idle,

  /// Mesure de la latence en cours.
  calibrating,

  /// Aligné sur l'hôte.
  inSync,

  /// Rattrapage en cours (ajustement de vitesse ou saut).
  adjusting,

  /// Le morceau demandé n'est pas encore en bibliothèque.
  downloading,
}
