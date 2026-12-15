import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';

/// The keys (omamail's docs/KEYS.md, the part step 1 has), for the ? sheet and the hints.
List<(String, String)> keyTable() => [
      ('j / k', tr('Move down / up')),
      ('o, Enter', tr('Open the selected message')),
      ('u', tr('Back to the list')),
      ('n / p', tr('Next / previous message in the conversation')),
      ('Shift+J / K', tr('Scroll the message')),
      ('e', tr('Archive')),
      ('d', tr('Move to the trash')),
      ('s', tr('Star or unstar')),
      ('v', tr('Move to a folder (IMAP)')),
      ('Shift+I / U', tr('Mark read / unread')),
      ('z', tr('Undo the last archive, trash, spam or move (within 5 seconds)')),
      ('x, Space', tr('Select or deselect the message')),
      ('Ctrl+A', tr('Select every message loaded, or none')),
      ('Ctrl+click', tr('Select or deselect that message')),
      ('Shift+click', tr('Select or deselect every message up to it')),
      (tr('Middle click'), tr('Archive the message')),
      ('Menu, Shift+F10', tr('All actions for the message (also a right click)')),
      (tr('Drag'), tr('Archive, trash, mark as spam or star: drop on that mailbox in the sidebar')),
      ('r / a / f', tr('Reply / reply all / forward')),
      ('c', tr('Compose')),
      ('Ctrl+Enter', tr('Send')),
      ('Ctrl+S', tr('Save draft')),
      ('Shift+S', tr('Summarise the conversation with AI')),
      ('Ctrl+J', tr('Ask AI about this conversation or draft')),
      ('Ctrl+/', tr('Ask the AI to write or rewrite the message')),
      ('Tab', tr('Take the AI\'s highlighted change')),
      ('Backspace', tr('Keep your text for the highlighted change')),
      ('Ctrl+Shift+Enter', tr('Take all of the AI\'s changes')),
      ('Alt+Z', tr('Undo send')),
      ('/', tr('Search')),
      ('Ctrl+1–9', tr('Go to that mailbox')),
      ('Alt+1–0', tr('Go to that account')),
      ('[', tr('Show or hide the sidebar')),
      ('F5, Ctrl+R', tr('Check for mail')),
      ('Ctrl+,', tr('Open settings')),
      ('Ctrl+Q', tr('Quit Maprisma Mail')),
      ('F12', tr('Save a screenshot of the window')),
      ('?', tr('Show all keys')),
      ('Esc', tr('Back, or close the window')),
    ];

class KeysDialog extends StatelessWidget {
  const KeysDialog({super.key});
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('keys-dialog'),
      title: Text(tr('Keys')),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            children: [
              for (final (keys, what) in keyTable())
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 128, child: Text(keys, style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: scheme.primary))),
                      const SizedBox(width: AppSpace.md),
                      Expanded(child: Text(what, style: text.bodyMedium)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
    );
  }
}
