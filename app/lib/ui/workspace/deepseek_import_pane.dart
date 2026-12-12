// 从 DeepSeek 导入对话: the conversations of a DeepSeek account (or of the ZIP
// its 「导出所有历史对话」gives) become work sessions in one workspace. The
// host does the work and reports as it goes; what it already wrote stays even
// when the import is cancelled or the connection drops.

import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart'
    show
        DeepSeekImportDone,
        DeepSeekImportDownload,
        DeepSeekImportEvent,
        DeepSeekImportExport,
        DeepSeekImportFailed,
        DeepSeekImportInterrupted,
        DeepSeekImportLimits,
        DeepSeekImportProgress,
        DshDeepSeekImport;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/deepseek_import_state.dart';
import '../../state/read_list_identity.dart';
import '../../state/sessions_state.dart';
import '../../state/workspaces_state.dart';
import '../../themes/semantic_colors.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';

class DeepSeekImportPane extends ConsumerStatefulWidget {
  const DeepSeekImportPane({super.key, required this.workspaceId});

  final String workspaceId;

  @override
  ConsumerState<DeepSeekImportPane> createState() => _DeepSeekImportPaneState();
}

class _DeepSeekImportPaneState extends ConsumerState<DeepSeekImportPane> {
  StreamSubscription<DeepSeekImportEvent>? _import;

  /// What the host last said while running; null before the first line.
  DeepSeekImportEvent? _step;
  DeepSeekImportDone? _done;
  String? _error;

  bool get _running => _import != null;

  @override
  void dispose() {
    unawaited(_import?.cancel());
    super.dispose();
  }

  Future<void> _fromAccount() async {
    final client = ref.read(readListLiveConnectionProvider)?.client;
    if (client == null) return;
    _start(client.importDeepSeekFromAccount(workspaceId: widget.workspaceId));
  }

  Future<void> _fromArchive(DeepSeekImportLimits limits) async {
    final l10n = context.l10n;
    final client = ref.read(readListLiveConnectionProvider)?.client;
    final path = (await FilePicker.pickFile())?.path;
    if (client == null || path == null || !mounted) return;
    final file = File(path);
    final length = await file.length();
    if (!mounted) return;
    if (length > limits.maxUploadBytes) {
      setState(() => _error = l10n.dsImportTooLarge);
      return;
    }
    _start(client.importDeepSeekArchive(workspaceId: widget.workspaceId, bytes: file.openRead(), length: length));
  }

  void _start(Stream<DeepSeekImportEvent> events) {
    setState(() {
      _step = null;
      _done = null;
      _error = null;
      _import = events.listen(
        (event) => setState(() {
          switch (event) {
            case DeepSeekImportDone():
              _done = event;
              _import = null;
              unawaited(ref.read(sessionsProvider.notifier).refresh());
            case DeepSeekImportFailed(:final reason):
              _error = _failure(context.l10n, reason);
              _import = null;
            default:
              _step = event;
          }
        }),
        onError: (Object error) {
          if (!mounted) return;
          setState(() {
            _error = error is DeepSeekImportInterrupted
                ? context.l10n.dsImportInterrupted
                : context.l10n.dsImportFailed;
            _import = null;
          });
        },
        onDone: () {
          if (mounted && _import != null) setState(() => _import = null);
        },
        cancelOnError: true,
      );
    });
  }

  Future<void> _cancel() async {
    final running = _import;
    setState(() {
      _import = null;
      _error = context.l10n.dsImportCancelled;
    });
    await running?.cancel();
  }

  void _open(String sessionId) {
    unawaited(ref.read(workspacePrefsProvider.notifier).select(widget.workspaceId));
    ref.read(currentSessionProvider.notifier).select(sessionId);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final theme = Theme.of(context);
    final limits = ref.watch(deepSeekImportLimitsProvider).value;
    final done = _done;
    const margin = EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12);
    const text = EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 16);
    final quiet = theme.textTheme.bodySmall!.copyWith(color: colors.textTertiary);
    return PopScope(
      canPop: !_running,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(l10n.dsImportTitle),
              if (done != null) ...[
                Padding(
                  padding: text,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.dsImportDone(done.sessionIds.length), style: theme.textTheme.titleMedium),
                      if (done.skipped.isNotEmpty) Text(l10n.dsImportSkipped(done.skipped.length), style: quiet),
                      if (done.omittedByLimit > 0) Text(l10n.dsImportOmitted(done.omittedByLimit), style: quiet),
                    ],
                  ),
                ),
                if (done.sessionIds.isNotEmpty)
                  SheetGroup(
                    margin: margin,
                    children: [
                      ListPageRow(
                        icon: AppIcons.newChat,
                        title: l10n.dsImportOpen,
                        onTap: () => _open(done.sessionIds.first),
                      ),
                    ],
                  ),
              ] else if (_running) ...[
                Padding(
                  padding: text,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_stepText(l10n, _step), style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 12),
                      LinearProgressIndicator(value: _fraction(_step)),
                      const SizedBox(height: 8),
                      Text(l10n.dsImportKeepsWritten, style: quiet),
                    ],
                  ),
                ),
                SheetGroup(
                  margin: margin,
                  children: [
                    ListPageRow(icon: AppIcons.close, title: l10n.commonCancel, chevron: false, onTap: _cancel),
                  ],
                ),
              ] else ...[
                Padding(
                  padding: text,
                  child: Text(
                    limits == null ? l10n.dsImportUnavailable : l10n.dsImportHint(limits.maxSessions),
                    style: quiet,
                  ),
                ),
                if (_error case final error?)
                  Padding(
                    padding: text,
                    child: Text(error, style: theme.textTheme.bodyMedium!.copyWith(color: colors.danger)),
                  ),
                if (limits != null)
                  SheetGroup(
                    margin: margin,
                    children: [
                      if (limits.account)
                        ListPageRow(
                          icon: AppIcons.download,
                          title: l10n.dsImportFromAccount,
                          subtitle: l10n.dsImportFromAccountHint,
                          subtitleMaxLines: 2,
                          chevron: false,
                          onTap: () => unawaited(_fromAccount()),
                        ),
                      ListPageRow(
                        icon: AppIcons.zip,
                        title: l10n.dsImportFromArchive,
                        subtitle: l10n.dsImportFromArchiveHint,
                        subtitleMaxLines: 2,
                        chevron: false,
                        onTap: () => unawaited(_fromArchive(limits)),
                      ),
                    ],
                  ),
              ],
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }

  static String _stepText(L10n l10n, DeepSeekImportEvent? step) => switch (step) {
    DeepSeekImportExport() => l10n.dsImportExporting,
    DeepSeekImportDownload(:final received, :final total) => l10n.dsImportDownloading(
      _mb(received),
      total == null ? '?' : _mb(total),
    ),
    DeepSeekImportProgress(:final done, :final total) => l10n.dsImportProgress(done, total),
    _ => l10n.dsImportStarting,
  };

  static double? _fraction(DeepSeekImportEvent? step) => switch (step) {
    DeepSeekImportDownload(:final received, total: final total?) when total > 0 => received / total,
    DeepSeekImportProgress(:final done, :final total) when total > 0 => done / total,
    _ => null,
  };

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  static String _failure(L10n l10n, String reason) => switch (reason) {
    'busy' => l10n.dsImportBusy,
    'signed-out' || 'no-chat-account' || 'no-chat-user' => l10n.dsImportSignedOut,
    'export-timeout' => l10n.dsImportExportTimeout,
    'account-request-failed' || 'export-failed' || 'download-failed' => l10n.dsImportExportFailed,
    'too-large' => l10n.dsImportTooLarge,
    'unreadable-archive' || 'missing-index' || 'unsupported-version' => l10n.dsImportNotExport,
    'no-conversations' => l10n.dsImportEmpty,
    'workspace-not-found' => l10n.dsImportNoWorkspace,
    _ => l10n.dsImportFailed,
  };
}
