import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/account_registry.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/utils/account_switcher.dart';

class AccountPicker extends ConsumerStatefulWidget {
  const AccountPicker({super.key});

  @override
  ConsumerState<AccountPicker> createState() => _AccountPickerState();
}

class _AccountPickerState extends ConsumerState<AccountPicker> {
  bool _isBusy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_isBusy) {
      return;
    }
    setState(() => _isBusy = true);

    try {
      await action();
    } finally {
      // A completed switch has already removed this widget
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final registry = AccountRegistry.I;

    Widget buildAccount(AccountEntry account) {
      final isActive = account.slot == registry.activeSlot;
      final isBackup = account.slot == registry.backupSlot;

      return ListTile(
        enabled: !_isBusy,
        leading: CircleAvatar(child: Text(account.name.isEmpty ? '?' : account.name.characters.first.toUpperCase())),
        title: Text(account.name),
        subtitle: Text(isBackup ? '${account.email}\n${context.t.accounts_backup}' : account.email),
        isThreeLine: isBackup,
        selected: isActive,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isActive) Icon(Icons.check, color: context.primaryColor),
            if (!isBackup)
              PopupMenuButton<void>(
                enabled: !_isBusy,
                itemBuilder: (_) => [
                  PopupMenuItem<void>(
                    onTap: () => unawaited(_run(() => AccountSwitcher.useForBackup(ref, account.slot))),
                    child: Text(context.t.accounts_use_for_backup),
                  ),
                ],
              ),
          ],
        ),
        onTap: isActive ? null : () => unawaited(_run(() => AccountSwitcher.switchTo(ref, account.slot))),
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isBusy) const LinearProgressIndicator() else const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(context.t.accounts, style: context.textTheme.titleMedium),
            ),
            for (final account in registry.accounts) buildAccount(account),
            ListTile(
              enabled: !_isBusy,
              leading: const CircleAvatar(child: Icon(Icons.add)),
              title: Text(context.t.accounts_add),
              onTap: () => unawaited(_run(() => AccountSwitcher.addAccount(ref))),
            ),
          ],
        ),
      ),
    );
  }
}
