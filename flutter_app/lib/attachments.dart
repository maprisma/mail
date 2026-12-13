import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'theme.dart';

/// "1.2 MB", "340 KB", "12 B".
String fileSize(int bytes) => bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(bytes >= 10 * 1024 * 1024 ? 0 : 1)} MB'
    : (bytes >= 1024 ? '${(bytes / 1024).round()} KB' : '$bytes B');

IconData fileIcon(String name, String mimeType) {
  final type = mimeType.toLowerCase();
  final lower = name.toLowerCase();
  return switch (type) {
    _ when type.startsWith('image/') => Icons.image_outlined,
    _ when type == 'application/pdf' || lower.endsWith('.pdf') => Icons.picture_as_pdf_outlined,
    _ when type.startsWith('audio/') => Icons.audio_file_outlined,
    _ when type.startsWith('video/') => Icons.video_file_outlined,
    _ when type.contains('zip') || type.contains('compressed') || lower.endsWith('.zip') || lower.endsWith('.tar.gz') => Icons.folder_zip_outlined,
    _ when type.startsWith('text/') || lower.endsWith('.txt') => Icons.description_outlined,
    _ when lower.endsWith('.ics') => Icons.event_outlined,
    _ => Icons.insert_drive_file_outlined,
  };
}

/// Result of [showAttachmentAppDialog].
final class AttachmentAppChoice {
  const AttachmentAppChoice({required this.app, required this.remember});

  /// The chosen application, or null for the desktop's system default (`xdg-open`).
  final AttachmentApp? app;

  /// Whether to save this association for future attachments of the same file type.
  final bool remember;
}

/// Lets the user pick an application (installed desktop app, system default, or custom command)
/// for attachments of [typeKey], optionally saving it for the future.
Future<AttachmentAppChoice?> showAttachmentAppDialog(
  BuildContext context, {
  required String typeKey,
  required Future<List<AttachmentApp>> Function() discoverApps,
  String? filename,
  AttachmentApp? current,
  bool saveOnly = false,
}) => showDialog<AttachmentAppChoice>(
  context: context,
  builder: (context) => _AttachmentAppDialog(
    typeKey: typeKey,
    filename: filename,
    current: current,
    discoverApps: discoverApps,
    saveOnly: saveOnly,
  ),
);

enum _PickMode { systemDefault, desktopApp, custom }

class _AttachmentAppDialog extends StatefulWidget {
  const _AttachmentAppDialog({
    required this.typeKey,
    required this.discoverApps,
    this.filename,
    this.current,
    this.saveOnly = false,
  });

  final String typeKey;
  final String? filename;
  final AttachmentApp? current;
  final Future<List<AttachmentApp>> Function() discoverApps;
  final bool saveOnly;

  @override
  State<_AttachmentAppDialog> createState() => _AttachmentAppDialogState();
}

class _AttachmentAppDialogState extends State<_AttachmentAppDialog> {
  final _search = TextEditingController();
  final _custom = TextEditingController();
  List<AttachmentApp> _apps = const [];
  bool _loading = true;
  _PickMode _mode = _PickMode.systemDefault;
  AttachmentApp? _selectedApp;
  bool _remember = true;

  @override
  void initState() {
    super.initState();
    final cur = widget.current;
    if (cur != null) {
      _mode = _PickMode.custom;
      _custom.text = cur.exec;
    }
    unawaited(_loadApps());
  }

  Future<void> _loadApps() async {
    List<AttachmentApp> found;
    try {
      found = await widget.discoverApps();
    } on Object {
      found = const [];
    }
    if (!mounted) return;
    setState(() {
      _apps = found;
      _loading = false;
      final cur = widget.current;
      if (cur != null) {
        final match = found.where(
          (a) => (cur.id.isNotEmpty && a.id == cur.id) || a.exec == cur.exec,
        ).firstOrNull;
        if (match != null) {
          _mode = _PickMode.desktopApp;
          _selectedApp = match;
          _custom.clear();
        }
      }
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _custom.dispose();
    super.dispose();
  }

  bool get _canConfirm => switch (_mode) {
    _PickMode.systemDefault => true,
    _PickMode.desktopApp => _selectedApp != null,
    _PickMode.custom => AttachmentApp(
      name: AttachmentApp.nameFromCommand(_custom.text),
      exec: _custom.text.trim(),
    ).isValid,
  };

  Future<void> _browseExecutable() async {
    final picked = await openFile(confirmButtonText: tr('Choose'));
    if (picked == null || !mounted) return;
    final path = picked.path;
    final formatted = path.contains(' ') ? '"$path"' : path;
    setState(() {
      _custom.text = formatted;
      _mode = _PickMode.custom;
      _selectedApp = null;
    });
  }

  void _confirm() {
    if (!_canConfirm) return;
    final AttachmentApp? chosen = switch (_mode) {
      _PickMode.systemDefault => null,
      _PickMode.desktopApp => _selectedApp,
      _PickMode.custom => AttachmentApp(
        name: AttachmentApp.nameFromCommand(_custom.text.trim()),
        exec: _custom.text.trim(),
      ),
    };
    Navigator.pop(
      context,
      AttachmentAppChoice(
        app: chosen,
        remember: widget.saveOnly ? true : _remember,
      ),
    );
  }

  Widget _appTile(
    BuildContext context, {
    required Key key,
    required String title,
    String? subtitle,
    required bool selected,
    required VoidCallback onTap,
    IconData icon = Icons.apps_outlined,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Material(
      color: selected ? scheme.primaryContainer.withValues(alpha: 0.45) : Colors.transparent,
      borderRadius: BorderRadius.circular(cornerSizes(context).control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: key,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.xs),
          child: Row(
            children: [
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                size: 18,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpace.sm),
              Icon(icon, size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.bodyMedium, overflow: TextOverflow.ellipsis),
                    if (subtitle != null && subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.fromLTRB(AppSpace.xs, AppSpace.sm, AppSpace.xs, AppSpace.xs),
    child: Text(
      label,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final query = _search.text.trim().toLowerCase();
    bool matchesQuery(AttachmentApp a) =>
        query.isEmpty ||
        a.name.toLowerCase().contains(query) ||
        a.exec.toLowerCase().contains(query) ||
        a.id.toLowerCase().contains(query);

    final recommended = [
      for (final a in _apps)
        if (a.matchesType(widget.typeKey) && matchesQuery(a)) a,
    ];
    final others = [
      for (final a in _apps)
        if (!a.matchesType(widget.typeKey) && matchesQuery(a)) a,
    ];
    final showSystem = query.isEmpty ||
        tr('System default').toLowerCase().contains(query) ||
        'default'.contains(query);

    return AlertDialog(
      key: const ValueKey('attachment-app-dialog'),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.saveOnly ? tr('Choose app') : tr('Open with…')),
          const SizedBox(height: 2),
          Text(
            widget.filename != null && widget.filename!.isNotEmpty
                ? '${widget.filename} · ${widget.typeKey}'
                : widget.typeKey,
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('attachment-app-search'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 18),
                hintText: tr('Filter applications…'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            SizedBox(
              height: 240,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      children: [
                        if (showSystem)
                          _appTile(
                            context,
                            key: const ValueKey('attachment-app-system'),
                            title: tr('System default'),
                            subtitle: tr('Use the desktop\'s default app'),
                            icon: Icons.open_in_new,
                            selected: _mode == _PickMode.systemDefault,
                            onTap: () => setState(() {
                              _mode = _PickMode.systemDefault;
                              _selectedApp = null;
                            }),
                          ),
                        if (recommended.isNotEmpty) ...[
                          _sectionLabel(context, tr('Recommended')),
                          for (final app in recommended)
                            _appTile(
                              context,
                              key: ValueKey('attachment-app-${app.id.isNotEmpty ? app.id : app.name}'),
                              title: app.name,
                              subtitle: app.exec,
                              selected: _mode == _PickMode.desktopApp && _selectedApp == app,
                              onTap: () => setState(() {
                                _mode = _PickMode.desktopApp;
                                _selectedApp = app;
                              }),
                            ),
                        ],
                        if (others.isNotEmpty) ...[
                          _sectionLabel(context, tr('Other applications')),
                          for (final app in others)
                            _appTile(
                              context,
                              key: ValueKey('attachment-app-${app.id.isNotEmpty ? app.id : app.name}'),
                              title: app.name,
                              subtitle: app.exec,
                              selected: _mode == _PickMode.desktopApp && _selectedApp == app,
                              onTap: () => setState(() {
                                _mode = _PickMode.desktopApp;
                                _selectedApp = app;
                              }),
                            ),
                        ],
                        if (!showSystem && recommended.isEmpty && others.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(AppSpace.md),
                            child: Text(
                              tr('No matching applications found. You can enter a custom command below.'),
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: AppSpace.sm),
            Row(
              children: [
                IconButton(
                  key: const ValueKey('attachment-app-custom-option'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    _mode = _PickMode.custom;
                    _selectedApp = null;
                  }),
                  icon: Icon(
                    _mode == _PickMode.custom ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 18,
                    color: _mode == _PickMode.custom ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: TextField(
                    key: const ValueKey('attachment-app-custom-input'),
                    controller: _custom,
                    onTap: () => setState(() {
                      _mode = _PickMode.custom;
                      _selectedApp = null;
                    }),
                    onChanged: (_) => setState(() {
                      _mode = _PickMode.custom;
                      _selectedApp = null;
                    }),
                    onSubmitted: (_) => _confirm(),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Custom command (e.g. pdfraft)'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.xs),
                IconButton(
                  key: const ValueKey('attachment-app-browse'),
                  tooltip: tr('Choose executable…'),
                  onPressed: () => unawaited(_browseExecutable()),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                ),
              ],
            ),
            if (!widget.saveOnly) ...[
              const SizedBox(height: AppSpace.xs),
              CheckboxListTile(
                key: const ValueKey('attachment-app-remember'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: _remember,
                onChanged: (v) => setState(() => _remember = v ?? false),
                title: Text(trf('Always use for {0}', [widget.typeKey])),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('attachment-app-confirm'),
          onPressed: _canConfirm ? _confirm : null,
          child: Text(widget.saveOnly ? tr('Save') : tr('Open')),
        ),
      ],
    );
  }
}

/// One attachment as a chip: icon, name, size; a trailing button and a right-click menu.
class _FileChip extends StatelessWidget {
  const _FileChip({
    super.key,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.tooltip,
    this.onTap,
    this.onMenu,
    this.trailing,
    this.busy = false,
  });

  final String name, mimeType, tooltip;
  final int size;
  final VoidCallback? onTap;
  final void Function(Offset at)? onMenu;
  final Widget? trailing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: Material(
        color: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cornerSizes(context).control),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          onSecondaryTapUp: onMenu == null
              ? null
              : (d) => onMenu!(d.globalPosition),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.sm,
              AppSpace.xs,
              AppSpace.xs,
              AppSpace.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: Padding(
                          padding: EdgeInsets.all(2),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : Icon(
                        fileIcon(name, mimeType),
                        size: 18,
                        color: scheme.primary,
                      ),
                const SizedBox(width: AppSpace.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: Text(
                    name,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium,
                  ),
                ),
                if (size > 0) ...[
                  const SizedBox(width: AppSpace.sm),
                  Text(
                    fileSize(size),
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (trailing != null)
                  trailing!
                else
                  const SizedBox(width: AppSpace.xs),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _smallButton(
  BuildContext context, {
  required Key key,
  required IconData icon,
  required String tip,
  required VoidCallback? onPressed,
}) => IconButton(
  key: key,
  tooltip: tip,
  iconSize: 16,
  style: IconButton.styleFrom(
    fixedSize: const Size(28, 28),
    minimumSize: const Size(28, 28),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  ),
  onPressed: onPressed,
  icon: Icon(icon),
);

/// The open message's attachments: a click opens one with the saved app (or the desktop's default),
/// the arrow saves it into Downloads, right-click or the menu button also offers Open with… and Save as….
class ReaderAttachments extends StatelessWidget {
  const ReaderAttachments({
    super.key,
    required this.mail,
    required this.reader,
    this.attachmentApps = const {},
    this.onSaveAttachmentApp,
    this.discoverApps,
  });

  final MailController mail;
  final ReaderState reader;
  final Map<String, AttachmentApp> attachmentApps;
  final void Function(String typeKey, AttachmentApp? app)? onSaveAttachmentApp;
  final Future<List<AttachmentApp>> Function()? discoverApps;

  Future<void> _saveAs(BuildContext context, Map<String, dynamic> file) async {
    final name = asText(file['filename']).isEmpty
        ? 'attachment'
        : asText(file['filename']);
    final where = await getSaveLocation(
      suggestedName: name,
      confirmButtonText: tr('Save'),
    );
    if (where == null) return;
    await mail.saveAttachmentAs(file, where.path);
  }

  Future<void> _openWith(BuildContext context, Map<String, dynamic> file) async {
    final name = asText(file['filename']).isEmpty
        ? 'attachment'
        : asText(file['filename']);
    final typeKey = attachmentTypeKeyOf(file);
    final choice = await showAttachmentAppDialog(
      context,
      typeKey: typeKey,
      filename: name,
      current: attachmentApps[typeKey],
      discoverApps: discoverApps ?? discoverDesktopApps,
    );
    if (choice == null || !context.mounted) return;
    if (choice.remember) {
      onSaveAttachmentApp?.call(typeKey, choice.app);
    }
    unawaited(mail.openAttachmentWith(file, choice.app));
  }

  Future<void> _menu(
    BuildContext context,
    Map<String, dynamic> file,
    Offset at,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final savedApp = attachmentApps[attachmentTypeKeyOf(file)];
    PopupMenuItem<VoidCallback> item(
      String key,
      IconData icon,
      String label,
      VoidCallback run,
    ) => PopupMenuItem<VoidCallback>(
      key: ValueKey('attachment-menu-$key'),
      value: run,
      height: 36,
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurface),
          const SizedBox(width: AppSpace.md),
          Expanded(child: Text(label, style: text.bodyMedium, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final local = overlay.globalToLocal(at);
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        local & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
      items: [
        item(
          'open',
          Icons.open_in_new,
          savedApp != null ? trf('Open with {0}', [savedApp.name]) : tr('Open'),
          () => unawaited(mail.openAttachment(file)),
        ),
        item(
          'open-with',
          Icons.apps_outlined,
          tr('Open with…'),
          () => unawaited(_openWith(context, file)),
        ),
        item(
          'save',
          Icons.download_outlined,
          tr('Save to Downloads'),
          () => unawaited(mail.saveAttachment(file)),
        ),
        item(
          'save-as',
          Icons.save_as_outlined,
          tr('Save as…'),
          () => unawaited(_saveAs(context, file)),
        ),
      ],
    );
    if (run != null && context.mounted) run();
  }

  @override
  Widget build(BuildContext context) {
    final files = reader.attachments;
    return Wrap(
      key: const ValueKey('reader-attachments'),
      spacing: AppSpace.sm,
      runSpacing: AppSpace.sm,
      children: [
        for (final f in files)
          Builder(
            builder: (chipContext) {
              final filename = asText(f['filename']);
              final name = filename.isEmpty ? 'attachment' : filename;
              final savedApp = attachmentApps[attachmentTypeKeyOf(f)];
              final busy = mail.busyAttachments.contains(
                MailController.attachmentKey(reader.id, f),
              );
              return _FileChip(
                key: ValueKey('attachment-$filename'),
                name: name,
                mimeType: asText(f['mimeType']),
                size: f['size'] is int ? f['size'] as int : 0,
                tooltip: savedApp != null
                    ? trf('Click opens with {0} · right-click for more', [savedApp.name])
                    : tr('Click opens it · right-click for more'),
                busy: busy,
                onTap: () => unawaited(mail.openAttachment(f)),
                onMenu: (at) => unawaited(_menu(context, f, at)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _smallButton(
                      context,
                      key: ValueKey('attachment-save-$filename'),
                      icon: Icons.download_outlined,
                      tip: tr('Save to Downloads'),
                      onPressed: busy ? null : () => unawaited(mail.saveAttachment(f)),
                    ),
                    _smallButton(
                      context,
                      key: ValueKey('attachment-more-$filename'),
                      icon: Icons.more_vert,
                      tip: tr('More actions'),
                      onPressed: busy
                          ? null
                          : () {
                              final box = chipContext.findRenderObject() as RenderBox?;
                              final pos = box == null
                                  ? Offset.zero
                                  : box.localToGlobal(Offset(box.size.width, box.size.height));
                              unawaited(_menu(context, f, pos));
                            },
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

/// A draft's attachments: name and size, × takes one out.
class DraftAttachments extends StatelessWidget {
  const DraftAttachments({
    super.key,
    required this.files,
    required this.onRemove,
    this.enabled = true,
  });

  final List<DraftAttachment> files;
  final void Function(int index) onRemove;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final total = files.fold(0, (n, f) => n + f.size);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('draft-attachments'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (var i = 0; i < files.length; i++)
              _FileChip(
                key: ValueKey('draft-attachment-$i'),
                name: files[i].filename,
                mimeType: files[i].mimeType,
                size: files[i].size,
                tooltip: files[i].filename,
                trailing: _smallButton(
                  context,
                  key: ValueKey('draft-attachment-remove-$i'),
                  icon: Icons.close,
                  tip: tr('Remove'),
                  onPressed: enabled ? () => onRemove(i) : null,
                ),
              ),
          ],
        ),
        if (files.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Text(
              trf('{0} files · {1} of {2}', [
                files.length,
                fileSize(total),
                fileSize(MailController.maxAttachmentBytes),
              ]),
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}
