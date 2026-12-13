/// Maprisma Mail's core: omamail backend supervision, its JSON-RPC client, typed calls and the
/// mail orchestration, plus the family's shared parts (desktop look, settings, languages,
/// screenshots). Pure Dart: no Flutter.
library;

export 'package:maprisma_core_kit/ai.dart' show sharedAiSettingsFile, readSharedHelper, writeSharedHelper, sharedHelperAuto;
export 'package:maprisma_core_kit/desktop.dart';
export 'package:maprisma_core_kit/files.dart';
export 'package:maprisma_core_kit/screenshot.dart';

export 'src/accounts.dart';
export 'src/api.dart';
export 'src/attachment_apps.dart';
export 'src/backend/supervisor.dart';
export 'src/controller.dart';
export 'src/i18n.dart';
export 'src/models.dart';
export 'src/notifier.dart';
export 'src/oauth.dart';
export 'src/paths.dart';
export 'src/registry_lock.dart';
export 'src/rpc/client.dart';
export 'src/rpc/wire.dart';
export 'src/settings.dart';
export 'src/threads.dart';
export 'src/ai/ask_ai.dart' show AskError, AskRunner, LocalModel, forwardWarning, helperDestination, helperStates;
export 'src/ai/ask_thread.dart';
export 'src/ai/mail_ai.dart';
export 'src/ai/mail_rules.dart';
export 'src/ai/prompts.dart';
export 'src/ai/sanitize.dart';
export 'src/ai/tone.dart';
export 'src/ai/word_diff.dart';
export 'src/ai/action_log.dart';
export 'src/mcp/mail_mcp_server.dart';
export 'src/autoconfig.dart';
export 'src/bar_state.dart';
export 'src/spam/bayes_classifier.dart';
export 'src/spam/content_analyzer.dart';
export 'src/spam/header_analyzer.dart';
export 'src/spam/link_analyzer.dart';
export 'src/spam/phishing_report.dart';
export 'src/spam/spam_filter.dart';
export 'src/spam/spam_models.dart';
export 'src/spam/spam_store.dart';
