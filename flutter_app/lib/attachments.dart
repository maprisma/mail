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

/// The open message's attachments: a click opens one with the desktop's app for it, the arrow
/// saves it into Downloads, right-click also offers Save as….
class ReaderAttachments extends StatelessWidget {
  const ReaderAttachments({
    super.key,
    required this.mail,
    required this.reader,
  });

  final MailController mail;
  final ReaderState reader;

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

  Future<void> _menu(
    BuildContext context,
    Map<String, dynamic> file,
    Offset at,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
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
          Expanded(child: Text(label, style: text.bodyMedium)),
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
          tr('Open'),
          () => unawaited(mail.openAttachment(file)),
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
          _FileChip(
            key: ValueKey('attachment-${asText(f['filename'])}'),
            name: asText(f['filename']).isEmpty
                ? 'attachment'
                : asText(f['filename']),
            mimeType: asText(f['mimeType']),
            size: f['size'] is int ? f['size'] as int : 0,
            tooltip: tr('Click opens it · right-click for more'),
            busy: mail.busyAttachments.contains(
              MailController.attachmentKey(reader.id, f),
            ),
            onTap: () => unawaited(mail.openAttachment(f)),
            onMenu: (at) => unawaited(_menu(context, f, at)),
            trailing: _smallButton(
              context,
              key: ValueKey('attachment-save-${asText(f['filename'])}'),
              icon: Icons.download_outlined,
              tip: tr('Save to Downloads'),
              onPressed:
                  mail.busyAttachments.contains(
                    MailController.attachmentKey(reader.id, f),
                  )
                  ? null
                  : () => unawaited(mail.saveAttachment(f)),
            ),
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
