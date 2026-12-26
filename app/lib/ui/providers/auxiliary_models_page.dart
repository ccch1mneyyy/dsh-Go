import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/engine_settings_state.dart';
import '../../state/models_state.dart';
import '../../state/plugins_state.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../features/feature_widgets.dart';
import '../features/schedule_editor/schedule_pickers.dart' show Choice, showChoiceSheet;
import '../shell/page_frame.dart';

const _shared = 'auxiliary-model';

/// The official plugins.bundle.settings entry only includes live rows of
/// this bundle. Recompute on uninstall or disable while the page is open.
final bundleAuxiliaryTasksProvider = Provider.autoDispose.family<List<AuxiliaryModelTask>, String>((ref, name) {
  final bundle = ref.watch(installedPluginsProvider).value?.where((b) => b.name == name).firstOrNull;
  if (bundle == null || !bundle.enabled || bundle.error != null) return const [];
  final rows = {
    for (final row in bundle.rows)
      if (row.entryId != null) row.rowId,
  };
  if (rows.isEmpty) return const [];
  // A host without the auxiliary preferences cannot edit these tasks.
  // Avoid fetching the model catalog just for an unrelated plugin sheet.
  final settings = ref.watch(engineSettingsProvider).value;
  if (settings == null || !settings.served(_shared)) return const [];
  final tasks = ref.watch(currentModelCatalogProvider)?.auxiliarySlots;
  return [
    for (final task in tasks ?? const <AuxiliaryModelTask>[])
      if (rows.contains(task.rowId) && settings.served(task.settingsNs)) task,
  ];
});

/// These preferences do not change a conversation's model.
class AuxiliaryModelsPage extends ConsumerWidget {
  const AuxiliaryModelsPage({super.key, this.bundleName});
  final String? bundleName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(currentModelCatalogProvider);
    final async = ref.watch(engineSettingsProvider);
    final settings = async.value;
    final l10n = context.l10n;
    final tasks = bundleName == null ? catalog?.auxiliarySlots : ref.watch(bundleAuxiliaryTasksProvider(bundleName!));
    return AppPage.list(
      title: l10n.auxiliaryModels,
      children: [
        if (async.isLoading || ref.watch(modelCatalogProvider).isLoading)
          const Center(child: CircularProgressIndicator())
        else if (catalog?.auxiliarySlots == null || settings == null || !settings.served(_shared) || async.hasError)
          Center(
            child: TextButton(
              onPressed: () {
                ref.invalidate(modelCatalogProvider);
                ref.invalidate(engineSettingsProvider);
              },
              child: Text('${l10n.engineSettingsReadFailed} · ${l10n.commonRetry}'),
            ),
          )
        else ...[
          if (bundleName == null)
            _Preference(catalog: catalog!, settings: settings)
          else if (!tasks!.any((task) => settings.served(task.settingsNs)))
            Text(l10n.catalogSeatGone),
          for (final task in tasks!)
            if (settings.served(task.settingsNs)) _Preference(catalog: catalog!, settings: settings, task: task),
        ],
      ],
    );
  }
}

class _Preference extends ConsumerWidget {
  const _Preference({required this.catalog, required this.settings, this.task});

  final ModelCatalog catalog;
  final EngineSettings settings;
  final AuxiliaryModelTask? task;

  String get ns => task?.settingsNs ?? _shared;
  FieldRef get model => FieldRef(ns, const ['model']);
  FieldRef get effort => FieldRef(ns, const ['reasoningEffort']);

  Future<void> _choose(
    BuildContext context,
    WidgetRef ref,
    String title,
    List<(Object, String)> options,
    int selected, {
    bool level = false,
  }) async {
    final editor = ref.read(engineSettingsProvider.notifier).edit(settings);
    final index = await showChoiceSheet<int>(
      context,
      title: title,
      choices: [for (final (i, item) in options.indexed) Choice(i, item.$2)],
      selected: selected,
    );
    if (!context.mounted || index == null || index == selected) return;
    final l10n = context.l10n;
    if (!editor.active) return showBriefNotice(context, l10n.engineSettingsHostChanged);
    final current = ref.read(engineSettingsProvider).value;
    if (current?[ns]?.revision != settings[ns]?.revision || ref.read(currentModelCatalogProvider) != catalog) {
      return showBriefNotice(context, l10n.stateSettingsRefreshed);
    }
    final value = options[index].$1;
    final ok = await editor.write(
      ns,
      level
          ? [if (value == '') SettingsOp.unset(effort.path) else SettingsOp.set(effort.path, value)]
          : [SettingsOp.set(model.path, value), SettingsOp.unset(effort.path)],
      fields: [if (!level) model, effort],
    );
    if (context.mounted && !ok) {
      showBriefNotice(context, ref.read(engineSettingsProvider).value?.errorOf(effort) ?? l10n.commonSaveFailed);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final title = task?.label.resolve(l10n.localeName) ?? l10n.commonDefault;
    final saved = settings.valueOf(model) ?? task?.defaultModel ?? 'automatic';
    final options = <(Object, String)>[
      if (task == null)
        ('automatic', l10n.auxiliaryAutomatic)
      else ...[
        ('auxiliary', l10n.auxiliaryShared),
        ('primary', l10n.auxiliaryPrimary),
      ],
      for (final group in catalog.groups)
        for (final item in group.models) ({'provider': group.id, 'model': item.id}, '${item.name} · ${group.name}'),
    ];
    final selected = options.indexWhere((item) => jsonEquals(item.$1, saved));
    final target = saved == 'auxiliary' ? settings.valueOf(const FieldRef(_shared, ['model'])) ?? 'automatic' : saved;
    final route = switch (target) {
      'primary' => catalog.defaultSelection,
      'automatic' => catalog.auxiliaryUsesPrimary ? catalog.defaultSelection : catalog.auxiliaryAutomatic,
      _ => ModelSelection.fromJson(target),
    };
    final preview = findModel(catalog, route);
    final efforts = preview?.efforts ?? const <ReasoningEffort>[];
    final inherited = task?.defaultEffort == 'lowest'
        ? efforts.firstOrNull?.id
        : saved == 'auxiliary'
        ? settings.valueOf(const FieldRef(_shared, ['reasoningEffort']))
        : null;
    final defaultName = efforts.where((e) => e.id == inherited).firstOrNull?.name;
    final levels = <(Object, String)>[
      ('', defaultName == null ? l10n.commonDefault : '${l10n.commonDefault} · $defaultName'),
      for (final e in efforts) (e.id, e.name),
    ];
    final chosen = settings.valueOf(effort) ?? '';
    final level = levels.indexWhere((item) => item.$1 == chosen);
    final editable =
        settings.canWrite(ns) && !settings.isSaving(effort) && !schemaPathDisabled(settings[ns]!.schema, effort.path);
    final notice = switch (task?.notice) {
      'history' => l10n.auxiliaryHistory,
      'fullAccess' => l10n.auxiliaryAccess,
      'sessionLog' => l10n.auxiliarySessionLog,
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListPageCard(
            title: title,
            children: [
              ListPageRow(
                title: selected == -1
                    ? ModelSelection.fromJson(saved)?.toString() ?? l10n.engineNewChatDefaultsSelectionUnavailable
                    : options[selected].$2,
                titleMaxLines: 2,
                subtitle: saved is String ? preview?.name : null,
                onTap: editable && !schemaPathDisabled(settings[ns]!.schema, model.path)
                    ? () => _choose(context, ref, title, options, selected)
                    : null,
              ),
              if (efforts.isNotEmpty || chosen != '')
                ListPageRow(
                  title: l10n.engineFieldReasoningEffort,
                  value: level == -1 ? chosen.toString() : levels[level].$2,
                  onTap: editable
                      ? () => _choose(context, ref, l10n.engineFieldReasoningEffort, levels, level, level: true)
                      : null,
                ),
            ],
          ),
          if (notice != null) FeatureNote(notice),
        ],
      ),
    );
  }
}
