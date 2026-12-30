import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Database name of the account that existed before multi-account support
const String kPrimaryAccountSlot = 'immich';

/// An account that is signed in on this device. [slot] is the name of its database, which also holds its access token
class AccountEntry {
  final String slot;
  final String userId;
  final String name;
  final String email;

  const AccountEntry({required this.slot, required this.userId, required this.name, required this.email});

  factory AccountEntry.fromJson(Map<String, dynamic> json) => AccountEntry(
    slot: json['slot'] as String,
    userId: json['userId'] as String,
    name: json['name'] as String,
    email: json['email'] as String,
  );

  Map<String, dynamic> toJson() => {'slot': slot, 'userId': userId, 'name': name, 'email': email};

  @override
  bool operator ==(Object other) =>
      other is AccountEntry &&
      other.slot == slot &&
      other.userId == userId &&
      other.name == name &&
      other.email == email;

  @override
  int get hashCode => Object.hash(slot, userId, name, email);
}

/// Tracks which accounts exist, which one is open, and which one may back up.
///
/// This lives in a file next to the databases, because every isolate has to know which database to open first.
///
/// The open account only lasts as long as the process. A new process always starts on the backup account, and every
/// isolate comes to that conclusion on its own by comparing process ids, regardless of which one starts first.
class AccountRegistry {
  static const _fileName = 'immich_accounts.json';

  static AccountRegistry? _instance;
  static AccountRegistry get I {
    final instance = _instance;
    if (instance == null) {
      throw StateError('AccountRegistry not initialized. Call load() first');
    }
    return instance;
  }

  /// Only one account may back up, otherwise the same photos would be uploaded to every account
  static bool get isBackupActive => _instance?.isBackupAccount ?? true;

  final File _file;
  final int _processId;
  List<AccountEntry> _accounts;
  List<String> _discardedSlots;
  String _activeSlot;
  String _backupSlot;
  bool _needsSessionRestore;

  AccountRegistry._(
    this._file,
    this._processId,
    this._accounts,
    this._discardedSlots,
    this._activeSlot,
    this._backupSlot,
    this._needsSessionRestore,
  );

  /// Reads the registry from disk. Worker isolates are reused, so this never returns a cached instance
  static Future<AccountRegistry> load({Directory? directory, int? processId}) async {
    final dir = directory ?? await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$_fileName');
    final currentPid = processId ?? pid;

    Map<String, dynamic> json = const {};
    try {
      json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } on FileSystemException {
      // No registry yet, there is only the primary account
    } on FormatException {
      // Unreadable registry, fall back to the primary account. No database is deleted
    }

    final backupSlot = json['backup'] as String? ?? kPrimaryAccountSlot;
    final savedSlot = json['active'] as String? ?? backupSlot;
    final activeSlot = json['pid'] == currentPid ? savedSlot : backupSlot;

    return _instance = AccountRegistry._(
      file,
      currentPid,
      [
        for (final entry in json['accounts'] as List<dynamic>? ?? const [])
          AccountEntry.fromJson(entry as Map<String, dynamic>),
      ],
      [...(json['discarded'] as List<dynamic>? ?? const []).cast<String>()],
      activeSlot,
      backupSlot,
      savedSlot != activeSlot || json['sessionPending'] == true,
    );
  }

  List<AccountEntry> get accounts => List.unmodifiable(_accounts);
  List<String> get discardedSlots => List.unmodifiable(_discardedSlots);
  String get activeSlot => _activeSlot;
  String get backupSlot => _backupSlot;
  bool get isBackupAccount => _activeSlot == _backupSlot;

  /// The auth cookies outlive the process and may still belong to another account
  bool get needsSessionRestore => _needsSessionRestore;

  /// An account is being added, but its login has not finished yet
  bool get isAddingAccount => _accounts.isNotEmpty && !_isRegistered(_activeSlot);

  /// Slot to go back to from the login page, if there is any other account
  String? get fallbackSlot {
    final others = _accounts.where((account) => account.slot != _activeSlot);
    if (others.isEmpty) {
      return null;
    }
    return others.any((account) => account.slot == _backupSlot) ? _backupSlot : others.first.slot;
  }

  bool _isRegistered(String slot) => _accounts.any((account) => account.slot == slot);

  /// Slot in which [userId] is already signed in, other than the open one
  String? duplicateSlotFor(String userId) {
    for (final account in _accounts) {
      if (account.userId == userId && account.slot != _activeSlot) {
        return account.slot;
      }
    }
    return null;
  }

  String createSlot() => '${kPrimaryAccountSlot}_${DateTime.now().microsecondsSinceEpoch}';

  /// Saves the user who is signed in to the open slot
  Future<void> registerActive({required String userId, required String name, required String email}) async {
    if (duplicateSlotFor(userId) != null) {
      return;
    }

    final entry = AccountEntry(slot: _activeSlot, userId: userId, name: name, email: email);
    final index = _accounts.indexWhere((account) => account.slot == _activeSlot);
    if (index >= 0 && _accounts[index] == entry) {
      return;
    }

    if (index >= 0) {
      _accounts[index] = entry;
    } else {
      _accounts.add(entry);
    }
    await _save();
  }

  /// Makes [slot] the open account. Takes effect the next time the databases are opened
  Future<void> activate(String slot) async {
    final previous = _activeSlot;
    if (previous != slot && previous != kPrimaryAccountSlot && !_isRegistered(previous)) {
      _discard(previous);
    }
    _activeSlot = slot;
    _needsSessionRestore = true;
    await _save();
  }

  Future<void> setBackupSlot(String slot) async {
    _backupSlot = slot;
    await _save();
  }

  /// Forgets the open account after signing out. Returns the account to open next, or null if it was the last one
  Future<String?> removeActive() async {
    final next = fallbackSlot;
    _accounts.removeWhere((account) => account.slot == _activeSlot);
    if (next != null) {
      _discard(_activeSlot);
      if (_backupSlot == _activeSlot) {
        _backupSlot = next;
      }
    }
    await _save();
    return next;
  }

  Future<void> markSessionRestored() async {
    _needsSessionRestore = false;
    await _save();
  }

  Future<void> clearDiscarded() async {
    if (_discardedSlots.isEmpty) {
      return;
    }
    _discardedSlots = [];
    await _save();
  }

  void _discard(String slot) {
    if (!_discardedSlots.contains(slot)) {
      _discardedSlots.add(slot);
    }
  }

  Future<void> _save() async {
    final temp = File('${_file.path}.$hashCode.tmp');
    await temp.writeAsString(
      jsonEncode({
        'pid': _processId,
        'active': _activeSlot,
        'backup': _backupSlot,
        'sessionPending': _needsSessionRestore,
        'accounts': _accounts,
        'discarded': _discardedSlots,
      }),
      flush: true,
    );
    await temp.rename(_file.path);
  }
}
