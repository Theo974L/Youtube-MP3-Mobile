import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/library_model.dart';
import '../data/models.dart';
import '../data/room_model.dart';
import '../data/room_models.dart';
import '../playback/player_service.dart';

/// Vue d'une room : participants, chat, et — pour l'hôte — le choix du morceau.
class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen>
    with SingleTickerProviderStateMixin {
  final _chatController = TextEditingController();
  final _scrollController = ScrollController();
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _tabs.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tabs.dispose();
    _chatController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    await context.read<RoomModel>().leaveRoom();
    if (mounted) Navigator.of(context).pop();
  }

  Future<Track?> _pickFromLibrary(String title) async {
    final tracks = context.read<LibraryModel>().tracks;
    if (tracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ta bibliothèque est vide')),
      );
      return null;
    }
    return showModalBottomSheet<Track>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(title),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (c, i) => ListTile(
                    leading: const Icon(Icons.music_note),
                    title: Text(tracks[i].title,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: tracks[i].artist == null
                        ? null
                        : Text(tracks[i].artist!,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(ctx, tracks[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _playNow() async {
    final track = await _pickFromLibrary('Choisir un morceau à diffuser');
    if (track == null || !mounted) return;
    await context.read<RoomModel>().hostPlay(track);
  }

  Future<void> _addToQueue() async {
    final track = await _pickFromLibrary('Ajouter à la file d’attente');
    if (track == null || !mounted) return;
    final sent = await context.read<RoomModel>().addToQueue(track);
    if (!mounted || !sent) return; // en cas d'échec, le modèle explique pourquoi
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('« ${track.title} » ajouté')));
  }

  void _send() {
    final text = _chatController.text;
    if (text.trim().isEmpty) return;
    context.read<RoomModel>().sendChat(text);
    _chatController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomModel>();

    // La room a été quittée (ex: depuis un autre écran) : on referme.
    if (!room.inRoom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      });
    }

    final message = room.message;
    if (message != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
        context.read<RoomModel>().consumeMessage();
      });
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(room.roomName ?? 'Room',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                room.isHost ? 'Tu es l’hôte' : 'Invité',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
          actions: [
            if (room.code != null)
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: room.code!));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Code copié')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: Text(room.code!),
              ),
            IconButton(
              tooltip: 'Quitter',
              onPressed: _leave,
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
        body: Column(
          children: [
            _NowPlaying(room: room),
            _Members(members: room.members),
            TabBar(
              controller: _tabs,
              tabs: [
                const Tab(text: 'Chat'),
                Tab(text: room.queue.isEmpty
                    ? 'File'
                    : 'File (${room.queue.length})'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  Column(
                    children: [
                      Expanded(child: _chatList(room)),
                      _chatInput(),
                    ],
                  ),
                  _QueueList(room: room),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (room.isHost)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: FloatingActionButton.small(
                  heroTag: 'play',
                  tooltip: 'Diffuser maintenant',
                  onPressed: _playNow,
                  child: const Icon(Icons.play_arrow),
                ),
              ),
            FloatingActionButton.extended(
              heroTag: 'queue',
              onPressed: _addToQueue,
              icon: const Icon(Icons.playlist_add),
              label: const Text('Ajouter'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chatList(RoomModel room) {
    if (room.chat.isEmpty) {
      return Center(
        child: Text('Aucun message',
            style: Theme.of(context).textTheme.bodySmall),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: room.chat.length,
      itemBuilder: (ctx, i) {
        final m = room.chat[i];
        final mine = m.userId == room.userId;
        return Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.75),
            decoration: BoxDecoration(
              color: mine
                  ? Theme.of(context).colorScheme.primaryContainer
                  : Theme.of(context).colorScheme.surfaceVariant,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment:
                  mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!mine)
                  Text(m.author,
                      style: Theme.of(context).textTheme.labelSmall),
                Text(m.text),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _chatInput() {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _chatController,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  hintText: 'Message…',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(onPressed: _send, icon: const Icon(Icons.send)),
          ],
        ),
      ),
    );
  }
}

class _QueueList extends StatelessWidget {
  final RoomModel room;
  const _QueueList({required this.room});

  @override
  Widget build(BuildContext context) {
    if (room.queue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.queue_music,
                  size: 56,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text('File vide',
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(
                room.hasHost
                    ? 'Tout le monde peut ajouter un morceau avec le bouton Ajouter.'
                    : 'Aucun hôte connecté : c’est lui qui tient la file, '
                        'les ajouts ne peuvent pas aboutir.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: room.hasHost
                          ? null
                          : Theme.of(context).colorScheme.error,
                    ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
      itemCount: room.queue.length,
      itemBuilder: (ctx, i) {
        final item = room.queue[i];
        return ListTile(
          dense: true,
          leading: CircleAvatar(
            radius: 14,
            child: Text('${i + 1}', style: const TextStyle(fontSize: 12)),
          ),
          title: Text(item.title,
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              if (item.author != null) item.author!,
              'ajouté par ${item.addedBy}',
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (room.isHost && i == 0)
                IconButton(
                  tooltip: 'Lancer maintenant',
                  icon: const Icon(Icons.play_arrow, size: 20),
                  onPressed: room.hostPlayNext,
                ),
              IconButton(
                tooltip: 'Retirer',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => room.removeFromQueue(i),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _NowPlaying extends StatelessWidget {
  final RoomModel room;
  const _NowPlaying({required this.room});

  (String, Color) _status(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (room.syncState) {
      case SyncState.calibrating:
        return ('Calibrage de la latence…', scheme.tertiary);
      case SyncState.downloading:
        return ('Téléchargement du morceau…', scheme.tertiary);
      case SyncState.adjusting:
        return ('Rattrapage (${room.lastDriftMs} ms)', scheme.tertiary);
      case SyncState.inSync:
        return (
          room.isHost
              ? 'Tu donnes le tempo'
              : 'Synchronisé (±${room.lastDriftMs.abs()} ms)',
          scheme.primary,
        );
      case SyncState.idle:
        return ('En attente', scheme.onSurfaceVariant);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerService>();
    final (label, color) = _status(context);
    final title = room.nowPlayingTitle ?? player.current?.title;

    return Container(
      width: double.infinity,
      color: scheme.surfaceVariant,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.graphic_eq, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title ?? 'Rien en lecture',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (room.isHost && title != null)
                IconButton(
                  tooltip: player.isPlaying ? 'Pause' : 'Lecture',
                  onPressed: () async {
                    if (player.isPlaying) {
                      await room.hostPause();
                    } else {
                      await player.play();
                      await room.hostResync();
                    }
                  },
                  icon: Icon(player.isPlaying ? Icons.pause : Icons.play_arrow),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
          if (room.isHost) ...[
            const SizedBox(height: 2),
            // Diagnostic : dit si la room est bien annoncée aux autres.
            Text(
              room.lobbyStatus,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: room.lobbyStatus.contains('annoncée')
                        ? scheme.primary
                        : scheme.error,
                  ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Members extends StatelessWidget {
  final List<RoomMember> members;
  const _Members({required this.members});

  @override
  Widget build(BuildContext context) {
    if (members.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 64,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: members.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (ctx, i) {
          final m = members[i];
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 14,
                child: Text(
                  m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase(),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 2),
              SizedBox(
                width: 56,
                child: Text(
                  m.isHost ? '${m.name} ★' : m.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
