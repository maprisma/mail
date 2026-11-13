import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

/// Names and words for the core's keys and codes (the core speaks codes; the window translates).
String mailboxName(String key) => switch (key) {
      'inbox' => tr('Inbox'),
      'unread' => tr('Unread'),
      'starred' => tr('Starred'),
      'sent' => tr('Sent'),
      'drafts' => tr('Drafts'),
      'archive' => tr('mailbox:Archive'),
      'spam' => tr('Spam'),
      'trash' => tr('Trash'),
      _ => key,
    };

IconData mailboxIcon(String key, {bool on = false}) => switch (key) {
      'inbox' => on ? Icons.inbox : Icons.inbox_outlined,
      'unread' => on ? Icons.mark_email_unread : Icons.mark_email_unread_outlined,
      'starred' => on ? Icons.star : Icons.star_border,
      'sent' => on ? Icons.send : Icons.send_outlined,
      'drafts' => on ? Icons.drafts : Icons.drafts_outlined,
      'archive' => on ? Icons.archive : Icons.archive_outlined,
      'spam' => on ? Icons.report : Icons.report_outlined,
      'trash' => on ? Icons.delete : Icons.delete_outline,
      _ => Icons.folder_outlined,
    };

String providerName(String id) => switch (id) {
      'imap' => 'IMAP',
      'jmap' => 'JMAP',
      'gmail' => 'Gmail',
      'outlook' => 'Outlook',
      'hey' => 'HEY',
      _ => id,
    };

/// A backend error code in words (never the raw server text).
String errorText(String code) => switch (code) {
      'mail_auth_failed' => tr('The server refused the password.'),
      'credential_missing' => tr('No password is saved for this account. Add it again.'),
      'credential_store_unavailable' => tr('The keyring is not available. Unlock it and try again.'),
      'mail_tls_failed' => tr('A secure connection to the server failed.'),
      'mail_mailbox_unavailable' || 'imap_folder_unavailable' => tr('This account has no such mailbox.'),
      'mail_account_unknown' => tr('This account is not set up any more.'),
      'backend_missing' => tr('The mail backend is missing. Run tools/build-backend.'),
      'backend_api_mismatch' || 'backend_protocol_mismatch' || 'backend_not_omamail' => tr('The mail backend has the wrong version.'),
      'backend_unavailable' || 'backend_exited' || 'backend_handshake_failed' || 'backend_start_failed' => tr('The mail backend is not running.'),
      'rpc_timeout' => tr('The server took too long to answer.'),
      _ => trf('Something went wrong ({0}).', [code]),
    };

/// What a [Notice] says.
String noticeText(Notice n) {
  int count() => n.values.isNotEmpty && n.values.first is int ? n.values.first as int : 1;
  return switch (n.code) {
    'done_archive' => count() == 1 ? tr('Archived') : trf('{0} messages archived', [count()]),
    'done_trash' => count() == 1 ? tr('Moved to the trash') : trf('{0} messages moved to the trash', [count()]),
    'done_spam' => count() == 1 ? tr('Marked as spam') : trf('{0} messages marked as spam', [count()]),
    'done_move' => trf('Moved to {0}', [n.values.length > 1 ? n.values[1] : '']),
    'action_failed' => trf('That did not work: {0}', [errorText('${n.values.firstOrNull ?? ''}')]),
    'action_partly_failed' => trf('{0} messages could not be changed', [count()]),
    'action_unavailable' => tr('This account cannot do that here.'),
    'load_more_failed' => tr('Could not load more messages.'),
    'images_failed' => tr('The pictures could not be loaded.'),
    'images_partly' => trf('{0} of {1} pictures loaded', n.values),
    'send_queued' => trf('Sending in {0} s — Alt+Z takes it back', n.values),
    'send_now' => tr('Sending…'),
    'send_undone' => tr('Not sent: the message is back in the editor'),
    'undo_too_late' => tr('Nothing to take back: the message has left'),
    'sent' => tr('Message sent'),
    'send_failed' => trf('The message could not be sent: {0}', [errorText('${n.values.firstOrNull ?? ''}')]),
    _ => n.code,
  };
}

/// What a [SetupProblem] says.
String setupProblemText(String code) => switch (code) {
      'email_invalid' => tr('Enter the e-mail address.'),
      'secret_missing' => tr('Enter the password.'),
      'secret_control' => tr('The password contains a control character. Enter it again.'),
      'username_invalid' => tr('The user name is not valid.'),
      'imap_host_invalid' => tr('Enter the IMAP server.'),
      'smtp_host_invalid' => tr('Enter the SMTP server.'),
      'imap_port_invalid' || 'smtp_port_invalid' => tr('A port is a number from 1 to 65535.'),
      'jmap_server_invalid' => tr('The JMAP server must start with https://.'),
      'auth_failed' => tr('The server refused that user name or password.'),
      'tls_failed' => tr('A secure connection to the server failed.'),
      'server_unreachable' => tr('The server did not answer. Check the server and port.'),
      'jmap_discovery_failed' => tr('No JMAP server answered. Enter the server yourself.'),
      'jmap_no_mailbox' => tr('The server has no mailbox for this account.'),
      'keyring_unavailable' => tr('The password could not be saved in the keyring. Unlock the keyring and try again.'),
      'accounts_busy' => tr('The account list is busy. Try again.'),
      'form_invalid' => tr('Some of the settings are not valid.'),
      _ => tr('The account could not be saved.'),
    };

/// What a [SendProblem] says.
String sendProblemText(SendProblem p) => switch (p.code) {
      'no_recipients' => tr('Add at least one recipient.'),
      'bad_address' => trf('This is not an e-mail address: {0}', [p.detail]),
      'no_account' => tr('Choose the account to send from.'),
      'compose_failed' => tr('The message could not be prepared.'),
      'send_uncertain' => tr('It is not clear whether the message reached the outbox. Send again: it is checked first and never sent twice.'),
      'earlier_sent' => tr('An earlier version of this message has already been sent (or may have been). Check Sent before sending it again.'),
      _ => trf('The message could not be queued: {0}', [errorText(p.detail)]),
    };
