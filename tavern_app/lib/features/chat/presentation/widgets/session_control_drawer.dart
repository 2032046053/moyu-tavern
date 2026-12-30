import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/audio/character_tts_service.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/portrait_cache.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../../shared/widgets/theme_ambient_effects.dart';
import '../../../arcadia/presentation/arcadia_terminal_view.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../characters/data/mock_character_repository.dart';
import '../../../characters/domain/character.dart';
import '../../../characters/domain/portrait_media.dart';
import '../../../characters/presentation/widgets/portrait_import_sheet.dart';
import '../../../image_gen/presentation/image_gen_controller.dart';
import '../../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../../plugins/presentation/plugin_controller.dart';
import '../../../plugins/presentation/plugin_detail_sheet.dart';
import '../../../plugins/presentation/widgets/floating_plugin_overlay.dart';
import '../../../presets/presentation/preset_controller.dart';
import '../../../settings/presentation/custom_background_sheet.dart';
import '../../../settings/presentation/font_picker_sheet.dart';
import '../../../settings/presentation/model_switcher_sheet.dart';
import '../../../settings/presentation/rp_typography_studio.dart';
import '../../../settings/presentation/widgets/bubble_style_studio_sheet.dart';
import '../../../worldbook/domain/worldbook_package.dart';
import '../../../worldbook/presentation/worldbook_controller.dart';
import '../../../worldbook/presentation/widgets/worldbook_diagnostics_dialog.dart';
import '../../../worldbook/presentation/widgets/worldbook_editor_dialog.dart';
import '../../domain/chat_message.dart';
import '../chat_controller.dart';
import 'card_status_hud_sheet.dart';
import 'character_voice_sheet.dart';
import 'memory_vault_sheet.dart';
import 'right_dock_status_panel.dart';
import 'worldline_and_group_sheets.dart';

/// 右侧边缘呼出的毛玻璃「当前会话控制抽屉」
/// 无需退出聊天即可实时调整：视觉风格、立绘遮罩、毛玻璃强度、阅读模式、字号、
/// 以及「当前会话世界书」（支持单角色绑定多本世界书，并独立指定静态常驻区 / 动态按需触发区）
class SessionControlDrawer extends ConsumerWidget {
  const SessionControlDrawer({
    super.key,
    required this.character,
    this.live2dController,
    this.embedded = false,
    this.crystalTranslucent = false,
    this.onStartNewChat,
    this.onOpenWorldlines,
    this.cardStatusBundle,
    this.onSlashCommand,
    this.onRefreshCardStatus,
    this.onOpenFullCardStatus,
    this.onCycleInspectorWidth,
  });

  final CharacterCardModel character;
  final TavernLive2dController? live2dController;
  final bool embedded;
  /// 桌面端清透琉璃模式：降低右栏面板底色与模糊，让背后 16:9 横版大立绘清透显现
  final bool crystalTranslucent;
  final VoidCallback? onStartNewChat;
  final VoidCallback? onOpenWorldlines;
  /// 当前会话的角色卡状态栏数据包（用于右侧「工具箱 ↔ 状态栏」切换）
  final CardStatusBundle? cardStatusBundle;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onRefreshCardStatus;
  final VoidCallback? onOpenFullCardStatus;
  final VoidCallback? onCycleInspectorWidth;

  Future<WorldbookPackageModel> _resolveBoundBookForTools(
    WidgetRef ref,
    String userId,
    BoundWorldbookItem wb,
  ) async {
    final notifier = ref.read(worldbookLibraryProvider.notifier);
    final loaded = await notifier.loadBookDetail(wb.worldbookId);
    if (loaded != null) return loaded;
    final lib = ref.read(worldbookLibraryProvider);
    final allBooks = [
      ...(lib.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[]),
      ...lib.catalog,
    ];
    for (final b in allBooks) {
      if (b.id == wb.worldbookId) return b;
    }
    return WorldbookPackageModel(
      id: wb.worldbookId,
      title: wb.title,
      author: '旅人',
      summary: '',
      coverAsset: '',
      accentColor: character.accentColor,
      tags: const [],
      entries: const [],
      downloadsCount: 1,
      entriesLoaded: false,
      isOfficial: false,
      isPrivate: true,
      canEdit: true,
    );
  }

  Future<void> _openBoundWorldbookEditor(
    BuildContext context,
    WidgetRef ref,
    ChatSessionState session,
    BoundWorldbookItem wb, {
    String? focusEntryId,
  }) async {
    final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
    final book = await _resolveBoundBookForTools(ref, userId, wb);
    if (!context.mounted) return;
    final updated = await showWorldbookEditorDialog(
      context,
      book: book,
      userId: userId,
      chatId: session.remoteChatId,
      focusEntryId: focusEntryId,
    );
    if (updated != null && context.mounted) {
      await ref
          .read(chatSessionProvider(character.id).notifier)
          .refreshRemoteSession();
    }
  }

  Future<void> _openBoundWorldbookDiagnostics(
    BuildContext context,
    WidgetRef ref,
    ChatSessionState session,
    BoundWorldbookItem wb,
  ) async {
    final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
    final book = await _resolveBoundBookForTools(ref, userId, wb);
    if (!context.mounted) return;
    final depth = wb.scanDepth.clamp(1, 10);
    final recentSlice = session.messages.length > depth
        ? session.messages.sublist(session.messages.length - depth)
        : session.messages;
    final recentText = recentSlice
        .map((m) => m.content.trim())
        .where((t) => t.isNotEmpty)
        .join('\n');
    await showWorldbookDiagnosticsDialog(
      context,
      book: book,
      chatId: session.remoteChatId,
      initialScanText: recentText,
      initialLoadMode: wb.loadMode.apiValue,
      initialTokenBudget: wb.tokenBudget,
      initialScanDepth: wb.scanDepth,
      initialRecursive: wb.recursive,
      onEditEntry: (entryId) {
        if (!context.mounted) return;
        _openBoundWorldbookEditor(
          context,
          ref,
          session,
          wb,
          focusEntryId: entryId,
        );
      },
    );
  }

  Future<void> _choosePersona(BuildContext context, String chatId) async {
    final api = TavernApiClient.instance;
    final path = '/api/chats/$chatId';
    try {
      final data = await api.getJson('$path/personas');
      if (!context.mounted) return;
      final active = data['activeId'];
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('本会话玩家身份'),
          children: [
            ListTile(
              title: Text("账号默认 · ${data['defaultName']}"),
              trailing: active == null ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
            for (final p in (data['personas'] as List).whereType<Map>())
              ListTile(
                leading: (p['avatarUrl'] as String? ?? '').startsWith('https://')
                    ? CircleAvatar(backgroundImage: portraitNetworkImage(p['avatarUrl'] as String)) : null,
                title: Text(p['name'] as String),
                subtitle: Text(p['description'] as String, maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                trailing: active == p['id'] ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, p['id'] as String),
              ),
            ListTile(leading: const Icon(Icons.add), title: const Text('创建并使用新身份'),
                onTap: () => Navigator.pop(ctx, 'create')),
          ],
        ),
      );
      if (choice == null || !context.mounted) return;
      if (choice == 'create') {
        var name = '';
        var description = '';
        var avatar = '';
        var order = 100;
        var depth = -1;
        var global = false;
        final formKey = GlobalKey<FormState>();
        final save = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('新玩家身份'),
            content: SingleChildScrollView(child: Form(
              key: formKey,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextFormField(maxLength: 80, decoration: const InputDecoration(labelText: '名字'),
                    onChanged: (v) => name = v,
                    validator: (v) => (v ?? '').trim().isEmpty ? '请输入名字' : null),
                TextFormField(maxLength: 4000, minLines: 2, maxLines: 5,
                    decoration: const InputDecoration(labelText: '身份与经历'),
                    onChanged: (v) => description = v),
                TextFormField(decoration: const InputDecoration(labelText: '头像地址（可选）'),
                    maxLength: 512, onChanged: (v) => avatar = v.trim()),
                TextFormField(initialValue: '100', decoration: const InputDecoration(labelText: '排序（0–1000）'),
                    onChanged: (v) => order = int.tryParse(v) ?? -1,
                    validator: (_) => order < 0 || order > 1000 ? '请输入 0–1000' : null),
                TextFormField(initialValue: '-1', decoration: const InputDecoration(labelText: '注入深度（-1 跟随预设）'),
                    onChanged: (v) => depth = int.tryParse(v) ?? -2,
                    validator: (_) => depth < -1 || depth > 50 ? '请输入 -1–50' : null),
                StatefulBuilder(builder: (ctx, refresh) => CheckboxListTile(
                    title: const Text('设为账号默认身份'), value: global,
                    onChanged: (v) => refresh(() => global = v ?? false))),
              ]),
            )),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
              TextButton(onPressed: () {
                if (formKey.currentState!.validate()) Navigator.pop(ctx, true);
              }, child: const Text('保存并使用')),
            ],
          ),
        );
        if (save != true) return;
        await api.postJson('$path/personas', {'name': name, 'description': description, 'sortOrder': order, 'injectionDepth': depth, 'avatarUrl': avatar, 'globalDefault': global});
      } else {
        await api.putJson('$path/persona', {'personaId': choice.isEmpty ? null : choice});
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('本会话身份已更新')));
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _openMemory(BuildContext context, String chatId,
      {required bool preview, bool generate = false}) async {
    final api = TavernApiClient.instance;
    try {
      final data = generate
          ? await api.postJson('/api/chats/$chatId/memory/draft', {},
              timeout: const Duration(seconds: 150))
          : await api.getJson('/api/chats/by-character/${character.id}?preview=true');
      if (!context.mounted) return;
      if (preview) {
        final zones = data['zoneTokens'] as Map? ?? {};
        final messages = (data['messages'] as List).whereType<Map>();
        final activePreset = data['activePreset'] as Map?;
        final effSampling = data['effectiveSampling'] as Map?;
        final appliedPlugins =
            (data['appliedPlugins'] as List?)?.whereType<Map>().toList() ??
                const <Map>[];
        final vaultSummary = data['memoryVaultSummary'] as Map?;
        final hiddenMsgsCount = (data['hiddenMessagesCount'] as num?)?.toInt() ?? 0;
        final headerLines = <String>[
          "静态前缀 ${zones['prefix'] ?? 0} | 历史 ${zones['history'] ?? 0} | 动态 ${zones['dynamic'] ?? 0} Token | 归档 ${data['archivedCount'] ?? 0} 条${hiddenMsgsCount > 0 ? ' | 已压缩隐藏 $hiddenMsgsCount 楼' : ''}",
          if (vaultSummary != null)
            "记忆工坊：${vaultSummary['recallMode'] ?? 'hybrid'} 模式（纪要 ${vaultSummary['entryCount'] ?? 0} 条 / 本轮召回 ${vaultSummary['recalledCount'] ?? 0} 条${vaultSummary['compactContextEnabled'] == true ? ' · 紧凑窗口 ${vaultSummary['compactKeepRecentMessages'] ?? 10} 条' : ''}${((vaultSummary['reservePluginTokens'] as num?)?.toInt() ?? 0) > 0 ? ' · 插件预留 ${vaultSummary['reservePluginTokens']} tok' : ''}）",
          if (vaultSummary != null &&
              (vaultSummary['agentWorldbookMode'] ?? 'off') != 'off')
            "AI 语义世界书：${vaultSummary['agentWorldbookMode']}",
          if (activePreset != null &&
              (activePreset['name']?.toString().trim().isNotEmpty ?? false))
            "生效预设：${activePreset['name']}",
          if (effSampling != null)
            () {
              final parts = <String>[
                if (effSampling['temperature'] != null)
                  "T=${effSampling['temperature']}",
                if (effSampling['top_p'] != null)
                  "top_p=${effSampling['top_p']}",
                if (effSampling['max_tokens'] != null)
                  "max=${effSampling['max_tokens']}",
                if ((effSampling['thinking_mode'] ?? 'follow') != 'follow')
                  "思考=${effSampling['thinking_mode']}${(effSampling['reasoning_effort']?.toString().isNotEmpty ?? false) ? '(${effSampling['reasoning_effort']})' : ''}",
                if (effSampling['thinkingBudget'] != null)
                  "思考预算=${effSampling['thinkingBudget']}",
                if (effSampling['has_prefill'] == true) '尾部预填充已激活',
                if (effSampling['anti_truncation'] == true) '抗截断已开启',
                if (((effSampling['regex_count'] as num?)?.toInt() ?? 0) > 0)
                  "正则 ${effSampling['regex_count']} 条",
                if (((effSampling['ny_bagu_count'] as num?)?.toInt() ?? 0) > 0)
                  '去八股已启用',
              ];
              return parts.isEmpty ? '' : "生效参数：${parts.join(' | ')}";
            }(),
          if (appliedPlugins.isNotEmpty)
            "生效插件（${appliedPlugins.length}）：\n${appliedPlugins.map((p) => "  - ${p['name']}：${p['summary']}").join('\n')}",
        ].where((s) => s.isNotEmpty).join('\n');
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('当前上下文 | 约 ${data['estimatedTokens']} Token'),
            content: SingleChildScrollView(
              child: SelectableText(
                "$headerLines\n\n" +
                    messages
                        .map((m) => "${m['role']}\n${m['content']}")
                        .join('\n\n'),
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'))],
          ),
        );
        return;
      }
      var note = data['note'] as String? ?? '';
      final edited = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(generate ? '审阅模型生成的记忆草稿' : '本会话剧情记忆'),
          content: TextFormField(initialValue: note, minLines: 3, maxLines: 8,
              maxLength: 4000, onChanged: (value) => note = value,
              decoration: const InputDecoration(hintText: '记录约定、人物关系或未解的伏笔')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(ctx, note), child: const Text('保存')),
          ],
        ),
      );
      if (edited == null) return;
      await api.putJson('/api/chats/$chatId/memory', {
        'note': edited, 'expectedVersion': data['version'],
      });
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('剧情记忆已保存，将用于接下来的回复')));
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _memoryOptions(BuildContext context, String chatId) async {
    final api = TavernApiClient.instance;
    try {
      final data = await api.getJson('/api/chats/by-character/${character.id}?preview=true');
      if (!context.mounted) return;
      final opts = Map<String, dynamic>.from(data['memoryOptions'] as Map);
      final form = GlobalKey<FormState>();
      final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('自动记忆设置'),
        content: SingleChildScrollView(child: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final field in [('activeWindow','活动消息数',4,200),('chunkSize','归档分块条数',2,100),('keepStatus','保留状态条数',0,40)])
            TextFormField(initialValue: opts[field.$1].toString(), keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: field.$2),
                validator: (v) {
                  final n = int.tryParse(v ?? '');
                  return n == null || n < field.$3 || n > field.$4 ? '范围 ${field.$3}–${field.$4}' : null;
                }, onSaved: (v) => opts[field.$1] = int.parse(v!)),
          TextFormField(initialValue: (opts['regexRules'] as List? ?? []).join('\n'), maxLines: 4,
              decoration: const InputDecoration(labelText: '角色历史清理规则（每行 /表达式/g）'),
              onSaved: (v) => opts['regexRules'] = (v ?? '').split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList()),
          StatefulBuilder(builder: (ctx, refresh) => SwitchListTile(title: const Text('用当前模型自动合并摘要'),
              subtitle: const Text('开启后按模型用量计费'), value: opts['autoSummarize'] == true,
              onChanged: (v) => refresh(() => opts['autoSummarize'] = v))),
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () {
            if (form.currentState!.validate()) { form.currentState!.save(); Navigator.pop(ctx, true); }
          }, child: const Text('保存'))],
      ));
      if (saved == true) await api.putJson('/api/chats/$chatId/memory/options', opts);
    } catch (error) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _openBindWorldbookSheet(
    BuildContext context,
    WidgetRef ref,
    ChatSessionState session,
  ) async {
    final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
    var ownedBooks =
        List<WorldbookPackageModel>.from(
          ref.read(worldbookLibraryProvider).booksForUser(userId),
        );
    final alreadyBoundIds =
        session.boundWorldbooks.map((b) => b.worldbookId).toSet();
    final selectedIds = <String>{...alreadyBoundIds};
    var defaultMode = WorldbookLoadMode.hybrid;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = ctx.tavernTokens;
            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
              ),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '为「${character.name}」绑定世界书',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '同一角色可同时多选绑定多本世界书',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () async {
                              Navigator.pop(sheetCtx);
                              await context.push(
                                '/import-worldbook?characterId=${character.id}',
                              );
                              if (context.mounted) {
                                ref
                                    .read(chatSessionProvider(character.id)
                                        .notifier)
                                    .refreshRemoteSession();
                              }
                            },
                            icon: const Icon(Icons.upload_file_rounded,
                                size: 16),
                            label: const Text('导入 JSON'),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Row(
                        children: [
                          Text(
                            '新绑定默认分区：',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: WorldbookLoadMode.values.map((m) {
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(
                                        m.label,
                                        style: const TextStyle(fontSize: 12.6),
                                      ),
                                      selected: defaultMode == m,
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) =>
                                          setSheetState(() => defaultMode = m),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 18),
                    if (ownedBooks.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                        child: Column(
                          children: [
                            Text(
                              '你的书架还没有可用的世界书',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '可点击右上角「导入 JSON」导入 SillyTavern 世界书，或先在首页「世界书库」免费领取。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: ownedBooks.length,
                          itemBuilder: (context, index) {
                            final book = ownedBooks[index];
                            final checked = selectedIds.contains(book.id);
                            return ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              leading: Checkbox(
                                value: checked,
                                activeColor: character.accentColor,
                                onChanged: (val) {
                                  setSheetState(() {
                                    if (val == true) {
                                      selectedIds.add(book.id);
                                    } else {
                                      selectedIds.remove(book.id);
                                    }
                                  });
                                },
                              ),
                              title: Text(
                                book.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                              subtitle: Text(
                                '${book.isPrivate ? "个人导入" : "书库领取"} | 静态常驻 ${book.constantCount} 条 | 动态触发 ${book.selectiveCount} 条',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              trailing: IconButton(
                                key: Key('drawer_worldbook_delete_${book.id}'),
                                tooltip: book.isPrivate
                                    ? '删除此私有世界书'
                                    : '从账号书库移出',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: Colors.redAccent.withOpacityCompat(0.85),
                                ),
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                    context: ctx,
                                    builder: (dCtx) => AlertDialog(
                                      title: Text(
                                        book.isPrivate
                                            ? '删除世界书《${book.title}》？'
                                            : '移出世界书《${book.title}》？',
                                      ),
                                      content: Text(
                                        book.isPrivate
                                            ? '此世界书为你的个人导入设定集，删除后将彻底移除并自动解绑，且无法恢复。'
                                            : '将从你的账号书库移出并自动解绑，需要时可重新在世界书库免费领取。',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(dCtx, false),
                                          child: const Text('取消'),
                                        ),
                                        FilledButton(
                                          style: FilledButton.styleFrom(
                                            backgroundColor: Colors.redAccent,
                                            foregroundColor: Colors.white,
                                          ),
                                          onPressed: () =>
                                              Navigator.pop(dCtx, true),
                                          child: Text(
                                            book.isPrivate ? '确认删除' : '确认移出',
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true) return;
                                  try {
                                    final deletedPermanently = await ref
                                        .read(worldbookLibraryProvider.notifier)
                                        .removePersonalWorldbook(
                                          userId: userId,
                                          bookId: book.id,
                                        );
                                    if (alreadyBoundIds.contains(book.id)) {
                                      await ref
                                          .read(
                                            chatSessionProvider(character.id)
                                                .notifier,
                                          )
                                          .unbindWorldbook(book.id);
                                      alreadyBoundIds.remove(book.id);
                                    }
                                    if (!ctx.mounted) return;
                                    setSheetState(() {
                                      selectedIds.remove(book.id);
                                      ownedBooks = ownedBooks
                                          .where((b) => b.id != book.id)
                                          .toList();
                                    });
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            deletedPermanently
                                                ? '已彻底删除世界书《${book.title}》'
                                                : '已从账号书库移出《${book.title}》',
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(content: Text('删除失败：$e')),
                                      );
                                    }
                                  }
                                },
                              ),
                              onTap: () {
                                setSheetState(() {
                                  if (checked) {
                                    selectedIds.remove(book.id);
                                  } else {
                                    selectedIds.add(book.id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                      ),
                    if (ownedBooks.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () async {
                              final ctrl = ref.read(
                                chatSessionProvider(character.id).notifier,
                              );
                              // 1. 先解绑取消勾选的
                              for (final existing in session.boundWorldbooks) {
                                if (!selectedIds
                                    .contains(existing.worldbookId)) {
                                  await ctrl
                                      .unbindWorldbook(existing.worldbookId);
                                }
                              }
                              // 2. 再绑定新增勾选的
                              final toAdd = ownedBooks
                                  .where((b) =>
                                      selectedIds.contains(b.id) &&
                                      !alreadyBoundIds.contains(b.id))
                                  .toList();
                              if (toAdd.isNotEmpty) {
                                await ctrl.bindWorldbooks(
                                  toAdd,
                                  defaultMode: defaultMode,
                                );
                              }
                              if (sheetCtx.mounted) {
                                Navigator.pop(sheetCtx);
                              }
                            },
                            child: Text(
                              '确认绑定 (${selectedIds.length} 本世界书)',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  static String _formatTokenCount(int tokens) {
    if (tokens >= 1000000) {
      final m = tokens / 1048576.0;
      if ((m - m.round()).abs() < 0.08) return '${m.round()}M';
      return '${m.toStringAsFixed(1)}M';
    }
    if (tokens >= 10000) {
      final k = tokens / 1024.0;
      if (tokens == 200000) return '200K';
      if ((k - k.round()).abs() < 0.5) return '${k.round()}K';
      return '${(tokens / 1000.0).round()}K';
    }
    if (tokens >= 1000) {
      return '${(tokens / 1000.0).toStringAsFixed(1)}K';
    }
    return '$tokens';
  }

  static const List<({String label, int value})> _contextPresets = [
    (label: '自动', value: 0),
    (label: '32K', value: 32768),
    (label: '128K', value: 131072),
    (label: '200K', value: 200000),
    (label: '512K', value: 524288),
    (label: '1M', value: 1048576),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final session = ref.watch(chatSessionProvider(character.id));
    final sessionNotifier = ref.read(chatSessionProvider(character.id).notifier);

    final tokenRatio =
        (session.contextTokensUsed / session.contextTokensLimit).clamp(0.0, 1.0);
    final dockPlugins = ref.watch(pluginCenterProvider).plugins;
    final statusSources = collectRightDockStatusSources(
      dockPlugins,
      cardStatusBundle,
    );
    final hasStatusDock = statusSources.isNotEmpty;
    final dockMode = hasStatusDock
        ? ref.watch(rightDockModeProvider)
        : RightDockTabMode.tools;

    final Widget toolsListView = ListView(
          padding: EdgeInsets.fromLTRB(
            18,
            hasStatusDock ? 10 : 16,
            18,
            28,
          ),
            children: [
              // 顶部角色概要
              Row(
                children: [
                  TavernUserAvatar(
                    source: character.avatarMediaSource,
                    portraitType: character.effectivePortraitType,
                    portraitMeta: character.portraitMeta,
                    useDefaultUserAvatarFallback: false,
                    fallbackText: character.name,
                    accentColor: character.accentColor,
                    radius: 21,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          character.name,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          character.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (character.isCustom)
                    IconButton(
                      tooltip: '二次编辑角色书',
                      icon: Icon(
                        Icons.edit_note_rounded,
                        color: character.accentColor,
                      ),
                      onPressed: () {
                        if (!embedded) Navigator.pop(context);
                        context.push('/create-tavern?edit=${character.id}');
                      },
                    ),
                ],
              ),

              const SizedBox(height: 12),

              // 同卡开启新聊天 + 历史对话快捷操作栏
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      key: const Key('drawer_start_new_chat_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: readableRightDockAccent(
                          character.accentColor,
                          tokens.isDark,
                        ).withOpacityCompat(
                          tokens.isDark ? 0.22 : 0.14,
                        ),
                        foregroundColor: readableRightDockAccent(
                          character.accentColor,
                          tokens.isDark,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        minimumSize: const Size(0, 38),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: session.isGenerating
                          ? null
                          : () async {
                              if (onStartNewChat != null) {
                                if (!embedded) Navigator.pop(context);
                                onStartNewChat!();
                                return;
                              }
                              final openings = <String>[
                                character.openingMessage,
                                ...character.alternateGreetings
                                    .where((e) => e.trim().isNotEmpty),
                              ];
                              final choice = await showStartNewChatDialog(
                                context,
                                characterName: character.name,
                                accentColor: character.accentColor,
                                openingGreetings: openings,
                                currentMessageCount: session.messages.length,
                              );
                              if (choice == null || !context.mounted) return;
                              final ok = await sessionNotifier.startNewChat(
                                title: choice.title,
                                archiveCurrent: choice.archiveCurrent,
                                openingBranchIndex: choice.openingBranchIndex,
                              );
                              if (!context.mounted) return;
                              if (ok) {
                                if (!embedded) Navigator.pop(context);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      choice.archiveCurrent
                                          ? '已开启新聊天，原对话已自动归档至「历史对话 / 世界线」'
                                          : '已清空当前对话并从开场白重新开始',
                                    ),
                                  ),
                                );
                              }
                            },
                      icon: const Icon(Icons.add_comment_outlined, size: 16),
                      label: const Text(
                        '开启新聊天',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  if (onOpenWorldlines != null) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('drawer_open_worldlines_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.primaryText,
                          side: BorderSide(color: tokens.glassBorder),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
                          minimumSize: const Size(0, 38),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () {
                          if (!embedded) Navigator.pop(context);
                          onOpenWorldlines!();
                        },
                        icon: Icon(
                          Icons.history_rounded,
                          size: 16,
                          color: tokens.secondaryText,
                        ),
                        label: const Text(
                          '历史对话',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.6,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),

              const SizedBox(height: 16),

              // 1. 风格偏好切换（高定双色微光宝石色卡，按账号性别隔开展示专属主题）
              const _SectionTitle(title: '视觉风格偏好'),
              const SizedBox(height: 9),
              Wrap(
                spacing: 7.5,
                runSpacing: 7.5,
                children: TavernThemePreset.values.where((preset) {
                  final g = ref.read(authControllerProvider).user?.gender ?? '';
                  if (g == 'female') return preset.isHusbandTheme;
                  if (g == 'male') return !preset.isHusbandTheme;
                  return true;
                }).map((preset) {
                  return DesktopThemePaletteChip(
                    preset: preset,
                    selected: prefs.preset == preset,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      prefsNotifier.setPreset(preset);
                    },
                  );
                }).toList(),
              ),

              const SizedBox(height: 16),

              // 2. 阅读排版模式
              const _SectionTitle(title: '阅读排版模式'),
              const SizedBox(height: 8),
              SegmentedButton<ReadingMode>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 6),
                  ),
                ),
                segments: const [
                  ButtonSegment(
                    value: ReadingMode.immersive,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('沉浸')),
                    icon: Icon(Icons.auto_stories_outlined, size: 15),
                  ),
                  ButtonSegment(
                    value: ReadingMode.bubble,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('气泡')),
                    icon: Icon(Icons.chat_bubble_outline_rounded, size: 15),
                  ),
                  ButtonSegment(
                    value: ReadingMode.galgame,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('Gal')),
                    icon: Icon(Icons.theater_comedy_outlined, size: 15),
                  ),
                ],
                selected: {prefs.readingMode},
                onSelectionChanged: (set) =>
                    prefsNotifier.setReadingMode(set.first),
              ),

              const SizedBox(height: 14),

              // 角色情感配音与专属声线工坊（支持自动朗读开关、10 大二次元声线原型与演戏风格调校）
              Consumer(
                builder: (context, innerRef, _) {
                  final voiceState = innerRef.watch(characterVoiceProvider);
                  final voiceCtrl =
                      innerRef.read(characterVoiceProvider.notifier);
                  final effVoice = character.effectiveVoiceConfig;
                  final presetLabel =
                      VoicePresetOption.byId(effVoice.voicePresetId).label;
                  return Material(
                    key: const Key('drawer_character_voice_card'),
                    color: tokens.surfaceGlass,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                      side: BorderSide(
                        color: voiceState.autoSpeakReplies
                            ? character.accentColor.withOpacityCompat(0.55)
                            : tokens.glassBorder,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              if (!embedded) Navigator.pop(context);
                              showCharacterVoiceStudioSheet(
                                context,
                                innerRef,
                                character: character,
                              );
                            },
                            child: Row(
                              children: [
                                Icon(
                                  Icons.record_voice_over_rounded,
                                  size: 18,
                                  color: character.accentColor,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '角色情感配音与声线',
                                        style: TextStyle(
                                          fontSize: 13.2,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Text(
                                        '$presetLabel · ${voiceState.preferredReadMode.shortLabel}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: tokens.secondaryText,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Divider(
                            height: 1,
                            color: tokens.glassBorder.withOpacityCompat(0.65),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '回复完自动朗读台词',
                                  style: TextStyle(
                                    fontSize: 12.6,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              Transform.scale(
                                scale: 0.82,
                                alignment: Alignment.centerRight,
                                child: Switch.adaptive(
                                  value: voiceState.autoSpeakReplies,
                                  activeThumbColor: character.accentColor,
                                  onChanged: voiceCtrl.setAutoSpeakReplies,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              const SizedBox(height: 10),

              // 剧情插画与生图提示词工坊入口（含每轮自动配图快捷开关与角色外貌锚点词）
              Consumer(
                builder: (ctx, drawerRef, _) {
                  final imgState = drawerRef.watch(imageGenControllerProvider);
                  final imgCfg = imgState.config;
                  final modeLabel = imgCfg.promptWriterMode == 'inline_tag'
                      ? '隐藏 <img_prompt> 标签模式'
                      : '独立画师写词模式';
                  final chanLabel = imgCfg.channelMode == 'official'
                      ? (imgState.activeOfficialModel != null
                          ? '官方 ${imgState.activeOfficialModel!.displayName}'
                          : '官方生图通道')
                      : '自带 API (${imgCfg.customProvider})';
                  return Material(
                    color: tokens.surfaceGlass,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                      side: BorderSide(
                        color: imgCfg.autoGenerate
                            ? character.accentColor.withOpacityCompat(0.55)
                            : tokens.glassBorder,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Column(
                        children: [
                          InkWell(
                            key: const Key('drawer_image_gen_studio_tile'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              final hostCtx =
                                  Scaffold.maybeOf(context)?.context ?? context;
                              if (!embedded) Navigator.pop(context);
                              showImageGenSettingsSheet(
                                hostCtx,
                                characterId: character.id,
                                characterName: character.name,
                              );
                            },
                            child: Row(
                              children: [
                                Icon(
                                  Icons.palette_rounded,
                                  size: 17,
                                  color: character.accentColor,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '剧情插画与生图工坊',
                                        style: TextStyle(
                                          fontSize: 12.6,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Text(
                                        '$modeLabel · $chanLabel',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.8,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 17,
                                  color: tokens.secondaryText,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '每轮回复自动写词配图',
                                  style: TextStyle(
                                    fontSize: 11.4,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              Transform.scale(
                                scale: 0.82,
                                alignment: Alignment.centerRight,
                                child: Switch.adaptive(
                                  value: imgCfg.autoGenerate,
                                  activeThumbColor: character.accentColor,
                                  onChanged: (v) async {
                                    try {
                                      await drawerRef
                                          .read(
                                            imageGenControllerProvider.notifier,
                                          )
                                          .saveConfig({'autoGenerate': v});
                                    } catch (e) {
                                      if (ctx.mounted) {
                                        ScaffoldMessenger.maybeOf(ctx)
                                            ?.showSnackBar(
                                          SnackBar(
                                            content: Text('切换自动配图失败：$e'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              const SizedBox(height: 10),

              // 自定义聊天背景入口（支持静态图 / 动态 WebP / GIF / MP4 / Live2D）
              InkWell(
                borderRadius: BorderRadius.circular(13),
                onTap: () {
                  if (!embedded) Navigator.pop(context);
                  showCustomBackgroundSheet(
                    context,
                    characterId: character.id,
                    characterName: character.name,
                    initialScope: CustomBackgroundScope.characterChat,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surfaceGlass,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: tokens.glassBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.wallpaper_rounded,
                        size: 18,
                        color: character.accentColor,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '自定义聊天背景',
                              style: TextStyle(
                                fontSize: 13.8,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              prefs.resolveChatBackground(character.id) != null
                                  ? '已启用自定义背景 · 点击更换或恢复默认'
                                  : '支持动态 WebP / GIF / MP4 / Live2D 或壁纸',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.2,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: tokens.secondaryText,
                      ),
                    ],
                  ),
                ),
              ),

              if (character.isCustom) ...[
                const SizedBox(height: 10),
                InkWell(
                  borderRadius: BorderRadius.circular(13),
                  onTap: () async {
                    final imported = await showPortraitImportSheet(
                      context,
                      initialUrl: character.portraitAssetOrUrl,
                      initialType: character.effectivePortraitType,
                      initialMeta: character.portraitMeta,
                      title: '更换「${character.name}」立绘 / Live2D',
                    );
                    if (imported == null || !context.mounted) return;
                    try {
                      await ref
                          .read(characterListProvider.notifier)
                          .updateCharacterPortrait(
                            character.id,
                            portraitUrl: imported.portraitUrl,
                            portraitType: imported.portraitType,
                            portraitMeta: imported.portraitMeta,
                          );
                      unawaited(
                        ref
                            .read(imageGenControllerProvider.notifier)
                            .refreshConfig(characterId: character.id),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已更新角色动态立绘')),
                        );
                      }
                    } catch (error) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('立绘更新失败：$error')),
                        );
                      }
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_motion_rounded,
                          size: 18,
                          color: character.accentColor,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '导入动态立绘 / Live2D',
                                style: TextStyle(
                                  fontSize: 13.8,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                character.dynamicBadgeLabel != null
                                    ? '当前：${character.dynamicBadgeLabel} · 点击更换或调校'
                                    : '支持循环 WebP / GIF / MP4 与 .moc3 模型',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: tokens.secondaryText,
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              if (live2dController != null &&
                  (character.effectivePortraitType == PortraitMediaType.live2d ||
                      PortraitMediaTypeExt.inferFromUrl(
                              prefs.resolveChatBackground(character.id)) ==
                          PortraitMediaType.live2d)) ...[
                const SizedBox(height: 12),
                _Live2dStageControlCard(
                  character: character,
                  controller: live2dController!,
                ),
              ],

              const SizedBox(height: 14),

              // 2.8 三端统一阅读与界面字体快切（内置常用款 + 一键打开完整 10 款字体工坊）
              TavernFontQuickSection(accentColor: character.accentColor),

              const SizedBox(height: 12),

              // 2.9 正文 / 人物对话 / 内心旁白 三元完全独立排版与配色入口
              RpTypographyQuickCard(accentColor: character.accentColor),

              const SizedBox(height: 12),

              // 2.95 自己/角色消息气泡与 0% 透明立绘背景定制工坊
              ChatBubbleStyleQuickCard(
                accentColor: character.accentColor,
                previewPortraitSource: character.verticalPortraitSource,
              ),

              const SizedBox(height: 14),

              // 3. 细节微调滑块与视觉氛围开关（全主题、Web / Windows / 移动端侧边栏完全统一展示）
              _SliderRow(
                label: '正文字号',
                valueText: prefs.fontSize.toStringAsFixed(1),
                value: prefs.fontSize.clamp(12.0, 24.0),
                min: 12.0,
                max: 24.0,
                accentColor: character.accentColor,
                onChanged: prefsNotifier.setFontSize,
              ),
              _SliderRow(
                label: '聊天舞台底纱（0%直看立绘）',
                valueText: prefs.chatStageOpacity <= 0.02
                    ? '0% 纯透'
                    : '${(prefs.chatStageOpacity * 100).round()}%',
                value: prefs.chatStageOpacity.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                accentColor: character.accentColor,
                onChanged: prefsNotifier.setChatStageOpacity,
              ),
              _SliderRow(
                label: '背景遮罩浓度（可拉至0%）',
                valueText: prefs.backdropDim <= 0.01
                    ? '0% 原画'
                    : '${(prefs.backdropDim * 100).round()}%',
                value: prefs.backdropDim.clamp(0.0, 0.85),
                min: 0.0,
                max: 0.85,
                accentColor: character.accentColor,
                onChanged: prefsNotifier.setBackdropDim,
              ),
              _SliderRow(
                label: '毛玻璃模糊度',
                valueText: prefs.glassBlur.toStringAsFixed(0),
                value: prefs.glassBlur.clamp(0.0, 28.0),
                min: 0.0,
                max: 28.0,
                accentColor: character.accentColor,
                onChanged: prefsNotifier.setGlassBlur,
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    '氛围特效',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      alignment: WrapAlignment.end,
                      children: AmbientEffectLevel.values.map((lv) {
                        final sel = prefs.effectLevel == lv;
                        return ChoiceChip(
                          label: Text(
                            lv.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                              color: sel ? Colors.white : tokens.primaryText,
                            ),
                          ),
                          selected: sel,
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          selectedColor: character.accentColor,
                          onSelected: (_) => prefsNotifier.setEffectLevel(lv),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                activeThumbColor: character.accentColor,
                title: Text(
                  '静态立绘 2.5D 微呼吸',
                  style: TextStyle(
                    fontSize: 13.2,
                    color: tokens.primaryText,
                  ),
                ),
                value: prefs.portraitBreathing,
                onChanged: prefsNotifier.setPortraitBreathing,
              ),
              SwitchListTile.adaptive(
                key: const Key('drawer_cinematic_reveal_switch'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  '静谧赏画·成文浮现',
                  style: TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '生成时隐去文字赏立绘，生成完毕优雅浮现',
                  style: TextStyle(
                    fontSize: 11.4,
                    color: tokens.secondaryText,
                  ),
                ),
                value: prefs.cinematicRevealGeneration,
                onChanged: prefsNotifier.setCinematicRevealGeneration,
              ),
              SwitchListTile.adaptive(
                key: const Key('drawer_enable_affinity_switch'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                activeThumbColor: character.accentColor,
                title: Text(
                  '角色好感度系统',
                  style: TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '开启后显示羁绊好感条并在提示词中追踪好感；纯剧情/世界观卡可停用',
                  style: TextStyle(
                    fontSize: 11.4,
                    color: tokens.secondaryText,
                  ),
                ),
                value: session.enableAffinity,
                onChanged: (v) => sessionNotifier.setEnableAffinity(v),
              ),

              const Divider(height: 28),

              // 原生「阿卡狄亚终端」一等入口（无需先发消息、无需额外装插件，全场景一键直达）
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xFFF472B6).withOpacityCompat(
                        tokens.isDark ? 0.22 : 0.14,
                      ),
                      const Color(0xFFF59E0B).withOpacityCompat(
                        tokens.isDark ? 0.12 : 0.08,
                      ),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFFF472B6).withOpacityCompat(0.45),
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: const Key('drawer_open_arcadia_terminal_btn'),
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      unawaited(
                        showArcadiaTerminalDialog(
                          context,
                          characterId: character.id,
                          accentColor: character.accentColor,
                          onStateChanged: () => unawaited(
                            ref
                                .read(chatSessionProvider(character.id).notifier)
                                .refreshRemoteSession(),
                          ),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.explore_outlined,
                            color: Color(0xFFF472B6),
                            size: 21,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '阿卡狄亚终端 · 万界工坊与物品系统',
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '人物背包 · 兑换中心 · 万界频道 · 实时跟随上游更新',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right_rounded,
                            color: Color(0xFFF472B6),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              if (session.remoteChatId != null) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () async {
                      final changed = await showMemoryVaultSheet(
                        context,
                        chatId: session.remoteChatId!,
                        characterName: character.name,
                        accentColor: character.accentColor,
                      );
                      if (changed && context.mounted) {
                        await ref
                            .read(chatSessionProvider(character.id).notifier)
                            .refreshRemoteSession();
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: character.accentColor
                            .withOpacityCompat(tokens.isDark ? 0.14 : 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: character.accentColor.withOpacityCompat(0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_motion_rounded,
                            color: character.accentColor,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '记忆工坊 · 上下文压缩 · 语义世界书',
                                  style: TextStyle(
                                    fontSize: 13.4,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '五种召回模式 · 一键压缩旧楼适配导演插件 · AI 语义触发',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: character.accentColor,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                ListTile(leading: const Icon(Icons.badge_outlined),
                    title: const Text('玩家身份'),
                    onTap: () => _choosePersona(context, session.remoteChatId!)),
                ListTile(leading: const Icon(Icons.menu_book_outlined),
                    title: const Text('剧情记忆'),
                    onTap: () => _openMemory(context, session.remoteChatId!, preview: false)),
                ListTile(leading: const Icon(Icons.auto_stories_outlined),
                    title: const Text('用当前模型生成记忆草稿'),
                    subtitle: const Text('使用最近对话，按当前模型计费，审阅后保存'),
                    onTap: () => _openMemory(context, session.remoteChatId!, preview: false, generate: true)),
                ListTile(leading: const Icon(Icons.tune), title: const Text('自动记忆设置'),
                    onTap: () => _memoryOptions(context, session.remoteChatId!)),
                ListTile(leading: const Icon(Icons.history), title: const Text('查看最近上游请求体'),
                    onTap: () async {
                      try {
                        final payload = await TavernApiClient.instance.getJson('/api/chats/${session.remoteChatId}/last-payload');
                        if (!context.mounted) return;
                        await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
                          title: const Text('最近上游请求体'), content: SingleChildScrollView(child: SelectableText(
                              payload.isEmpty ? '暂无真实模型请求记录' : const JsonEncoder.withIndent('  ').convert(payload))),
                          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
                        ));
                      } catch (error) {
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
                      }
                    }),
                ListTile(leading: const Icon(Icons.subject),
                    title: const Text('预览当前上下文'),
                    onTap: () => _openMemory(context, session.remoteChatId!, preview: true)),
              ],
              if (session.lastBilling.isNotEmpty)
                ListTile(title: const Text('最近一次回复结算'), subtitle: Text(session.lastBilling)),
              // 4. 当前上下文 Token 占用（自动跟随模型上限，或手动切换 32K~1M）
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const _SectionTitle(title: '上下文预算'),
                  Text(
                    '${_formatTokenCount(session.contextTokensUsed)} / ${_formatTokenCount(session.contextTokensLimit)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      session.autoContextLimit
                          ? '自动匹配：${session.activeModelName} (${_formatTokenCount(session.modelContextLimit)})'
                          : '手动上限：${_formatTokenCount(session.contextTokensLimit)}（模型支持 ${_formatTokenCount(session.modelContextLimit)}）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => showModelSwitcherSheet(
                      context,
                      ref,
                      characterId: character.id,
                      currentModel: session.activeModelName,
                      saveImmediately: true,
                    ),
                    child: const Text(
                      '切换模型',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: tokenRatio,
                  minHeight: 6,
                  backgroundColor: tokens.glassBorder,
                  valueColor: AlwaysStoppedAnimation<Color>(character.accentColor),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _contextPresets.map((item) {
                  final selected = item.value == 0
                      ? session.autoContextLimit
                      : (!session.autoContextLimit &&
                          session.contextTokensLimit == item.value);
                  return ChoiceChip(
                    label: Text(
                      item.value == 0
                          ? '自动(${_formatTokenCount(session.modelContextLimit)})'
                          : item.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w400,
                        color: selected
                            ? tokens.primaryText
                            : tokens.secondaryText,
                      ),
                    ),
                    selected: selected,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    selectedColor:
                        character.accentColor.withOpacityCompat(0.24),
                    onSelected: (_) =>
                        sessionNotifier.setContextLimitTokens(item.value),
                  );
                }).toList(),
              ),

              const SizedBox(height: 14),

              // 5. 提示词预设 (Chat Completion Preset)
              Row(
                children: [
                  const Expanded(child: _SectionTitle(title: '提示词预设 (Preset)')),
                  const SizedBox(width: 6),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      if (!embedded) Navigator.pop(context);
                      context.push(
                        '/presets?characterId=${character.id}&presetId=${session.presetId}',
                      );
                    },
                    icon: const Icon(Icons.tune_rounded, size: 14),
                    label: const Text(
                      '编排与参数',
                      style: TextStyle(fontSize: 12.6),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 第三方扩展插件快捷管理条（零遮挡直达已装插件沙盒与安装中心）
              Builder(
                builder: (ctx) {
                  final pluginState = ref.watch(pluginCenterProvider);
                  final activePlugins =
                      pluginState.plugins.where((p) => p.isEnabled).toList();
                  final overridePlugins = activePlugins
                      .where((p) => p.hooks.requestOverrides.hasActiveOverrides)
                      .toList();
                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.extension_rounded,
                              size: 15,
                              color: character.accentColor,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                activePlugins.isEmpty
                                    ? '第三方扩展插件（ST 兼容）'
                                    : '已启用 ${activePlugins.length} 个扩展插件',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.4,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            TextButton(
                              key: const Key('drawer_open_plugins_btn'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                if (!embedded) Navigator.pop(context);
                                context.push('/plugins?characterId=${character.id}');
                              },
                              child: const Text(
                                '插件中心',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                        if (overridePlugins.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Text(
                            '提示：${overridePlugins.map((e) => e.name).take(2).join('、')} 正在接管部分请求参数，可在插件详情开启「尊重酒馆原生参数」避免冲突',
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.35,
                              color: Colors.amber.shade700,
                            ),
                          ),
                        ],
                        if (activePlugins.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: activePlugins.take(6).map((p) {
                              return GestureDetector(
                                onLongPress: () => showPluginDetailDialog(
                                  context,
                                  plugin: p,
                                  activeCharacterId: character.id,
                                ),
                                child: ActionChip(
                                  tooltip: p.hasSandboxUi
                                      ? '轻点在聊天室展开悬浮窗（长按查看插件设置）'
                                      : '查看或调整插件规则',
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  avatar: Icon(
                                    p.hasSandboxUi
                                        ? Icons.picture_in_picture_alt_rounded
                                        : Icons.tune_rounded,
                                    size: 13,
                                    color: character.accentColor,
                                  ),
                                  label: Text(
                                    p.name,
                                    style: const TextStyle(fontSize: 11.6),
                                  ),
                                  onPressed: () {
                                    if (p.hasSandboxUi) {
                                      ref
                                          .read(floatingPluginProvider.notifier)
                                          .openPlugin(p.id);
                                      if (!embedded) {
                                        Navigator.pop(context);
                                      }
                                    } else {
                                      showPluginDetailDialog(
                                        context,
                                        plugin: p,
                                        activeCharacterId: character.id,
                                      );
                                    }
                                  },
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
              Builder(
                builder: (ctx) {
                  final presetLib = ref.watch(presetLibraryProvider);
                  final presets = presetLib.presets;
                  final isCurrentDefault =
                      session.presetId == presetLib.defaultPresetId;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: presets.map((p) {
                          final selected = p.id == session.presetId;
                          final isDefault = p.id == presetLib.defaultPresetId;
                          return ChoiceChip(
                            label: Text(
                              isDefault ? '★ ${p.name}' : p.name,
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                color: selected
                                    ? tokens.primaryText
                                    : tokens.secondaryText,
                              ),
                            ),
                            selected: selected,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            selectedColor:
                                character.accentColor.withOpacityCompat(0.24),
                            onSelected: (_) => sessionNotifier.updatePreset(
                              p.id,
                              presetName: p.name,
                            ),
                          );
                        }).toList(),
                      ),
                      if (!isCurrentDefault && session.presetId.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: const Key('drawer_set_default_preset_btn'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () async {
                                try {
                                  await ref
                                      .read(presetLibraryProvider.notifier)
                                      .setDefaultPreset(session.presetId);
                                  if (!ctx.mounted) return;
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        '已将「${session.presetName}」设为全局默认预设',
                                      ),
                                    ),
                                  );
                                } catch (e) {
                                  if (!ctx.mounted) return;
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text('设置默认预设失败：$e')),
                                  );
                                }
                              },
                              icon: const Icon(
                                Icons.star_border_rounded,
                                size: 15,
                              ),
                              label: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 224),
                                child: Text(
                                  '将「${session.presetName}」设为全局默认',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.8),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),

              const SizedBox(height: 14),

              // 6. 采样温度
              _SliderRow(
                label: '生成温度 (Temperature)',
                valueText: session.temperature.toStringAsFixed(2),
                value: session.temperature,
                min: 0.1,
                max: 1.5,
                accentColor: character.accentColor,
                onChanged: sessionNotifier.setTemperature,
              ),

              const SizedBox(height: 12),

              // 6b. 模型思考档位（原生支持 OpenAI / Gemini / Claude / DeepSeek 与中转站）
              Container(
                key: const Key('drawer_thinking_effort_card'),
                padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(
                    color: session.thinkingMode == 'follow'
                        ? tokens.glassBorder
                        : character.accentColor.withOpacityCompat(0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.psychology_rounded,
                          size: 15,
                          color: character.accentColor,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '模型思考档位',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.6,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        Container(
                          key: const Key('drawer_thinking_gear_badge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: character.accentColor.withOpacityCompat(
                              session.thinkingMode == 'follow' ? 0.12 : 0.22,
                            ),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            session.thinkingGearLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: session.thinkingMode == 'follow'
                                  ? tokens.secondaryText
                                  : character.accentColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        for (final gear in const [
                          ('follow', '', '跟随预设'),
                          ('disable', 'none', '关闭'),
                          ('control', 'minimal', '极速'),
                          ('control', 'low', '低'),
                          ('control', 'medium', '中'),
                          ('control', 'high', '高'),
                          ('control', 'xhigh', '极高'),
                        ])
                          ChoiceChip(
                            key: Key(
                              'drawer_thinking_gear_${gear.$1 == 'control' ? gear.$2 : gear.$1}',
                            ),
                            label: Text(
                              gear.$3,
                              style: TextStyle(
                                fontSize: 11.4,
                                fontWeight: (session.thinkingMode == gear.$1 &&
                                        (gear.$1 != 'control' ||
                                            session.reasoningEffort == gear.$2))
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: (session.thinkingMode == gear.$1 &&
                                        (gear.$1 != 'control' ||
                                            session.reasoningEffort == gear.$2))
                                    ? tokens.primaryText
                                    : tokens.secondaryText,
                              ),
                            ),
                            selected: session.thinkingMode == gear.$1 &&
                                (gear.$1 != 'control' ||
                                    session.reasoningEffort == gear.$2),
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 0,
                            ),
                            selectedColor:
                                character.accentColor.withOpacityCompat(0.26),
                            onSelected: (_) => unawaited(
                              sessionNotifier.setThinkingEffort(
                                thinkingMode: gear.$1,
                                reasoningEffort: gear.$2,
                                thinkingBudget: gear.$1 == 'control'
                                    ? session.thinkingBudget
                                    : (gear.$1 == 'disable' ? 0 : -1),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (session.thinkingMode == 'control') ...[
                      const SizedBox(height: 8),
                      Text(
                        '思考预算 Token（Gemini / Claude 生效，可选）',
                        style: TextStyle(
                          fontSize: 11,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 5,
                        runSpacing: 5,
                        children: [
                          for (final b in const [
                            (-1, '自动'),
                            (2048, '2K'),
                            (4096, '4K'),
                            (8192, '8K'),
                            (16384, '16K'),
                            (32768, '32K'),
                            (65536, '64K'),
                          ])
                            ChoiceChip(
                              key: Key('drawer_thinking_budget_${b.$1}'),
                              label: Text(
                                b.$2,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: session.thinkingBudget == b.$1
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: session.thinkingBudget == b.$1
                                      ? tokens.primaryText
                                      : tokens.secondaryText,
                                ),
                              ),
                              selected: session.thinkingBudget == b.$1,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 0,
                              ),
                              selectedColor:
                                  character.accentColor.withOpacityCompat(0.22),
                              onSelected: (_) => unawaited(
                                sessionNotifier.setThinkingEffort(
                                  thinkingMode: 'control',
                                  reasoningEffort:
                                      session.reasoningEffort.isNotEmpty
                                          ? session.reasoningEffort
                                          : 'medium',
                                  thinkingBudget: b.$1,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      '支持 OpenAI / Gemini / Claude / DeepSeek 及中转站；不支持思考参数的模型会自动忽略回退。',
                      style: TextStyle(
                        fontSize: 10.6,
                        height: 1.35,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),

              const Divider(height: 28),

              // 6. 当前会话世界书（单角色支持绑定多本，区分静态区常驻与动态区按需触发）
              Row(
                children: [
                  const Flexible(child: _SectionTitle(title: '当前会话世界书')),
                  const SizedBox(width: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: character.accentColor.withOpacityCompat(0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${session.boundWorldbooks.length} 本',
                      style: TextStyle(
                        fontSize: 11.4,
                        fontWeight: FontWeight.w700,
                        color: character.accentColor,
                      ),
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () =>
                        _openBindWorldbookSheet(context, ref, session),
                    icon: const Icon(Icons.add_link_rounded, size: 15),
                    label: const Text('绑定', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () async {
                      if (!embedded) Navigator.pop(context);
                      await context.push(
                        '/import-worldbook?characterId=${character.id}',
                      );
                      sessionNotifier.refreshRemoteSession();
                    },
                    icon: const Icon(Icons.upload_file_rounded, size: 14.5),
                    label: const Text('导入', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),

              const SizedBox(height: 8),

              // 静态区 vs 动态区实时词条分布条
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          const Icon(Icons.push_pin_rounded,
                              size: 13.5, color: Color(0xFF60A5FA)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '静态区常驻 ${session.totalStaticEntries} 条',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 14,
                      color: tokens.glassBorder,
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    Expanded(
                      child: Row(
                        children: [
                          const Icon(Icons.bolt_rounded,
                              size: 14.5, color: Color(0xFF34D399)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '动态按需 ${session.totalDynamicEntries} 条',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 8),

              // 角色卡自带内嵌世界书开关（仅在存在未拆分的旧版内嵌词条或官方自带设定时展示，避免与已自动绑定的配套世界书重复误导）
              if (session.embeddedConstantCount + session.embeddedSelectiveCount > 0 ||
                  !character.isCustom) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeThumbColor: character.accentColor,
                  title: Text(
                    '角色自带主世界观设定',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                  subtitle: Text(
                    session.embeddedConstantCount +
                                session.embeddedSelectiveCount >
                            0
                        ? '角色卡内嵌设定 | 静态常驻 ${session.embeddedConstantCount} 条 | 动态触发 ${session.embeddedSelectiveCount} 条'
                        : '角色卡内嵌设定',
                    style: TextStyle(
                      fontSize: 12.2,
                      color: tokens.secondaryText,
                    ),
                  ),
                  value: session.enableEmbeddedLorebook,
                  onChanged: (_) => sessionNotifier.toggleEmbeddedLorebook(),
                ),
                const SizedBox(height: 6),
              ],

              // 已绑定的多本扩展世界书卡片列表
              if (session.boundWorldbooks.isEmpty)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openBindWorldbookSheet(context, ref, session),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: character.accentColor.withOpacityCompat(0.07),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: character.accentColor.withOpacityCompat(0.24),
                      ),
                    ),
                    child: Text(
                      '尚未绑定额外世界书。点击此处或上方「绑定」，可为「${character.name}」同时挂载多本世界书并分别设置静态常驻 / 动态按需触发。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                )
              else
                ...session.boundWorldbooks.map(
                  (wb) => _BoundWorldbookCard(
                    item: wb,
                    onConfigure: sessionNotifier.configureWorldbook,
                    accentColor: character.accentColor,
                    onToggle: () =>
                        sessionNotifier.toggleBoundWorldbook(wb.worldbookId),
                    onUnbind: () =>
                        sessionNotifier.unbindWorldbook(wb.worldbookId),
                    onChangeMode: (mode) => sessionNotifier
                        .setBoundWorldbookMode(wb.worldbookId, mode),
                    onEdit: () =>
                        _openBoundWorldbookEditor(context, ref, session, wb),
                    onDiagnose: () => _openBoundWorldbookDiagnostics(
                      context,
                      ref,
                      session,
                      wb,
                    ),
                  ),
                ),
            ],
          );

    final panel = GlassSurface(
      blur: embedded && crystalTranslucent
          ? (prefs.glassBlur * 0.55).clamp(4.0, 12.0)
          : prefs.glassBlur + 6,
      color: tokens.surfaceElevated.withOpacityCompat(
        embedded
            ? (crystalTranslucent ? (tokens.isDark ? 0.52 : 0.64) : 0.80)
            : 0.94,
      ),
      borderColor: embedded
          ? character.accentColor.withOpacityCompat(0.32)
          : tokens.glassBorder,
      borderRadius: embedded
          ? BorderRadius.circular(24)
          : const BorderRadius.only(
              topLeft: Radius.circular(26),
              bottomLeft: Radius.circular(26),
            ),
      child: SafeArea(
        top: !embedded,
        bottom: !embedded,
        child: hasStatusDock
            ? Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                    child: RightDockModeSwitcher(
                      mode: dockMode,
                      statusCount: statusSources.length,
                      accentColor: character.accentColor,
                      onChanged: (next) {
                        ref.read(rightDockModeProvider.notifier).state = next;
                        if (next == RightDockTabMode.status) {
                          final fl = ref.read(floatingPluginProvider);
                          if (fl.expanded) {
                            ref
                                .read(floatingPluginProvider.notifier)
                                .minimize();
                          }
                        }
                      },
                    ),
                  ),
                  Expanded(
                    child: IndexedStack(
                      index: dockMode == RightDockTabMode.status ? 1 : 0,
                      children: [
                        toolsListView,
                        RightDockStatusPanel(
                          characterId: character.id,
                          accentColor: character.accentColor,
                          sources: statusSources,
                          isPanelVisible: dockMode == RightDockTabMode.status,
                          cardStatusBundle: cardStatusBundle,
                          onSlashCommand: onSlashCommand,
                          onRefreshCardStatus: onRefreshCardStatus,
                          onOpenFullCardStatus: onOpenFullCardStatus,
                          onCycleWidthPreset: onCycleInspectorWidth,
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : toolsListView,
      ),
    );
    if (embedded) return panel;
    final viewW = MediaQuery.sizeOf(context).width;
    final maxDrawerW = math.max(240.0, viewW - 28.0);
    final drawerWidth = (dockMode == RightDockTabMode.status
            ? (viewW * 0.88).clamp(
                math.min(306.0, maxDrawerW),
                math.min(560.0, maxDrawerW),
              )
            : (viewW * 0.84).clamp(
                math.min(288.0, maxDrawerW),
                math.min(396.0, maxDrawerW),
              ))
        .toDouble();
    return Drawer(
      width: drawerWidth,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: panel,
    );
  }
}

class _BoundWorldbookCard extends StatelessWidget {
  const _BoundWorldbookCard({
    required this.item,
    required this.accentColor,
    required this.onToggle,
    required this.onUnbind,
    required this.onChangeMode,
    required this.onConfigure,
    required this.onEdit,
    required this.onDiagnose,
  });

  final BoundWorldbookItem item;
  final Color accentColor;
  final VoidCallback onToggle;
  final VoidCallback onUnbind;
  final ValueChanged<WorldbookLoadMode> onChangeMode;
  final ValueChanged<BoundWorldbookItem> onConfigure;
  final VoidCallback onEdit;
  final VoidCallback onDiagnose;

  Future<void> _configure(BuildContext context) async {
    final values = [item.priority, item.scanDepth, item.tokenBudget];
    var recursive = item.recursive;
    final key = GlobalKey<FormState>();
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(item.title), content: SingleChildScrollView(child: Form(key: key, child: Column(
        mainAxisSize: MainAxisSize.min, children: [
          for (final f in [(0,'跨书优先级',0,1000),(1,'扫描最近消息条数',1,100),(2,'本书 Token 预算（0 为不限）',0,131072)])
            TextFormField(initialValue: values[f.$1].toString(), decoration: InputDecoration(labelText: f.$2),
                keyboardType: TextInputType.number, validator: (v) {
                  final n = int.tryParse(v ?? '');
                  return n == null || n < f.$3 || n > f.$4 ? '范围 ${f.$3}–${f.$4}' : null;
                }, onSaved: (v) => values[f.$1] = int.parse(v!)),
          StatefulBuilder(builder: (_, refresh) => SwitchListTile(
              title: const Text('递归触发'),
              subtitle: const Text(
                '允许本轮命中的同书动态词条连锁唤醒关联词条（常驻设定不参与误触发）',
                style: TextStyle(fontSize: 11),
              ),
              value: recursive,
              onChanged: (v) => refresh(() => recursive = v))),
        ]))), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () {
            if (key.currentState!.validate()) { key.currentState!.save(); Navigator.pop(ctx, true); }
          }, child: const Text('保存'))],
    ));
    if (saved == true) onConfigure(item.copyWith(priority: values[0], scanDepth: values[1],
        tokenBudget: values[2], recursive: recursive));
  }

  static String _formatBudgetLabel(int tokens) {
    if (tokens <= 0) return '预算不限';
    if (tokens >= 1024 && tokens % 1024 == 0) {
      return '预算 ${tokens ~/ 1024}K';
    }
    if (tokens >= 1000) {
      return '预算 ${(tokens / 1000).toStringAsFixed(tokens % 1000 == 0 ? 0 : 1)}K';
    }
    return '预算 $tokens';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: item.enabled
              ? accentColor.withOpacityCompat(0.32)
              : tokens.glassBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: item.enabled
                            ? tokens.primaryText
                            : tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '静态常驻 ${item.effectiveStaticCount} 条 | 动态触发 ${item.effectiveDynamicCount} 条 | ${_formatBudgetLabel(item.tokenBudget)}',
                      style: TextStyle(
                        fontSize: 12.2,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: item.enabled,
                activeThumbColor: accentColor,
                onChanged: (_) => onToggle(),
              ),
              IconButton(
                tooltip: '解绑此世界书',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.close_rounded,
                  size: 17,
                  color: tokens.secondaryText,
                ),
                onPressed: onUnbind,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: WorldbookLoadMode.values.map((mode) {
              final selected = item.loadMode == mode;
              return ChoiceChip(
                label: Text(
                  mode.label,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                    color: selected ? tokens.primaryText : tokens.secondaryText,
                  ),
                ),
                selected: selected,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selectedColor: mode == WorldbookLoadMode.constant
                    ? const Color(0xFF3B82F6).withOpacityCompat(0.24)
                    : mode == WorldbookLoadMode.selective
                        ? const Color(0xFF10B981).withOpacityCompat(0.24)
                        : accentColor.withOpacityCompat(0.24),
                onSelected: item.enabled ? (_) => onChangeMode(mode) : null,
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                key: Key('drawer_wb_edit_${item.worldbookId}'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  foregroundColor: tokens.primaryText,
                  side: BorderSide(color: tokens.glassBorder),
                ),
                onPressed: onEdit,
                icon: const Icon(Icons.edit_note_rounded, size: 15),
                label: const Text(
                  '编辑词条',
                  style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w600),
                ),
              ),
              OutlinedButton.icon(
                key: Key('drawer_wb_diagnose_${item.worldbookId}'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  foregroundColor: accentColor,
                  side: BorderSide(color: accentColor.withOpacityCompat(0.45)),
                ),
                onPressed: onDiagnose,
                icon: const Icon(Icons.health_and_safety_outlined, size: 15),
                label: const Text(
                  '检测加载',
                  style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                key: Key('drawer_wb_config_${item.worldbookId}'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  foregroundColor: tokens.secondaryText,
                ),
                onPressed: () => _configure(context),
                icon: const Icon(Icons.tune_rounded, size: 14),
                label: const Text(
                  '检索与优先级设置',
                  style: TextStyle(fontSize: 11.6),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13.6,
        fontWeight: FontWeight.w600,
        color: tokens.secondaryText,
        letterSpacing: 0.25,
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.accentColor,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final Color accentColor;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.6, color: tokens.primaryText),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              valueText,
              style: TextStyle(
                fontSize: 12.8,
                color: tokens.secondaryText,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: accentColor,
            thumbColor: accentColor,
            overlayColor: accentColor.withOpacityCompat(0.16),
            trackHeight: 3,
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

/// 聊天室内 Live2D 骨骼模型实时交互控制卡片（触发动作 / 切换表情 / 缩放与位移微调）
class _Live2dStageControlCard extends StatefulWidget {
  const _Live2dStageControlCard({
    required this.character,
    required this.controller,
  });

  final CharacterCardModel character;
  final TavernLive2dController controller;

  @override
  State<_Live2dStageControlCard> createState() =>
      _Live2dStageControlCardState();
}

class _Live2dStageControlCardState extends State<_Live2dStageControlCard> {
  late double _scale;
  late double _offsetY;
  late bool _interactive;

  @override
  void initState() {
    super.initState();
    _scale = widget.character.portraitMeta.scale.clamp(0.4, 2.2);
    _offsetY = widget.character.portraitMeta.offsetY.clamp(-0.6, 0.6);
    _interactive = widget.character.portraitMeta.interactive;
    widget.controller.addListener(_onControllerUpdated);
  }

  void _onControllerUpdated() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdated);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final status = widget.controller.status;
    final motions = <String>{
      ...widget.character.portraitMeta.motions,
      ...status.discoveredMotions,
      if (widget.character.portraitMeta.motions.isEmpty &&
          status.discoveredMotions.isEmpty) ...['Idle', 'TapBody'],
    }.toList();
    final expressions = <String>{
      ...widget.character.portraitMeta.expressions,
      ...status.discoveredExpressions,
    }.toList();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: widget.character.accentColor.withOpacityCompat(0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.animation_rounded,
                size: 16,
                color: widget.character.accentColor,
              ),
              const SizedBox(width: 6),
              Text(
                'Live2D 舞台交互控制',
                style: TextStyle(
                  fontSize: 12.8,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const Spacer(),
              Text(
                status.errorMessage != null
                    ? '加载异常'
                    : (status.isReady ? '已就绪' : '舞台运行中'),
                style: TextStyle(
                  fontSize: 12.2,
                  color: status.errorMessage != null
                      ? Colors.orangeAccent
                      : widget.character.accentColor,
                ),
              ),
            ],
          ),
          if (status.errorMessage != null) ...[
            const SizedBox(height: 5),
            Text(
              status.errorMessage!,
              style: const TextStyle(fontSize: 12.2, color: Colors.orangeAccent),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: motions.take(6).map((group) {
              return ActionChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  '动作 · $group',
                  style: const TextStyle(fontSize: 12.2),
                ),
                onPressed: () => widget.controller.triggerMotion(group),
              );
            }).toList(),
          ),
          if (expressions.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: expressions.take(6).map((exp) {
                return ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '表情 · $exp',
                    style: const TextStyle(fontSize: 12.2),
                  ),
                  onPressed: () => widget.controller.setExpression(exp),
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 8),
          _SliderRow(
            label: 'Live2D 缩放',
            valueText: '${_scale.toStringAsFixed(2)}x',
            value: _scale,
            min: 0.4,
            max: 2.2,
            accentColor: widget.character.accentColor,
            onChanged: (v) {
              setState(() => _scale = v);
              widget.controller.setTransform(
                scale: _scale,
                offsetX: widget.character.portraitMeta.offsetX,
                offsetY: _offsetY,
              );
            },
          ),
          _SliderRow(
            label: 'Live2D 垂直偏移',
            valueText: _offsetY.toStringAsFixed(2),
            value: _offsetY,
            min: -0.6,
            max: 0.6,
            accentColor: widget.character.accentColor,
            onChanged: (v) {
              setState(() => _offsetY = v);
              widget.controller.setTransform(
                scale: _scale,
                offsetX: widget.character.portraitMeta.offsetX,
                offsetY: _offsetY,
              );
            },
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  '眼神跟随与点击互动',
                  style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                ),
              ),
              Switch.adaptive(
                value: _interactive,
                activeTrackColor: widget.character.accentColor,
                onChanged: (v) {
                  setState(() => _interactive = v);
                  widget.controller.setInteractive(v);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
