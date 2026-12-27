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
      'gmail' => 'Google (Gmail)',
      'outlook' => 'Microsoft (Outlook)',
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
      'auth_signed_out' || 'gmail_token_missing' || 'gmail_token_invalid' || 'gmail_unauthorized' || 'gmail_invalid_token' =>
        tr('The sign-in has expired or was withdrawn. Remove the account and add it again.'),
      'gmail_client_unreadable' || 'gmail_client_missing' || 'gmail_client_invalid' || 'gmail_client_permissions' => tr('The Google client of this account is missing. Add the account again.'),
      'auth_keyring_failed' || 'gmail_keyring_failed' => tr('The keyring is not available. Unlock it and try again.'),
      'auth_consent_required' => tr('Microsoft Graph is not allowed for this account yet. Add the account again to allow it.'),
      'outlook_send_failed' => tr('Microsoft Graph did not take the message.'),
      _ => trf('Something went wrong ({0}).', [code]),
    };

/// Why an attachment could not be fetched, read or written (the second value of its notice).
String attachmentError(List<Object?> values) {
  final code = values.length > 1 ? '${values[1]}' : '';
  return switch (code) {
    'attachment_unreadable' || 'attachment_not_regular' => tr('the file cannot be read'),
    'attachment_too_large' => tr('it is larger than 20 MB'),
    'attachment_unsupported' => tr('this account cannot fetch attachments'),
    'attachment_missing' || 'attachment_empty' || 'imap_message_missing' => tr('the server no longer has it'),
    'attachment_write_failed' => tr('the file could not be written'),
    _ => errorText(code),
  };
}

/// What a [Notice] says.
String noticeText(Notice n) {
  int count() => n.values.isNotEmpty && n.values.first is int ? n.values.first as int : 1;
  return switch (n.code) {
    'done_archive' => count() == 1 ? tr('Archived') : trf('{0} messages archived', [count()]),
    'done_trash' => count() == 1 ? tr('Moved to the trash') : trf('{0} messages moved to the trash', [count()]),
    'done_delete_permanently' => count() == 1 ? tr('Deleted permanently') : trf('{0} messages deleted permanently', [count()]),
    'done_spam' => count() == 1 ? tr('Marked as spam') : trf('{0} messages marked as spam', [count()]),
    'done_not_spam' => count() == 1 ? tr('Marked as not spam') : trf('{0} messages marked as not spam', [count()]),
    'auto_moved_spam' => count() == 1 ? tr('1 message moved to Spam automatically') : trf('{0} messages moved to Spam automatically', [count()]),
    'sender_trusted' => tr('Added to trusted senders'),
    'sender_blocked_notice' => tr('Added to blocked senders'),
    'unsubscribed' => trf('Unsubscribed from {0}', [n.values.firstOrNull ?? '']),
    'unsubscribe_opened' => trf('Opened unsubscribe link for {0}', [n.values.firstOrNull ?? '']),
    'unsubscribe_unavailable' => tr('This message has no unsubscribe link.'),
    'unsubscribe_failed' => trf('Could not unsubscribe: {0}', [errorText('${n.values.firstOrNull ?? ''}')]),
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
    'undo_none' => tr('Nothing to undo: it has reached the server'),
    'undone' => n.values.isNotEmpty && n.values.first == 1 ? tr('Undone') : trf('Undone: {0} messages are back', n.values),
    'sent' => tr('Message sent'),
    'send_failed' => trf('The message could not be sent: {0}', [errorText('${n.values.firstOrNull ?? ''}')]),
    'draft_saved' => tr('Draft saved'),
    'draft_deleted' => tr('Draft deleted'),
    'attachment_opening' => trf('Opening {0}', n.values),
    'attachment_saved' => n.values.length > 1 && '${n.values[1]}'.isNotEmpty ? trf('Saved {0} to {1}', n.values) : trf('Saved {0}', n.values),
    'attachment_open_refused' => trf('{0} is not something Maprisma Mail opens (it could run code). Save it instead.', n.values),
    'attachment_open_failed' => trf('{0} could not be opened: {1}', [n.values.firstOrNull, attachmentError(n.values)]),
    'attachment_save_failed' => trf('{0} could not be saved: {1}', [n.values.firstOrNull, attachmentError(n.values)]),
    'attachment_unavailable' => trf('{0} is not available', n.values),
    'attach_failed' => trf('{0} could not be attached: {1}', [n.values.firstOrNull, attachmentError(n.values)]),
    'attachments_too_large' => trf('{0} was left out: attachments may be {1} MB together', n.values),
    'forward_attachments_missing' => trf('Not forwarded (could not be loaded): {0}', n.values),
    _ => n.code,
  };
}

/// What a [SetupProblem] says.
/// The line under the address when it named a provider of the built-in list ("t-online.de:
/// servers found in Maprisma Mail's list."): the same words a lookup's find uses.
String presetFoundText(AccountPreset p, String domain) => switch (p.kind) {
      AccountKind.microsoft || AccountKind.google => trf('{0}: found in Maprisma Mail\'s list: sign in in your browser.', [domain]),
      _ => trf('{0}: servers found in {1}.', [domain, tr('Maprisma Mail\'s list')]),
    };

/// The provider's hint after a refused password ('' when none is known): its help text, which
/// says which password it wants (t-online: the separate e-mail password, not the login one).
String refusalHint(AccountPreset p) => p.helpText.isEmpty ? tr('Check the user name and the password. Many providers want a separate app password for mail apps.') : tr(p.helpText);

/// An allowlisted IMAP response code of a refused sign-in (serverResponseCodes), in our words.
String responseCodeText(String code) => switch (code) {
      'AUTHENTICATIONFAILED' => tr('the sign-in failed'),
      'AUTHORIZATIONFAILED' => tr('this user may not use this mailbox'),
      'UNAVAILABLE' => tr('the sign-in service is unavailable right now'),
      'EXPIRED' => tr('the password has expired'),
      'PRIVACYREQUIRED' => tr('it wants a more secure connection'),
      'CONTACTADMIN' => tr('ask the provider\'s support'),
      'LIMIT' => tr('too many sign-ins or connections'),
      'INUSE' => tr('the mailbox is in use elsewhere'),
      _ => tr('the sign-in failed'),
    };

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
      'cancelled' => tr('Sign-in cancelled.'),
      'signin_declined' => tr('The sign-in was declined in the browser.'),
      'signin_timeout' => tr('The sign-in took too long. Try again.'),
      'google_client_missing' => tr('Paste your Google client: the downloaded JSON, its file path, or the client ID and secret.'),
      'google_client_unreadable' => tr('That file could not be read.'),
      'google_client_json_invalid' => tr('That is not valid JSON.'),
      'google_client_web' => tr('That is a “Web application” client. Create one of type “Desktop app”.'),
      'google_client_invalid' => tr('No Google client ID found (it ends in .apps.googleusercontent.com).'),
      'google_port_busy' => tr('The sign-in could not wait for the browser: ports 9481 to 9490 on this computer are taken.'),
      'google_missing_scope' => tr('Google did not grant every permission. Sign in again and leave every box ticked.'),
      'google_offline_missing' => tr('Google gave no lasting sign-in. Sign in again.'),
      'google_client_refused' => tr('Google refused this client. Check the client ID and secret (a “Desktop app” client).'),
      'google_failed' => tr('Google sign-in failed. Try again.'),
      'client_save_failed' => tr('The Google client could not be saved in its private file.'),
      'microsoft_client_invalid' => tr('Enter the Application (client) ID of your Microsoft app (like 0a1b2c3d-…).'),
      'microsoft_unreachable' => tr('Microsoft did not answer. Check the connection and try again.'),
      'microsoft_code_expired' => tr('The code expired. Sign in again.'),
      'microsoft_public_client_off' => tr('Microsoft refused the app: set “Allow public client flows” to Yes under Authentication in the app registration.'),
      'microsoft_client_unknown' => tr('Microsoft does not know this Application (client) ID here. Check it; for Microsoft 365 the app must be registered in your organisation (or for any organisation).'),
      'microsoft_account_type' => tr('The app registration does not accept this kind of account. Check its supported account types and the “Work or school account” switch.'),
      'microsoft_client_refused' => tr('Microsoft refused this app. Check the client ID and that public client flows are on.'),
      'microsoft_scope_refused' => tr('Microsoft refused the permissions asked for. Check the app’s API permissions.'),
      'microsoft_missing_scope' => tr('Microsoft did not grant IMAP and SMTP access. Check the app’s permissions and sign in again.'),
      'microsoft_offline_missing' => tr('Microsoft gave no lasting sign-in (offline_access). Check the app’s permissions.'),
      'microsoft_imap_refused' => tr('Microsoft signed you in, but the mailbox refused IMAP. In Outlook.com turn on Settings › Mail › Forwarding and IMAP › “Let devices and apps use IMAP”, then try again. At work, IMAP may be off for your account.'),
      'microsoft_failed' => tr('Microsoft sign-in failed. Try again.'),
      _ => tr('The account could not be saved.'),
    };

/// Why Microsoft Graph is not allowed yet (after a Microsoft sign-in).
String graphProblemText(String code) => switch (code) {
      'graph_unchecked' => tr('Microsoft Graph could not be checked.'),
      'graph_cancelled' => tr('The second code (Microsoft Graph) was cancelled.'),
      'graph_other_account' => tr('The second code was entered with another Microsoft account.'),
      'graph_missing_scope' => tr('Microsoft did not grant Mail.Send for Microsoft Graph. Add it to the app registration (at work an administrator may have to approve it).'),
      _ => setupProblemText(code),
    };

/// What a [SendProblem] says.
String sendProblemText(SendProblem p) => switch (p.code) {
      'no_recipients' => tr('Add at least one recipient.'),
      'empty_draft' => tr('Write something before saving a draft.'),
      'bad_address' => trf('This is not an e-mail address: {0}', [p.detail]),
      'no_account' => tr('Choose the account to send from.'),
      'compose_failed' => tr('The message could not be prepared.'),
      'draft_unsupported' => tr('This account cannot save drafts.'),
      'save_draft_failed' => trf('The draft could not be saved: {0}', [errorText(p.detail)]),
      'send_uncertain' => tr('It is not clear whether the message reached the outbox. Send again: it is checked first and never sent twice.'),
      'earlier_sent' => tr('An earlier version of this message has already been sent (or may have been). Check Sent before sending it again.'),
      _ => trf('The message could not be queued: {0}', [errorText(p.detail)]),
    };

/// Human-readable reason text for a [SpamSignal] in the reader warning banner.
String spamSignalText(SpamSignal s) => switch (s.code) {
      'sender_blocked' => tr('This sender is on your blocked list.'),
      'server_spam_flag' => tr('Your mail server marked this message as spam.'),
      'server_phishing_flag' => tr('Your mail server marked this message as phishing.'),
      'auth_dmarc_fail' => tr('Sender authentication failed (DMARC): the address may be forged.'),
      'auth_spf_dkim_fail' => tr('Sender authentication failed (SPF and DKIM).'),
      'auth_spf_fail' => tr('The sending server is not authorised for this domain (SPF failed).'),
      'header_punycode_sender' => tr('The sender domain uses lookalike or encoded characters.'),
      'header_display_email_spoof' => tr('The display name shows a different e-mail address than the real sender.'),
      'header_brand_impersonation' => tr('The sender name impersonates a known brand from an unrelated domain.'),
      'header_reply_to_freemail' => tr('Replies are redirected to an unrelated free e-mail account.'),
      'header_reply_to_mismatch' => tr('The reply address belongs to a different domain than the sender.'),
      'header_return_path_mismatch' => tr('The envelope sender does not match the From domain.'),
      'header_missing_message_id' => tr('Standard message headers are missing.'),
      'link_dangerous_scheme' => tr('Contains a link with an unsafe script or data address.'),
      'link_userinfo_trick' => tr('Contains a link that disguises its real host with an @ sign.'),
      'link_ip_address' => tr('Contains a link pointing directly to a numeric IP address.'),
      'link_punycode_homograph' => tr('Contains a link with lookalike or punycode characters.'),
      'link_domain_mismatch' => tr('A link displays one website address but actually points somewhere else.'),
      'link_brand_lookalike' => tr('Contains a link mimicking a known brand on an unofficial domain.'),
      'link_high_risk_tld' => tr('Contains a link to a high-risk domain extension.'),
      'link_insecure_credential' => tr('Contains an unencrypted link asking for account or login details.'),
      'link_shortener' => tr('Uses a link shortener or external form service that hides the destination.'),
      'attachment_bidi_spoof' => tr('An attachment uses hidden text-direction characters to disguise its file type.'),
      'attachment_double_extension' => tr('An attachment uses a deceptive double file extension.'),
      'attachment_dangerous' => tr('Contains a high-risk executable, script, or macro attachment.'),
      'attachment_html_smuggling' => tr('Contains an HTML attachment that can mimic a login page.'),
      'content_phishing_lure' => tr('Uses urgent account-verification or password-threat language.'),
      'content_financial_lure' => tr('Uses common parcel-fee, invoice, or payment-transfer lure wording.'),
      'content_spam_phrases' => tr('Contains common bulk-spam wording.'),
      'content_hidden_obfuscation' => tr('Uses hidden invisible characters often found in spam.'),
      'content_shouting' => tr('Uses excessive capital letters or exclamation marks in the subject.'),
      'bayes_spam' => tr('Matches patterns you previously reported as spam.'),
      _ => tr('Suspicious patterns were found in this message.'),
    };

/// Human-readable reason text for a [LinkInspection] reason code in the link warning dialog.
String linkReasonText(String code) => switch (code) {
      'link_dangerous_scheme' => tr('The link uses a dangerous script or data scheme.'),
      'link_userinfo_trick' => tr('The link uses an @ sign to disguise the real website.'),
      'link_ip_address' => tr('The link points directly to a raw IP address instead of a domain name.'),
      'link_punycode_homograph' => tr('The domain contains lookalike or punycode characters.'),
      'link_domain_mismatch' => tr('The visible link text points to a different domain than the real target.'),
      'link_brand_lookalike' => tr('The address resembles a known brand on an unofficial domain.'),
      'link_high_risk_tld' => tr('The address uses a high-risk top-level domain with login or account wording.'),
      'link_insecure_credential' => tr('The link is unencrypted (http://) and looks like a sign-in or verification page.'),
      _ => tr('This link looks suspicious.'),
    };
