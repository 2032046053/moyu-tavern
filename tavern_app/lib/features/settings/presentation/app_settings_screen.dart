import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/android_update.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/portrait_cache.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/ios_pwa_install_guide.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/change_password_sheet.dart';
import '../../auth/presentation/two_factor_sheet.dart';
import '../../auth/presentation/user_profile_sheet.dart';
import 'custom_background_sheet.dart';
import 'model_switcher_sheet.dart';
import 'media_cache_tile.dart';

/// 全局设置与外观偏好页面（含云端大模型 API 渠道配置）
class AppSettingsScreen extends ConsumerStatefulWidget {
  const AppSettingsScreen({super.key});

  @override
  ConsumerState<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends ConsumerState<AppSettingsScreen> {
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _ttsBaseUrlCtrl;
  late final TextEditingController _ttsApiKeyCtrl;
  late final TextEditingController _ttsModelCtrl;
  late final TextEditingController _ttsVoiceCtrl;
  bool _ttsCustomEnabled = false;
  String _ttsProvider = 'gemini';
  bool _savingTts = false;
  List<LlmModelOption> _fetchedModels = [];
  bool _queryingModels = false;
  bool _savingLlm = false;

  @override
  void initState() {
    super.initState();
    final user = ref.read(authControllerProvider).user;
    _baseUrlCtrl = TextEditingController(
      text: (user?.customLlmBaseUrl.isNotEmpty ?? false)
          ? user!.customLlmBaseUrl
          : 'https://api.deepseek.com/v1',
    );
    _apiKeyCtrl = TextEditingController();
    _modelCtrl = TextEditingController(
      text: (user?.customLlmModel.isNotEmpty ?? false)
          ? user!.customLlmModel
          : 'deepseek-chat',
    );
    final initTts = ref.read(characterVoiceProvider).userTtsConfig;
    _ttsCustomEnabled = initTts.enabled;
    _ttsProvider = initTts.provider == 'edge' ? 'gemini' : initTts.provider;
    _ttsBaseUrlCtrl = TextEditingController(
      text: initTts.baseUrl.isNotEmpty
          ? initTts.baseUrl
          : 'https://generativelanguage.googleapis.com',
    );
    _ttsApiKeyCtrl = TextEditingController();
    _ttsModelCtrl = TextEditingController(
      text: initTts.model.isNotEmpty ? initTts.model : 'gemini-3.8-flash-tts',
    );
    _ttsVoiceCtrl = TextEditingController(text: initTts.defaultVoice);
    Future.microtask(() async {
      await ref.read(characterVoiceProvider.notifier).refreshEngineStatus();
      if (!mounted) return;
      final latest = ref.read(characterVoiceProvider).userTtsConfig;
      setState(() {
        _ttsCustomEnabled = latest.enabled;
        if (latest.provider.isNotEmpty) _ttsProvider = latest.provider;
        if (latest.baseUrl.isNotEmpty) _ttsBaseUrlCtrl.text = latest.baseUrl;
        if (latest.model.isNotEmpty) _ttsModelCtrl.text = latest.model;
        if (latest.defaultVoice.isNotEmpty) {
          _ttsVoiceCtrl.text = latest.defaultVoice;
        }
      });
    });
    if (user != null && user.availableLlmModels.isNotEmpty) {
      _fetchedModels = user.availableLlmModels
          .map((id) => LlmModelOption(id: id, contextTokens: 131072))
          .toList();
    }
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _ttsBaseUrlCtrl.dispose();
    _ttsApiKeyCtrl.dispose();
    _ttsModelCtrl.dispose();
    _ttsVoiceCtrl.dispose();
    super.dispose();
  }

  void _applyTtsProviderPreset(String provider) {
    setState(() {
      _ttsProvider = provider;
      if (provider == 'gemini') {
        _ttsBaseUrlCtrl.text = 'https://generativelanguage.googleapis.com';
        _ttsModelCtrl.text = 'gemini-3.8-flash-tts';
      } else if (provider == 'openai') {
        _ttsBaseUrlCtrl.text = 'https://api.openai.com/v1';
        _ttsModelCtrl.text = 'gpt-4o-mini-tts';
      } else if (provider == 'fish') {
        _ttsBaseUrlCtrl.text = 'https://api.fish.audio';
        _ttsModelCtrl.text = 'speech-1.6';
      } else {
        _ttsBaseUrlCtrl.clear();
        _ttsModelCtrl.clear();
      }
    });
  }

  Future<void> _saveUserTtsConfig() async {
    if (_savingTts) return;
    setState(() => _savingTts = true);
    final err = await ref.read(characterVoiceProvider.notifier).saveUserTtsConfig(
          enabled: _ttsCustomEnabled,
          provider: _ttsProvider,
          baseUrl: _ttsBaseUrlCtrl.text,
          apiKey: _ttsApiKeyCtrl.text,
          model: _ttsModelCtrl.text,
          defaultVoice: _ttsVoiceCtrl.text,
        );
    if (!mounted) return;
    setState(() => _savingTts = false);
    if (err == null) {
      _ttsApiKeyCtrl.clear();
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(err ?? '角色情感配音 (TTS) 引擎设置已同步至云端')),
    );
  }

  Future<void> _queryModels() async {
    if (_queryingModels) return;
    setState(() => _queryingModels = true);
    final res = await ref
        .read(authControllerProvider.notifier)
        .fetchAvailableLlmModels(
          baseUrl: _baseUrlCtrl.text,
          apiKey: _apiKeyCtrl.text,
        );
    if (!mounted) return;
    setState(() => _queryingModels = false);
    if (res.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.error!)),
      );
      return;
    }
    setState(() {
      _fetchedModels = res.models;
      if (res.baseUrl != null && res.baseUrl!.isNotEmpty) {
        _baseUrlCtrl.text = res.baseUrl!;
      }
      if (_fetchedModels.isNotEmpty &&
          !_fetchedModels.any((m) => m.id == _modelCtrl.text.trim())) {
        _modelCtrl.text = _fetchedModels.first.id;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已查询到 ${_fetchedModels.length} 个可用模型，请选择后保存至云端'),
      ),
    );
    final picked = await showModelSwitcherSheet(
      context,
      ref,
      initialModels: _fetchedModels,
      currentModel: _modelCtrl.text.trim(),
      saveImmediately: false,
      queryBaseUrl: _baseUrlCtrl.text,
      queryApiKey: _apiKeyCtrl.text,
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      setState(() => _modelCtrl.text = picked);
    }
  }

  Future<void> _saveLlmConfig() async {
    setState(() => _savingLlm = true);
    final err =
        await ref.read(authControllerProvider.notifier).saveCustomLlmConfig(
              baseUrl: _baseUrlCtrl.text,
              apiKey: _apiKeyCtrl.text,
              model: _modelCtrl.text,
              availableModels: _fetchedModels.isNotEmpty
                  ? _fetchedModels.map((m) => m.id).toList()
                  : null,
            );
    if (!mounted) return;
    setState(() => _savingLlm = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(err ?? '大模型 API 渠道与模型列表已同步至云端')),
    );
  }

  Widget _buildUpdateAndCacheCard(
    TavernThemeTokens tokens,
    UiPreferences prefs,
  ) {
    return _SettingsGroupCard(
      title: '应用更新与本地缓存',
      blur: prefs.glassBlur,
      children: [
        if (supportsApkUpdate)
          ValueListenableBuilder<ApkUpdateProgress>(
            valueListenable: apkUpdateProgress,
            builder: (context, progress, _) {
              final isDownloading = progress.isActiveDownload;
              final isReady = progress.stage == ApkUpdateStage.readyToInstall;
              final titleText = isReady
                  ? '新版本 Build #${progress.release?.build ?? ''} 已就绪'
                  : (isDownloading
                      ? '后台下载更新中 · Build #${progress.release?.build ?? ''}'
                      : '检查应用更新');
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      isReady
                          ? Icons.install_mobile_rounded
                          : (isDownloading
                              ? Icons.downloading_rounded
                              : Icons.system_update_rounded),
                      color: tokens.accent,
                    ),
                    title: Text(
                      titleText,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: isReady ? tokens.accent : tokens.primaryText,
                      ),
                    ),
                    subtitle: Text(
                      progress.progressSummary,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                      ),
                    ),
                    trailing: isReady
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '安装',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : Icon(
                            Icons.chevron_right_rounded,
                            color: tokens.secondaryText,
                          ),
                    onTap: isReady
                        ? promptInstallDownloadedApk
                        : () => checkApkUpdate(manual: true),
                  ),
                  if (isDownloading)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          minHeight: 3.5,
                          value: progress.fraction,
                          color: tokens.accent,
                          backgroundColor:
                              tokens.glassBorder.withOpacityCompat(0.45),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        if (supportsApkUpdate && supportsPortraitCache)
          const Divider(height: 12),
        if (supportsPortraitCache) const MediaCacheTile(compact: true),
      ],
    );
  }

  Widget _buildLlmApiCard(
    TavernThemeTokens tokens,
    UiPreferences prefs,
    TavernUser? user,
  ) {
    return _SettingsGroupCard(
      title: '云端大模型 API 渠道 (${TavernApiClient.instance.baseUrl})',
      blur: prefs.glassBlur,
      children: [
        TextField(
          controller: _baseUrlCtrl,
          style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
          decoration: InputDecoration(
            isDense: true,
            labelText: 'OpenAI 兼容接口地址 (Base URL)',
            hintText: 'https://api.deepseek.com/v1',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(11),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _apiKeyCtrl,
          obscureText: true,
          style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
          decoration: InputDecoration(
            isDense: true,
            labelText: user?.hasCustomLlm == true
                ? 'API Key（已配置，留空保持原密钥或输入新密钥覆盖）'
                : 'API Key（如 sk-...）',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(11),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: tokens.accent,
                  side: BorderSide(
                    color: tokens.accent.withOpacityCompat(0.55),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: _queryingModels ? null : _queryModels,
                icon: _queryingModels
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.manage_search_rounded, size: 18),
                label: Text(
                  _queryingModels
                      ? '正在查询可用模型…'
                      : _fetchedModels.isEmpty
                          ? '查询可用模型'
                          : '重新查询模型',
                ),
              ),
            ),
            if (_fetchedModels.isNotEmpty) ...[
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: () async {
                  final picked = await showModelSwitcherSheet(
                    context,
                    ref,
                    initialModels: _fetchedModels,
                    currentModel: _modelCtrl.text.trim(),
                    saveImmediately: false,
                    queryBaseUrl: _baseUrlCtrl.text,
                    queryApiKey: _apiKeyCtrl.text,
                  );
                  if (picked != null && picked.isNotEmpty && mounted) {
                    setState(() => _modelCtrl.text = picked);
                  }
                },
                icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                label: Text('选择 (${_fetchedModels.length})'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _modelCtrl,
          style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
          decoration: InputDecoration(
            isDense: true,
            labelText: '当前选用模型 (Model)',
            hintText: '查询后点选，或手动输入模型名',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(11),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: tokens.accent,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: _savingLlm ? null : _saveLlmConfig,
            icon: const Icon(Icons.cloud_done_outlined, size: 17),
            label: Text(_savingLlm ? '保存中…' : '保存模型渠道到云端账号'),
          ),
        ),
      ],
    );
  }

  Widget _buildThemePreferenceCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    UiPreferencesNotifier prefsNotifier,
    TavernUser? user, {
    required bool isDesktop,
  }) {
    final visiblePresets = TavernThemePreset.values.where((preset) {
      if (user?.gender == 'female') return preset.isHusbandTheme;
      if (user?.gender == 'male') return !preset.isHusbandTheme;
      return true;
    }).toList();

    return _SettingsGroupCard(
      title: user?.gender == 'female'
          ? '主题与视觉风格（女生专属 · 心动男神）'
          : user?.gender == 'male'
              ? '主题与视觉风格（男生专属 · 少女与经典）'
              : '主题与视觉风格',
      blur: prefs.glassBlur,
      children: [
        Text(
          '账号性别与主题分区（切换后自动跳转对应风格与 APP 图标）',
          style: TextStyle(fontSize: 12, color: tokens.secondaryText),
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: 'male',
              label: Text(
                '男生',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.male_rounded, size: 15),
            ),
            ButtonSegment(
              value: 'female',
              label: Text(
                '女生',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.female_rounded, size: 15),
            ),
            ButtonSegment(
              value: '',
              label: Text(
                '全部',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.auto_awesome_outlined, size: 14),
            ),
          ],
          selected: {
            (user?.gender == 'male' || user?.gender == 'female')
                ? user!.gender
                : '',
          },
          onSelectionChanged: (selected) async {
            final nextGender = selected.first;
            final err = await ref
                .read(authControllerProvider.notifier)
                .updateGender(nextGender);
            if (!context.mounted) return;
            final label = nextGender == 'female'
                ? '已切换为「女生 · 心动男神主题与金发帅哥图标」'
                : nextGender == 'male'
                    ? '已切换为「男生 · 少女与经典主题」'
                    : '已切换为「显示全部 ${TavernThemePreset.values.length} 套主题」';
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(err ?? label)),
            );
          },
        ),
        const Divider(height: 20),
        if (isDesktop)
          LayoutBuilder(
            builder: (ctx, c) {
              final cols = c.maxWidth >= 460 ? 2 : 1;
              final itemW =
                  cols == 2 ? (c.maxWidth - 10) / 2 : c.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 9,
                children: visiblePresets.map((preset) {
                  final selected = prefs.preset == preset;
                  final presetTokens = tokensForPreset(preset);
                  return SizedBox(
                    width: itemW,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => prefsNotifier.setPreset(preset),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
                        decoration: BoxDecoration(
                          color: selected
                              ? tokens.accent.withOpacityCompat(
                                  tokens.isDark ? 0.18 : 0.11,
                                )
                              : tokens.surfaceGlass.withOpacityCompat(
                                  tokens.isDark ? 0.45 : 0.65,
                                ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected
                                ? tokens.accent
                                : tokens.glassBorder,
                            width: selected ? 1.5 : 1.0,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(9),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    presetTokens.accent,
                                    presetTokens.secondaryAccent,
                                  ],
                                ),
                                border: Border.all(
                                  color: Colors.white.withOpacityCompat(0.45),
                                  width: 1,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: selected
                                  ? const Icon(
                                      Icons.check_rounded,
                                      size: 15,
                                      color: Colors.white,
                                    )
                                  : null,
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          preset.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.8,
                                            fontWeight: selected
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        preset.effectBadgeLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          color: tokens.accent,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 1.5),
                                  Text(
                                    preset.subtitle,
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
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          )
        else
          ...visiblePresets.map((preset) {
            final selected = prefs.preset == preset;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? tokens.accent : tokens.secondaryText,
                size: 20,
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      preset.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    preset.effectBadgeLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: tokens.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              subtitle: Text(
                preset.subtitle,
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              onTap: () => prefsNotifier.setPreset(preset),
            );
          }),
      ],
    );
  }

  Widget _buildTypographyAndBackgroundCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    UiPreferencesNotifier prefsNotifier,
  ) {
    return _SettingsGroupCard(
      title: '自定义背景与对话排版',
      blur: prefs.glassBlur,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.wallpaper_rounded, color: tokens.accent),
          title: Text(
            '自定义首页 / 侧边栏 / 聊天室背景',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            prefs.hasAnyCustomBackground
                ? '已设置自定义背景（支持动态 WebP / GIF / MP4 / Live2D）'
                : '支持上传动态 WebP / GIF / MP4、Live2D 或静态高清壁纸',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showCustomBackgroundSheet(context),
        ),
        const Divider(height: 18),
        Text(
          '切换应用图标 (APP Icon)',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Android 手机端可动态切换桌面 App 图标（部分系统需返回桌面等待 1~3 秒刷新）；网页端同步切换标签页图标',
          style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
        ),
        const SizedBox(height: 10),
        Row(
          children: AppIconStyle.values.map((style) {
            final selected = prefs.appIconStyle == style;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: style == AppIconStyle.values.first ? 10 : 0,
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () {
                    prefsNotifier.setAppIconStyle(style);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          '已切换桌面与应用图标为「${style.label}」（返回手机桌面稍候生效）',
                        ),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: selected
                          ? tokens.accent.withOpacityCompat(0.12)
                          : tokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected ? tokens.accent : tokens.glassBorder,
                        width: selected ? 1.6 : 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: Image.asset(
                            style.previewAsset,
                            width: 44,
                            height: 44,
                            fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                style.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                selected ? '使用中 ✓' : '点击切换',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                  color: selected
                                      ? tokens.accent
                                      : tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        if (kIsWeb) ...[
          const Divider(height: 18),
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(Icons.phone_iphone_rounded, color: tokens.accent),
            title: Text(
              '安装到 iPhone / iPad 桌面（iOS 全屏 APP）',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              '查看 Safari 添加到主屏幕 3 步指南，免签名、永不过期',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            trailing: Icon(
              Icons.chevron_right_rounded,
              color: tokens.secondaryText,
            ),
            onTap: () => showIosPwaInstallGuideSheet(context),
          ),
        ],
        const Divider(height: 18),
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
              label: Text(
                '沉浸小说模式',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.auto_stories_outlined, size: 15),
            ),
            ButtonSegment(
              value: ReadingMode.bubble,
              label: Text(
                '现代气泡模式',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.chat_bubble_outline_rounded, size: 15),
            ),
          ],
          selected: {prefs.readingMode},
          onSelectionChanged: (s) => prefsNotifier.setReadingMode(s.first),
        ),
        const SizedBox(height: 16),
        _SettingSlider(
          label: '默认正文字号',
          valueLabel: prefs.fontSize.toStringAsFixed(1),
          value: prefs.fontSize,
          min: 13.0,
          max: 21.0,
          accent: tokens.accent,
          onChanged: prefsNotifier.setFontSize,
        ),
        _SettingSlider(
          label: '聊天页立绘压暗遮罩',
          valueLabel: '${(prefs.backdropDim * 100).round()}%',
          value: prefs.backdropDim,
          min: 0.15,
          max: 0.85,
          accent: tokens.accent,
          onChanged: prefsNotifier.setBackdropDim,
        ),
        _SettingSlider(
          label: '全局毛玻璃模糊强度',
          valueLabel: prefs.glassBlur.toStringAsFixed(0),
          value: prefs.glassBlur,
          min: 4.0,
          max: 28.0,
          accent: tokens.accent,
          onChanged: prefsNotifier.setGlassBlur,
        ),
        const Divider(height: 20),
        Text(
          '主题氛围特效强度（8 系电影级粒子与光影）',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 8),
        SegmentedButton<AmbientEffectLevel>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: AmbientEffectLevel.minimal,
              label: Text(
                '极简',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: AmbientEffectLevel.standard,
              label: Text(
                '精致',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: AmbientEffectLevel.vivid,
              label: Text(
                '华丽',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          selected: {prefs.effectLevel},
          onSelectionChanged: (s) => prefsNotifier.setEffectLevel(s.first),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeThumbColor: tokens.accent,
          title: Text(
            '静态立绘 / 壁纸 2.5D 微呼吸律动',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '赋予静态立绘与 1080P 壁纸柔和呼吸感（动态 WebP/MP4/Live2D 自动跳过）',
            style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
          ),
          value: prefs.portraitBreathing,
          onChanged: prefsNotifier.setPortraitBreathing,
        ),
      ],
    );
  }

  Widget _buildCharacterVoiceTtsCard(
    TavernThemeTokens tokens,
    UiPreferences prefs,
  ) {
    final voiceState = ref.watch(characterVoiceProvider);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);

    return _SettingsGroupCard(
      title: '角色情感配音 (TTS) 与朗读偏好',
      blur: prefs.glassBlur,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.10),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.26)),
          ),
          child: Row(
            children: [
              Icon(Icons.record_voice_over_rounded, size: 17, color: tokens.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '当前生效引擎：${voiceState.activeEngineDisplayName}',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeThumbColor: tokens.accent,
          title: Text(
            '剧情写完后自动朗读角色台词',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '开启后角色每次回复结束自动结合动作情绪开口演播',
            style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
          ),
          value: voiceState.autoSpeakReplies,
          onChanged: voiceCtrl.setAutoSpeakReplies,
        ),
        const SizedBox(height: 6),
        SegmentedButton<VoiceReadMode>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: VoiceReadMode.dialogueOnly,
              label: Text(
                '仅演台词',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: VoiceReadMode.fullStory,
              label: Text(
                '旁白+台词全文',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          selected: {voiceState.preferredReadMode},
          onSelectionChanged: (s) => voiceCtrl.setPreferredReadMode(s.first),
        ),
        const Divider(height: 18),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeThumbColor: tokens.accent,
          title: Text(
            '覆盖使用我的个人私有 TTS 渠道（可选）',
            style: TextStyle(
              fontSize: 13.2,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '关闭时自动使用站长官方配音引擎或内置免费微软神经语音',
            style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
          ),
          value: _ttsCustomEnabled,
          onChanged: (v) => setState(() => _ttsCustomEnabled = v),
        ),
        if (_ttsCustomEnabled) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 6,
            children: [
              for (final item in const [
                ('gemini', 'Gemini 3.8 TTS'),
                ('openai', 'OpenAI / CosyVoice'),
                ('fish', 'Fish Audio'),
                ('edge', '免费神经语音'),
              ])
                ChoiceChip(
                  label: Text(item.$2, style: const TextStyle(fontSize: 11.5)),
                  selected: _ttsProvider == item.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _applyTtsProviderPreset(item.$1),
                ),
            ],
          ),
          if (_ttsProvider != 'edge') ...[
            const SizedBox(height: 10),
            TextField(
              controller: _ttsBaseUrlCtrl,
              style: TextStyle(fontSize: 13, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'TTS 接口地址 (Base URL)',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
            ),
            const SizedBox(height: 9),
            TextField(
              controller: _ttsModelCtrl,
              style: TextStyle(fontSize: 13, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                labelText: '语音模型名称 (Model)',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
            ),
            const SizedBox(height: 9),
            TextField(
              controller: _ttsApiKeyCtrl,
              obscureText: true,
              style: TextStyle(fontSize: 13, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                labelText: voiceState.userTtsConfig.hasApiKey
                    ? 'TTS API Key（已配置 ${voiceState.userTtsConfig.apiKeyMasked}，留空保持不变）'
                    : 'TTS API Key',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
            ),
            const SizedBox(height: 9),
            TextField(
              controller: _ttsVoiceCtrl,
              style: TextStyle(fontSize: 13, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                labelText: '默认音色 / Reference ID（选填）',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: tokens.accent,
              side: BorderSide(color: tokens.accent.withOpacityCompat(0.5)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: _savingTts ? null : _saveUserTtsConfig,
            icon: const Icon(Icons.save_outlined, size: 17),
            label: Text(_savingTts ? '保存中…' : '保存语音演绎引擎配置'),
          ),
        ),
      ],
    );
  }

  Widget _buildAccountSecurityCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    TavernUser? user,
  ) {
    return _SettingsGroupCard(
      title: '帮助、账号与安全',
      blur: prefs.glassBlur,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.menu_book_rounded, color: tokens.accent),
          title: Text(
            '墨屿酒馆 · 新手指南与使用说明书',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '3 分钟快速开玩、角色卡/世界书防踩坑与省费 FAQ',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => context.push('/guide'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.badge_outlined, color: tokens.accent),
          title: Text(
            '编辑旅人名片与 {{user}} 人设',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          subtitle: Text(
            user?.nickname ?? '旅人',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showUserProfileSheet(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            Icons.verified_user_outlined,
            color: user?.twoFactorEnabled == true
                ? const Color(0xFF10B981)
                : tokens.accent,
          ),
          title: Text(
            '双重验证 (2FA) 账号保护',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          subtitle: Text(
            user?.twoFactorEnabled == true
                ? '已开启 TOTP 动态验证器保护'
                : '未开启 · 建议绑定验证器提升账号安全',
            style: TextStyle(
              fontSize: 12,
              color: user?.twoFactorEnabled == true
                  ? const Color(0xFF10B981)
                  : tokens.secondaryText,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showTwoFactorSettingsSheet(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.lock_reset_rounded, color: tokens.accent),
          title: Text(
            '修改登录密码',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showChangePasswordSheet(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(
            Icons.logout_rounded,
            color: Colors.redAccent,
          ),
          title: const Text(
            '退出当前账号',
            style: TextStyle(fontSize: 14, color: Colors.redAccent),
          ),
          onTap: () => ref.read(authControllerProvider.notifier).logout(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final user = ref.watch(authControllerProvider).user;
    final isDesktop = isDesktopTavernLayout(context);

    if (isDesktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1200,
          stageKey: const Key('desktop_settings_stage'),
          title: '外观与全局设置',
          subtitle: '云端大模型 API 渠道 · 二次元主题装扮偏好 · 对话排版与账号安全中心',
          glyph: TavernVectorGlyph.settings,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 左栏：应用更新/缓存 + 云端大模型 API 渠道 + 账号安全
                Expanded(
                  flex: 10,
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.only(right: 4, bottom: 20),
                    children: [
                      if (supportsApkUpdate || supportsPortraitCache) ...[
                        _buildUpdateAndCacheCard(tokens, prefs),
                        const SizedBox(height: 16),
                      ],
                      _buildLlmApiCard(tokens, prefs, user),
                      const SizedBox(height: 16),
                      _buildCharacterVoiceTtsCard(tokens, prefs),
                      const SizedBox(height: 16),
                      _buildAccountSecurityCard(context, tokens, prefs, user),
                    ],
                  ),
                ),
                const SizedBox(width: 20),
                // 右栏：2 列高颜值主题色标选择网格 + 自定义背景与排版微调
                Expanded(
                  flex: 11,
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.only(right: 4, bottom: 20),
                    children: [
                      _buildThemePreferenceCard(
                        context,
                        tokens,
                        prefs,
                        prefsNotifier,
                        user,
                        isDesktop: true,
                      ),
                      const SizedBox(height: 16),
                      _buildTypographyAndBackgroundCard(
                        context,
                        tokens,
                        prefs,
                        prefsNotifier,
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

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          onPressed: () => context.pop(),
        ),
        title: const Text(
          '外观与全局设置',
          style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
        children: [
          if (supportsApkUpdate || supportsPortraitCache) ...[
            _buildUpdateAndCacheCard(tokens, prefs),
            const SizedBox(height: 16),
          ],
          _buildLlmApiCard(tokens, prefs, user),
          const SizedBox(height: 16),
          _buildCharacterVoiceTtsCard(tokens, prefs),
          const SizedBox(height: 16),
          _buildThemePreferenceCard(
            context,
            tokens,
            prefs,
            prefsNotifier,
            user,
            isDesktop: false,
          ),
          const SizedBox(height: 16),
          _buildTypographyAndBackgroundCard(
            context,
            tokens,
            prefs,
            prefsNotifier,
          ),
          const SizedBox(height: 16),
          _buildAccountSecurityCard(context, tokens, prefs, user),
        ],
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({
    required this.title,
    required this.blur,
    required this.children,
  });

  final String title;
  final double blur;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return RepaintBoundary(
      child: GlassSurface(
        enableBlur: false,
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(tokens.isDark ? 0.18 : 0.045),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                  letterSpacing: 0.3,
                ),
              ),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
    ),
    );
  }
}

class _SettingSlider extends StatelessWidget {
  const _SettingSlider({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.accent,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final Color accent;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            ),
            Text(
              valueLabel,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          activeColor: accent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
