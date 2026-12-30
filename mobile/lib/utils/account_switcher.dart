import 'dart:async';

import 'package:drift/drift.dart' show InsertMode;
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/data_controller.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/account_registry.service.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/websocket.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/secure_storage.service.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:logging/logging.dart';

typedef StartApp = Future<void> Function({Future<void> Function(DataController dataController)? onDataReady});

/// Swaps the open account by tearing the whole app down and starting it again on another database.
///
/// Every provider and singleton holds data of the current account, so none of them may survive a switch.
abstract final class AccountSwitcher {
  static final _log = Logger('AccountSwitcher');

  /// Set by main(), which owns the startup sequence
  static late StartApp startApp;
  static late DataController dataController;

  static bool _isSwitching = false;

  static Future<void> switchTo(WidgetRef ref, String slot) async {
    if (slot == AccountRegistry.I.activeSlot) {
      return;
    }
    await _switch(ref, slot);
  }

  /// Opens the login page on a new database. The settings are carried over, except for the backup ones
  static Future<void> addAccount(WidgetRef ref) async {
    final db = ref.read(driftProvider);
    final serverUrl = Store.tryGet(StoreKey.serverUrl);
    final serverEndpoint = Store.tryGet(StoreKey.serverEndpoint);
    final settings = (await db.select(db.settingsEntity).get()).where((row) => !row.key.startsWith('backup')).toList();

    await _switch(
      ref,
      AccountRegistry.I.createSlot(),
      onDataReady: (dataController) async {
        final newDb = dataController.db;
        await newDb.batch((batch) => batch.insertAll(newDb.settingsEntity, settings, mode: InsertMode.insertOrReplace));
        await SettingsRepository.instance.refresh();
        if (serverUrl != null) {
          await Store.put(StoreKey.serverUrl, serverUrl);
        }
        if (serverEndpoint != null) {
          await Store.put(StoreKey.serverEndpoint, serverEndpoint);
        }
      },
    );
  }

  /// Moves the backup role to another account. Backup has to be enabled there separately
  static Future<void> useForBackup(WidgetRef ref, String slot) async {
    final backupNotifier = ref.read(backupProvider.notifier);
    final backgroundUpload = ref.read(backgroundUploadServiceProvider);

    await AccountRegistry.I.setBackupSlot(slot);
    if (AccountRegistry.isBackupActive) {
      return;
    }

    await SettingsRepository.instance.write(SettingsKey.backupEnabled, false);
    backupNotifier.stopForegroundBackup(reason: 'backup moved to another account');
    await backgroundUpload.cancel();
  }

  static Future<void> _switch(
    WidgetRef ref,
    String slot, {
    Future<void> Function(DataController dataController)? onDataReady,
  }) async {
    if (_isSwitching) {
      return;
    }
    _isSwitching = true;

    try {
      await _stopAccountWork(ref);

      // Removing the old tree disposes its ProviderScope along with every provider
      runApp(const _SwitchingAccount());
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;

      await _closeData();
      // Startup replaces the auth cookies with those of the new account before any request is made
      await AccountRegistry.I.activate(slot);
      await startApp(onDataReady: onDataReady);
    } finally {
      _isSwitching = false;
    }
  }

  /// Uploads read the shared auth cookies when they are sent. Anything still queued would reach the next account, so an
  /// error here has to abort the switch
  static Future<void> _stopAccountWork(WidgetRef ref) async {
    final backgroundSync = ref.read(backgroundSyncProvider);
    final backgroundUpload = ref.read(backgroundUploadServiceProvider);
    final foregroundUpload = ref.read(foregroundUploadServiceProvider);
    final secureStorage = ref.read(secureStorageServiceProvider);

    ref.read(websocketProvider.notifier).disconnect();
    ref.read(backupProvider.notifier).stopForegroundBackup(reason: 'switching accounts');
    foregroundUpload.cancel();

    await backgroundUpload.cancel();
    await backgroundSync.cancel();
    await secureStorage.delete(kSecuredPinCode);
  }

  /// The old tree is already gone here, so a failing step must not keep the next account from opening
  static Future<void> _closeData() async {
    final steps = [
      workerManagerPatch.dispose,
      () => LogService.I.dispose(),
      () => Store.dispose(),
      () async => SettingsRepository.release(),
      dataController.close,
    ];
    for (final step in steps) {
      try {
        await step();
      } catch (error, stack) {
        _log.severe('Failed to close the previous account', error, stack);
      }
    }
  }
}

class _SwitchingAccount extends StatelessWidget {
  const _SwitchingAccount();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.light(),
      darkTheme: ThemeData.dark(),
      home: const Scaffold(body: Center(child: CircularProgressIndicator())),
    );
  }
}
