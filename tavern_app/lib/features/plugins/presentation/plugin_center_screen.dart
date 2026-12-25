import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../domain/tavern_plugin.dart';
import 'plugin_controller.dart';
import 'plugin_detail_sheet.dart';

/// 墨屿酒馆「第三方插件与扩展中心」
/// 兼容 SillyTavern 第三方扩展（GitHub URL / .zip / .json）、共享去重插件库与安全隔离沙盒。
class PluginCenterScreen extends ConsumerStatefulWidget {
  const PluginCenterScreen({
    super.key,
    this.activeCharacterId,
  });

  final String? activeCharacterId;

  @override
  ConsumerState<PluginCenterScreen> createState() => _PluginCenterScreenState();
}

class _PluginCenterScreenState extends ConsumerState<PluginCenterScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _librarySearchCtrl = TextEditingController();
  String _libraryQuery = '';
  String _libraryRuntimeFilter = 'all'; // all | sandbox | declarative
  bool _installing = false;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(pluginCenterProvider.notifier).syncFromServer();
      }
    });
  }

  @override
  void dispose() {
    _librarySearchCtrl.dispose();
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _showInstallUrlDialog() async {
    final urlCtrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从 GitHub / HTTPS 链接安装插件'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '支持 SillyTavern 第三方扩展 GitHub / Gitee / GitCode / GitLab 仓库链接（自动识别默认分支与子目录、兼容镜像加速）、.zip / .js 直链或 .json 规则包。',
                style: TextStyle(fontSize: 12.5, height: 1.45),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('plugin_install_url_input'),
                controller: urlCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '插件仓库或下载链接（仅限 HTTPS）',
                  hintText: 'https://github.com/author/sillytavern-extension',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('plugin_install_url_submit'),
            onPressed: () => Navigator.pop(ctx, urlCtrl.text.trim()),
            child: const Text('开始安装'),
          ),
        ],
      ),
    );
    urlCtrl.dispose();
    if (submitted == null || submitted.isEmpty || !mounted) return;

    setState(() => _installing = true);
    try {
      final result = await ref
          .read(pluginCenterProvider.notifier)
          .installFromUrlDetailed(submitted);
      if (!mounted) return;
      _tabCtrl.animateTo(0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.deduplicatedInLibrary
                ? '已安装「${result.plugin.name}」（已复用插件库共享源码）'
                : '已安装「${result.plugin.name}」并自动去重收录至插件库',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('远程安装失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _pickAndInstallFile() async {
    if (_installing) return;
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'json', 'js', 'mjs'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final file = picked.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _installing = true);
      final result = await ref
          .read(pluginCenterProvider.notifier)
          .installFromFileDetailed(bytes, filename: file.name);
      if (!mounted) return;
      _tabCtrl.animateTo(0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.mergedIntoPlugin
                ? '已识别为设置备份，并自动合并至「${result.mergedPluginName ?? result.plugin.name}」配置中！'
                : (result.deduplicatedInLibrary
                    ? '已安装「${result.plugin.name}」（命中插件库共享去重）'
                    : '已安装「${result.plugin.name}」（${result.plugin.runtimeLabel}），并已收录至共享插件库'),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('本地插件安装失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _installFromLibrary(SharedPluginLibraryItem item) async {
    if (_installing) return;
    setState(() => _installing = true);
    try {
      final res = await ref
          .read(pluginCenterProvider.notifier)
          .installFromLibrary(item.id);
      if (!mounted) return;
      _tabCtrl.animateTo(0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.alreadyInstalled
                ? '「${res.plugin.name}」已在你的插件列表中，已自动开启'
                : '已从插件库安装并启用「${res.plugin.name}」（个人配置独立隔离）',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('从插件库安装失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _confirmDeleteFromLibrary(SharedPluginLibraryItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('从插件库移除「${item.name}」'),
        content: const Text(
          '移除后其他用户将无法在公开插件库中看到该条目；已安装此插件的用户本地配置与使用不受影响。确认继续？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认移出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(pluginCenterProvider.notifier).deleteFromLibrary(item.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已将「${item.name}」移出共享插件库')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('移除失败：$e')),
      );
    }
  }

  Future<void> _confirmUninstall(TavernPluginModel plugin) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('卸载插件「${plugin.name}」'),
        content: const Text('卸载后将移除该插件的沙盒文件与配置规则，是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认卸载'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(pluginCenterProvider.notifier).uninstallPlugin(plugin.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已卸载「${plugin.name}」')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('卸载失败：$e')),
      );
    }
  }

  Widget _buildHeaderConsole(TavernThemeTokens tokens, PluginCenterState st) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.extension_rounded, size: 18, color: tokens.accent),
                  const SizedBox(width: 6),
                  Text(
                    '已启用 ${st.enabledCount} / ${st.plugins.length} 个插件',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                ],
              ),
              if (st.activeModel.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withOpacityCompat(0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '当前模型：${st.activeModel}',
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('plugin_install_url_btn'),
                onPressed: _installing ? null : _showInstallUrlDialog,
                icon: const Icon(Icons.link_rounded, size: 17),
                label: const Text('GitHub / URL 安装'),
              ),
              OutlinedButton.icon(
                key: const Key('plugin_install_file_btn'),
                onPressed: _installing ? null : _pickAndInstallFile,
                icon: const Icon(Icons.folder_zip_rounded, size: 17),
                label: const Text('上传 .zip / .js / .json'),
              ),
              if (_installing)
                const Padding(
                  padding: EdgeInsets.only(top: 8, left: 4),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInstalledTab(TavernThemeTokens tokens, PluginCenterState st) {
    if (st.loading && st.plugins.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.2));
    }
    if (st.plugins.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.extension_off_outlined,
                size: 40,
                color: tokens.secondaryText.withOpacityCompat(0.6),
              ),
              const SizedBox(height: 10),
              Text(
                '尚未安装任何第三方插件',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '可点击上方「GitHub / URL 安装」或上传 SillyTavern / 酒馆助手插件包，也可以直接去「插件库」一键安装大家已上传的精选插件。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: () => _tabCtrl.animateTo(1),
                icon: const Icon(Icons.storefront_rounded, size: 17),
                label: const Text('浏览共享插件库'),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      itemCount: st.plugins.length,
      itemBuilder: (context, index) {
        final p = st.plugins[index];
        final ov = p.hooks.requestOverrides;
        final ruleBadges = <String>[
          p.runtimeLabel,
          if (p.hooks.promptInjections.isNotEmpty)
            '注入 ${p.hooks.promptInjections.length}',
          if (p.hooks.regexRules.isNotEmpty) '正则 ${p.hooks.regexRules.length}',
          if (p.hooks.slashCommands.isNotEmpty)
            '指令 ${p.hooks.slashCommands.length}',
          if (ov.hasActiveOverrides && ov.thinkingMode != 'follow')
            '接管思考:${ov.thinkingMode}',
          if (ov.hasActiveOverrides && ov.stream == false) '接管非流式',
        ];
        return Card(
          key: Key('plugin_card_${p.slug}'),
          margin: const EdgeInsets.only(bottom: 10),
          color: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(15),
            side: BorderSide(
              color: p.isEnabled
                  ? tokens.accent.withOpacityCompat(0.35)
                  : tokens.glassBorder,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                p.name,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                'v${p.version}',
                                style: TextStyle(
                                  fontSize: 11.8,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            p.description.isEmpty
                                ? '作者：${p.author}'
                                : p.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.4,
                              color: tokens.secondaryText,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      value: p.isEnabled,
                      onChanged: (v) async {
                        try {
                          await ref
                              .read(pluginCenterProvider.notifier)
                              .togglePlugin(p.id, v);
                        } catch (e) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('切换状态失败：$e')),
                          );
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: ruleBadges.map((b) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        b,
                        style: TextStyle(
                          fontSize: 11.3,
                          fontWeight: FontWeight.w600,
                          color: tokens.accent,
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.tonalIcon(
                      key: Key('plugin_open_${p.slug}'),
                      onPressed: () => showPluginDetailDialog(
                        context,
                        plugin: p,
                        activeCharacterId: widget.activeCharacterId,
                      ),
                      icon: Icon(
                        p.hasSandboxUi
                            ? Icons.web_asset_rounded
                            : Icons.tune_rounded,
                        size: 16,
                      ),
                      label: Text(p.hasSandboxUi ? '打开插件面板' : '配置面板与规则'),
                    ),
                    if (p.sourceType == 'git_url')
                      OutlinedButton.icon(
                        onPressed: () async {
                          try {
                            final res = await ref
                                .read(pluginCenterProvider.notifier)
                                .checkRemoteUpdate(p.id);
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(res.message)),
                            );
                          } catch (e) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('检查更新失败：$e')),
                            );
                          }
                        },
                        icon: const Icon(Icons.update_rounded, size: 16),
                        label: const Text('检查更新'),
                      ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                      ),
                      onPressed: () => _confirmUninstall(p),
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      label: const Text('卸载'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildLibraryTab(TavernThemeTokens tokens, PluginCenterState st) {
    final q = _libraryQuery.trim().toLowerCase();
    final filtered = st.library.where((item) {
      if (_libraryRuntimeFilter == 'sandbox' && !item.hasSandboxUi) {
        return false;
      }
      if (_libraryRuntimeFilter == 'declarative' && item.hasSandboxUi) {
        return false;
      }
      if (q.isNotEmpty) {
        final hay =
            '${item.name} ${item.author} ${item.description} ${item.uploaderName} ${item.tags.join(' ')}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();

    return ListView(
      key: const Key('plugin_library_list'),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.09),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.24)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.cloud_done_rounded,
                size: 16,
                color: tokens.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '用户上传或导入的插件自动按 SHA-256 去重收录于此；多人一键安装共用云端源码，个人配置与开关独立隔离。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('plugin_library_search_input'),
          controller: _librarySearchCtrl,
          onChanged: (v) => setState(() => _libraryQuery = v),
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜索插件名称、作者、标签或分享者…',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            suffixIcon: _libraryQuery.isNotEmpty
                ? IconButton(
                    tooltip: '清空搜索',
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () {
                      _librarySearchCtrl.clear();
                      setState(() => _libraryQuery = '');
                    },
                  )
                : null,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final item in const [
              ('all', '全部插件'),
              ('sandbox', 'JS 沙盒脚本'),
              ('declarative', '规则 / 正则插件'),
            ])
              ChoiceChip(
                label: Text(item.$2, style: const TextStyle(fontSize: 12)),
                selected: _libraryRuntimeFilter == item.$1,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    setState(() => _libraryRuntimeFilter = item.$1),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (st.loading && st.library.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
          )
        else if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 38,
                  color: tokens.secondaryText.withOpacityCompat(0.6),
                ),
                const SizedBox(height: 10),
                Text(
                  st.library.isEmpty ? '插件库暂无已收录插件' : '未找到匹配的插件',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  st.library.isEmpty
                      ? '点击上方「GitHub / URL 安装」或「上传 .zip / .js / .json」导入首个插件后，将自动去重展示在此供大家一键下载。'
                      : '试试更换搜索关键词或切换筛选分类。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.4,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ),
          )
        else
          ...filtered.map((item) {
            return Card(
              key: Key('library_card_${item.id}'),
              margin: const EdgeInsets.only(bottom: 10),
              color: tokens.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15),
                side: BorderSide(
                  color: item.installed
                      ? const Color(0xFF10B981).withOpacityCompat(0.38)
                      : tokens.glassBorder,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    item.name,
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  Text(
                                    'v${item.version}',
                                    style: TextStyle(
                                      fontSize: 11.8,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    '作者：${item.author}',
                                    style: TextStyle(
                                      fontSize: 11.6,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                  Text(
                                    '分享者：${item.uploaderName}',
                                    style: TextStyle(
                                      fontSize: 11.6,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                  Text(
                                    '${item.installsCount} 次安装',
                                    style: TextStyle(
                                      fontSize: 11.6,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.accent,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (item.canDelete)
                              IconButton(
                                key: Key('delete_lib_${item.id}'),
                                tooltip: '移出插件库',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () =>
                                    _confirmDeleteFromLibrary(item),
                              ),
                            FilledButton.tonalIcon(
                              key: Key('install_lib_${item.id}'),
                              onPressed: (_installing || item.installed)
                                  ? null
                                  : () => _installFromLibrary(item),
                              icon: Icon(
                                item.installed
                                    ? Icons.check_rounded
                                    : Icons.download_rounded,
                                size: 16,
                              ),
                              label: Text(item.installed ? '已安装' : '一键安装'),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (item.description.trim().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        item.description,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.4,
                          height: 1.45,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF10B981)
                                .withOpacityCompat(0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            item.runtimeLabel,
                            style: const TextStyle(
                              fontSize: 11.2,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF10B981),
                            ),
                          ),
                        ),
                        ...item.tags.map((t) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              t,
                              style: TextStyle(
                                fontSize: 11.2,
                                fontWeight: FontWeight.w600,
                                color: tokens.accent,
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildCompatGuideTab(TavernThemeTokens tokens) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _GuideCard(
          tokens: tokens,
          title: '一、支持的第三方插件格式',
          body:
              '1. SillyTavern 标准扩展包（GitHub 仓库链接或 .zip）：包含 manifest.json、index.js、style.css 与 HTML 模板，支持自动剥离 GitHub 顶层目录与远程检查更新。\n'
              '2. SillyTavern 正则脚本包（.json）：单个脚本对象或脚本数组均可一键封装为插件，实时参与发送前提示词清理与流式/最终展示排版。\n'
              '3. 墨屿原生声明式插件（.json）：无需 WebView，在安卓、Windows 与网页端零损耗执行提示词注入、思考档位（Effort Level）、流式/非流式切换、自定义宏与斜杠指令。',
        ),
        const SizedBox(height: 10),
        _GuideCard(
          tokens: tokens,
          title: '二、已桥接的 SillyTavern 核心 API',
          body:
              '• 全局对象：SillyTavern.getContext()、jQuery (\$)、toastr、#extensions_settings / #extensionsMenu、#model_openai_select\n'
              '• 虚拟 ES 模块路径：../../../../script.js、../../../extensions.js、../../../openai.js、../../../popup.js、../../../utils.js、../../../macros.js、../../../slash-commands/*\n'
              '• 核心能力：eventSource / event_types、extension_settings + saveSettingsDebounced() 云端持久化、setExtensionPrompt() 自动同步至后端注入、MacrosParser、SlashCommandParser 以及 MoyuPluginBridge.syncRuntimeHooks()。',
        ),
        const SizedBox(height: 10),
        _GuideCard(
          tokens: tokens,
          title: '三、安全沙盒隔离保障',
          body:
              '• 服务端绝不执行第三方 JavaScript / Python 代码，所有前端扩展均在隔离沙盒（Windows WebView2 / Android WebView / Web 同源 iframe）中运行。\n'
              '• 每个插件仅分配单一作用域隔离令牌（HttpOnly 路径隔离），绝不暴露账号主 Token、模型 API Key、钱包资产或其它插件数据。\n'
              '• 远程安装严格校验公网 HTTPS 地址并拦截内网 SSRF、Zip-Slip 路径穿越与超大归档攻击。',
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final st = ref.watch(pluginCenterProvider);
    final isDesktop = isDesktopTavernLayout(context);

    final tabBar = TabBar(
      controller: _tabCtrl,
      indicatorColor: tokens.accent,
      labelColor: tokens.primaryText,
      unselectedLabelColor: tokens.secondaryText,
      tabs: [
        Tab(text: '已安装 (${st.plugins.length})'),
        Tab(text: '插件库 (${st.library.length})'),
        const Tab(text: '兼容说明'),
      ],
    );

    final body = Column(
      children: [
        _buildHeaderConsole(tokens, st),
        Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.glassBorder)),
          ),
          child: tabBar,
        ),
        Expanded(
          child: TabBarView(
            controller: _tabCtrl,
            children: [
              _buildInstalledTab(tokens, st),
              _buildLibraryTab(tokens, st),
              _buildCompatGuideTab(tokens),
            ],
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: isDesktop
          ? null
          : AppBar(
              backgroundColor: tokens.surfaceElevated,
              title: const Text('第三方插件与扩展中心'),
            ),
      body: DesktopPageStageWrapper(
        maxWidth: 1020,
        stageKey: const Key('desktop_plugin_center_stage'),
        title: '第三方插件与扩展中心',
        subtitle: '兼容 SillyTavern 扩展包（GitHub / ZIP / JSON），支持隔离沙盒面板、提示词钩子、正则与思考档位控制',
        glyph: TavernVectorGlyph.workshop,
        child: body,
      ),
    );
  }
}

class _GuideCard extends StatelessWidget {
  const _GuideCard({
    required this.tokens,
    required this.title,
    required this.body,
  });

  final TavernThemeTokens tokens;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: TextStyle(
              fontSize: 12.6,
              height: 1.55,
              color: tokens.secondaryText,
            ),
          ),
        ],
      ),
    );
  }
}
