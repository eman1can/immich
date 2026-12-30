import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/account_registry.service.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('account_registry'));
  tearDown(() => directory.deleteSync(recursive: true));

  Future<AccountRegistry> load({int processId = 1}) => AccountRegistry.load(directory: directory, processId: processId);

  /// Alice in the primary slot, which backs up, and Bob in a second slot, which is open
  Future<AccountRegistry> withTwoAccounts() async {
    final registry = await load();
    await registry.registerActive(userId: 'alice', name: 'Alice', email: 'alice@test');
    await registry.activate('immich_2');
    await registry.registerActive(userId: 'bob', name: 'Bob', email: 'bob@test');
    await registry.markSessionRestored();
    return registry;
  }

  test('uses the existing database when there is no registry', () async {
    final registry = await load();

    expect(registry.activeSlot, kPrimaryAccountSlot);
    expect(registry.isBackupAccount, true);
    expect(registry.needsSessionRestore, false);
    expect(registry.fallbackSlot, null);
  });

  test('other isolates of the same process open the same account', () async {
    await withTwoAccounts();
    final registry = await load();

    expect(registry.activeSlot, 'immich_2');
    expect(registry.isBackupAccount, false);
    expect(registry.needsSessionRestore, false);
  });

  test('a new process returns to the backup account and replaces the cookies', () async {
    await withTwoAccounts();

    // Two isolates may both start before either one has restored the session
    final first = await load(processId: 2);
    final second = await load(processId: 2);
    for (final registry in [first, second]) {
      expect(registry.activeSlot, kPrimaryAccountSlot);
      expect(registry.needsSessionRestore, true);
    }

    await first.markSessionRestored();
    final third = await load(processId: 2);
    expect(third.activeSlot, kPrimaryAccountSlot);
    expect(third.needsSessionRestore, false);
  });

  test('switching asks the next start to replace the cookies', () async {
    final registry = await withTwoAccounts();
    await registry.activate(kPrimaryAccountSlot);
    final reloaded = await load();

    expect(reloaded.activeSlot, kPrimaryAccountSlot);
    expect(reloaded.needsSessionRestore, true);
    expect(reloaded.discardedSlots.length, 0);
    expect(reloaded.accounts.length, 2);
  });

  test('an abandoned login is discarded', () async {
    final registry = await withTwoAccounts();
    await registry.activate('immich_3');
    expect(registry.isAddingAccount, true);
    expect(registry.fallbackSlot, kPrimaryAccountSlot);

    await registry.activate(kPrimaryAccountSlot);
    expect((await load()).discardedSlots.single, 'immich_3');
  });

  test('signing in twice is detected and not registered again', () async {
    final registry = await withTwoAccounts();
    await registry.activate('immich_3');
    await registry.registerActive(userId: 'alice', name: 'Alice', email: 'alice@test');

    expect(registry.duplicateSlotFor('alice'), kPrimaryAccountSlot);
    expect(registry.accounts.length, 2);
  });

  test('signing out of the backup account hands the role to the remaining one', () async {
    final registry = await withTwoAccounts();
    await registry.activate(kPrimaryAccountSlot);

    expect(await registry.removeActive(), 'immich_2');
    await registry.activate('immich_2');

    final reloaded = await load();
    expect(reloaded.backupSlot, 'immich_2');
    expect(reloaded.accounts.single.userId, 'bob');
    expect(reloaded.discardedSlots.single, kPrimaryAccountSlot);
  });

  test('signing out of the last account keeps its slot', () async {
    final registry = await load();
    await registry.registerActive(userId: 'alice', name: 'Alice', email: 'alice@test');

    expect(await registry.removeActive(), null);
    expect(registry.discardedSlots.length, 0);
    expect(registry.isAddingAccount, false);
  });

  test('an unreadable registry never discards a database', () async {
    await withTwoAccounts();
    File('${directory.path}/immich_accounts.json').writeAsStringSync('{');
    final registry = await load();

    expect(registry.activeSlot, kPrimaryAccountSlot);
    expect(registry.discardedSlots.length, 0);
  });
}
