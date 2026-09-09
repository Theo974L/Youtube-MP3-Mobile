import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/room_model.dart';
import '../data/room_models.dart';
import '../data/settings_model.dart';
import 'room_screen.dart';

/// Onglet Rooms : liste des rooms actives, rejoindre par code, en créer une.
class RoomsScreen extends StatefulWidget {
  const RoomsScreen({super.key});

  @override
  State<RoomsScreen> createState() => _RoomsScreenState();
}

class _RoomsScreenState extends State<RoomsScreen> {
  bool _connecting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncIdentity());
  }

  void _syncIdentity() {
    if (!mounted) return;
    final settings = context.read<SettingsModel>();
    final room = context.read<RoomModel>();
    room.configureIdentity(
      userId: settings.userId,
      nickname: settings.nickname.isEmpty ? 'Invité' : settings.nickname,
    );
    if (room.isConfigured) room.connectLobby();
  }

  Future<bool> _ensureNickname() async {
    final settings = context.read<SettingsModel>();
    if (settings.nickname.isNotEmpty) return true;

    final controller = TextEditingController();
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choisis un pseudo'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Ton pseudo'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Valider'),
          ),
        ],
      ),
    );
    if (chosen == null || chosen.trim().isEmpty) return false;
    await settings.setNickname(chosen);
    if (!mounted) return false;
    _syncIdentity();
    return true;
  }

  Future<void> _openRoom(Future<bool> Function() action) async {
    if (!await _ensureNickname()) return;
    setState(() => _connecting = true);
    final ok = await action();
    if (!mounted) return;
    setState(() => _connecting = false);

    if (ok) {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const RoomScreen()),
      );
    } else {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
            const SnackBar(content: Text('Connexion à la room impossible')));
    }
  }

  Future<void> _create() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nouvelle room'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Nom de la room'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Créer'),
          ),
        ],
      ),
    );
    if (name == null) return;
    if (!mounted) return;
    await _openRoom(() => context.read<RoomModel>().createRoom(name));
  }

  Future<void> _joinByCode() async {
    final controller = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rejoindre avec un code'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          maxLength: 5,
          decoration: const InputDecoration(hintText: 'Ex : K3P9Z'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Rejoindre'),
          ),
        ],
      ),
    );
    if (code == null || code.trim().isEmpty) return;
    if (!mounted) return;
    await _openRoom(() => context.read<RoomModel>().joinRoom(code));
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomModel>();
    // Les réglages se chargent en asynchrone : au tout premier affichage le
    // pseudo et l'identifiant peuvent être vides. On les resynchronise à
    // chaque construction (opération triviale) plutôt qu'une seule fois.
    final settings = context.watch<SettingsModel>();
    if (settings.loaded) {
      room.configureIdentity(
        userId: settings.userId,
        nickname: settings.nickname.isEmpty ? 'Invité' : settings.nickname,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text('Rooms',
                    style: Theme.of(context)
                        .textTheme
                        .headlineMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
              if (room.isConfigured) ...[
                IconButton(
                  tooltip: 'Rejoindre avec un code',
                  onPressed: _connecting ? null : _joinByCode,
                  icon: const Icon(Icons.dialpad),
                ),
                IconButton(
                  tooltip: 'Créer une room',
                  onPressed: _connecting ? null : _create,
                  icon: const Icon(Icons.add),
                ),
              ],
            ],
          ),
        ),
        Expanded(child: _body(room)),
      ],
    );
  }

  Widget _body(RoomModel room) {
    if (!room.isConfigured) return const _NotConfigured();
    if (_connecting) return const Center(child: CircularProgressIndicator());

    if (room.rooms.isEmpty) {
      final scheme = Theme.of(context).colorScheme;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.groups_outlined,
                  size: 72, color: scheme.onSurfaceVariant.withOpacity(0.5)),
              const SizedBox(height: 16),
              Text('Aucune room active',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                room.lobbyConnected
                    ? 'Crée la tienne avec +, ou rejoins-en une avec son code.'
                    : 'Connexion au salon…',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              Text(
                room.lobbyStatus,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: room.rooms.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) {
        final info = room.rooms[i];
        return _RoomTile(
          info: info,
          onJoin: () => _openRoom(
            () => context.read<RoomModel>().joinRoom(info.code, name: info.name),
          ),
        );
      },
    );
  }
}

class _RoomTile extends StatelessWidget {
  final RoomInfo info;
  final VoidCallback onJoin;
  const _RoomTile({required this.info, required this.onJoin});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceVariant,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onJoin,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.primary.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.headphones, color: scheme.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(info.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    Text(
                      '${info.hostName} · ${info.listeners} '
                      '${info.listeners > 1 ? "auditeurs" : "auditeur"} · ${info.code}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (info.nowPlaying != null)
                      Text('♪ ${info.nowPlaying}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class _NotConfigured extends StatelessWidget {
  const _NotConfigured();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Icon(Icons.cloud_off, size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 16),
        Text('Rooms non configurées',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Text(
          'L’écoute synchronisée a besoin d’un projet Supabase (gratuit, sans '
          'carte bancaire). Aucun son ne transite : seules les instructions '
          '« quoi jouer, à quelle position » sont échangées.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 16),
        _step(context, '1', 'Crée un compte sur supabase.com'),
        _step(context, '2',
            'Nouveau projet, région Europe (eu-central Francfort de préférence)'),
        _step(context, '3', 'Settings → API'),
        _step(context, '4',
            'Copie « Project URL » et la clé « anon public » dans le fichier '
            'lib/core/supabase_config.dart'),
        const SizedBox(height: 16),
        Material(
          color: scheme.surfaceVariant,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Expanded(
                  child: SelectableText(
                    'lib/core/supabase_config.dart',
                    style: TextStyle(fontFamily: 'monospace'),
                  ),
                ),
                IconButton(
                  tooltip: 'Copier le chemin',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () => Clipboard.setData(
                      const ClipboardData(text: 'lib/core/supabase_config.dart')),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _step(BuildContext context, String n, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(radius: 12, child: Text(n, style: const TextStyle(fontSize: 11))),
            const SizedBox(width: 10),
            Expanded(
                child: Text(text,
                    style: Theme.of(context).textTheme.bodyMedium)),
          ],
        ),
      );
}
