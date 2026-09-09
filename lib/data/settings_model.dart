import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Réglages de l'app (persistés) : thème, et identité locale utilisée par les
/// Rooms (pseudo choisi par l'utilisateur + identifiant anonyme stable).
class SettingsModel extends ChangeNotifier {
  static const _kThemeMode = 'themeMode';
  static const _kNickname = 'nickname';
  static const _kUserId = 'userId';

  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  /// Pseudo affiché aux autres participants d'une room.
  String _nickname = '';
  String get nickname => _nickname;

  /// Identifiant anonyme généré localement (aucun compte, aucune donnée
  /// personnelle) : sert à distinguer les participants entre eux.
  String _userId = '';
  String get userId => _userId;

  bool loaded = false;

  SettingsModel() {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _themeMode = _fromName(prefs.getString(_kThemeMode));
    _nickname = prefs.getString(_kNickname) ?? '';

    var id = prefs.getString(_kUserId);
    if (id == null || id.isEmpty) {
      final rnd = Random.secure();
      id = List.generate(16, (_) => rnd.nextInt(16).toRadixString(16)).join();
      await prefs.setString(_kUserId, id);
    }
    _userId = id;

    loaded = true;
    notifyListeners();
  }

  Future<void> setNickname(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    _nickname = trimmed;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kNickname, trimmed);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kThemeMode, mode.name);
  }

  ThemeMode _fromName(String? name) {
    switch (name) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }
}
