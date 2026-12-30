import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../domain/arcadia_models.dart';
import 'widgets/arcadia_character_detail_panel.dart';
import 'widgets/arcadia_external_login_dialog.dart';
import 'widgets/arcadia_task_hall_bridge_dialog.dart';
import 'widgets/arcadia_world_full_panel.dart';

typedef ArcadiaBootstrapLoader = Future<Map<String, dynamic>> Function(
  String characterId,
  bool syncUpstream,
);

/// 墨屿酒馆原生「阿卡狄亚终端」（深度对齐 QingyuanSTUDIO/ArcadiaItemWorkshop-v2）：
/// - 顶部 7 大模块导航：人物 / 物品 / 阿卡狄亚网络 / 任务 / 世界 / 档案 / 工具 + AI 编辑 + 设置；
/// - 宽屏（≥760px）自动舒展为左人物列 + 中物品网格 + 右详情抽屉三栏布局，窄栏（320~759px）自动紧凑堆叠零溢出；
/// - 实时跟随 GitHub 上游仓库 QingyuanSTUDIO/ArcadiaItemWorkshop-v2 同步版本号、11 大词库与常驻条目。
class ArcadiaTerminalView extends StatefulWidget {
  const ArcadiaTerminalView({
    super.key,
    required this.characterId,
    required this.accentColor,
    this.compact = false,
    this.refreshNonce = 0,
    this.initialTab,
    this.onClose,
    this.onStateChanged,
    this.bootstrapLoaderOverride,
    this.initialWorkshopItemsOverride,
  });

  final String characterId;
  final Color accentColor;
  final bool compact;
  /// 外部大窗修改或关闭后递增该值，停靠栏内副本将自动静默刷新保持同步
  final int refreshNonce;
  /// 可选初始页签（如从任务大厅一键接取后直接跳转至 quests）
  final String? initialTab;
  /// 当作为弹窗呈现时，由顶栏右侧自然排布关闭按钮（避免外层 Stack 叠盖同步按钮）
  final VoidCallback? onClose;
  final VoidCallback? onStateChanged;
  final ArcadiaBootstrapLoader? bootstrapLoaderOverride;
  final List<ArcadiaWorkshopItem>? initialWorkshopItemsOverride;

  @override
  State<ArcadiaTerminalView> createState() => _ArcadiaTerminalViewState();
}

class _ArcadiaTerminalViewState extends State<ArcadiaTerminalView> {
  static const List<(String id, String label, IconData icon)> _tabs = [
    ('characters', '人物', Icons.person_outline_rounded),
    ('items', '物品', Icons.inventory_2_outlined),
    ('network', '阿卡狄亚网络', Icons.public_rounded),
    ('quests', '任务', Icons.edit_note_rounded),
    ('world', '世界', Icons.map_outlined),
    ('archive', '档案', Icons.menu_book_outlined),
    ('tools', '工具', Icons.build_outlined),
  ];

  String _activeTab = 'items';
  bool _loading = true;
  bool _saving = false;
  bool _syncingUpstream = false;
  bool _syncingDb = false;
  bool _sessionUnavailable = false;
  String? _error;
  int _bootstrapReqSeq = 0;

  // 网络模式：auto（连上原服自动走原服，否则本地）| external（强制原插件服）| local（墨屿本地服）
  String _networkSourcePref = 'auto';
  String _lastNetworkSource = 'local';
  String? _networkAuthHint;
  final Set<String> _expandedQuestRuleIds = <String>{};

  ArcadiaUpstreamInfo _upstream = const ArcadiaUpstreamInfo();
  ArcadiaCreatorProfile _profile = const ArcadiaCreatorProfile();
  ArcadiaSessionState _state = const ArcadiaSessionState();

  // 物品页状态
  bool _bagTabEquipped = false;
  String _itemCategoryFilter = '全部';
  String _itemSearch = '';
  String? _selectedItemId;
  final TextEditingController _globalSearchCtrl = TextEditingController();

  // 阿卡狄亚网络子视图：channel | workshop | upload | mine
  String _networkSubTab = 'channel';
  bool _announcementExpanded = false;
  bool _loadingChannel = false;
  bool _loadingWorkshop = false;
  int _channelReqSeq = 0;
  int _workshopReqSeq = 0;
  List<ArcadiaChannelMessageItem> _channelMessages =
      const <ArcadiaChannelMessageItem>[];
  String _channelIdentityMode = 'character';
  final TextEditingController _channelNameCtrl = TextEditingController();
  final TextEditingController _channelWorldCtrl = TextEditingController();
  final TextEditingController _channelInputCtrl = TextEditingController();
  final ScrollController _channelScrollCtrl = ScrollController();
  bool _sendingChannel = false;

  // 创意工坊筛选
  List<ArcadiaWorkshopItem> _workshopItems = const <ArcadiaWorkshopItem>[];
  String _workshopCat = '全部';
  String _workshopQuality = '全部';
  String _workshopScope = 'all';
  String _workshopSearch = '';
  final TextEditingController _workshopSearchCtrl = TextEditingController();
  bool _publishingItem = false;

  // 任务领奖 & 工坊收录防连点 / 会话级已收录兜底集合（按数据源+原服地址+账号隔离防串台）
  final Set<String> _claimingQuestIds = <String>{};
  final Set<String> _collectingItemIds = <String>{};
  final Set<String> _sessionOwnedWorkshopKeys = <String>{};

  String _workshopOwnedCacheKey(String src, String itemId) {
    if (src == 'external') {
      final url = _profile.externalServerUrl.trim().toLowerCase();
      final user = _profile.externalUsername.trim().toLowerCase();
      return 'external|$url|$user|$itemId';
    }
    return 'local|$itemId';
  }

  // 世界页持久化控制器（避免 build 重建泄漏）
  final TextEditingController _worldDayCtrl = TextEditingController();
  final TextEditingController _worldRegionCtrl = TextEditingController();
  final TextEditingController _worldVisCtrl = TextEditingController();
  final TextEditingController _worldWeatherCtrl = TextEditingController();
  final TextEditingController _worldSceneCtrl = TextEditingController();

  // 工具页外接上游服务器持久化控制器
  final TextEditingController _extServerUrlCtrl = TextEditingController();
  final TextEditingController _extServerTokenCtrl = TextEditingController();
  bool _savingExternalServer = false;

  // 档案页缓存
  Map<String, dynamic>? _archiveData;
  bool _loadingArchive = false;

  bool get _hasBoundCharacter =>
      widget.characterId.trim().isNotEmpty && !_sessionUnavailable;

  void _syncWorldControllers(ArcadiaWorldState w) {
    _worldDayCtrl.text = w.dayLabel;
    _worldRegionCtrl.text = w.region;
    _worldVisCtrl.text = w.visibility;
    _worldWeatherCtrl.text = w.weather;
    _worldSceneCtrl.text = w.sceneDesc;
  }

  void _scrollChannelToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_channelScrollCtrl.hasClients) return;
      final maxExtent = _channelScrollCtrl.position.maxScrollExtent;
      if (maxExtent > 0) {
        unawaited(
          _channelScrollCtrl.animateTo(
            maxExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  Color get _rose => const Color(0xFFF472B6);
  Color get _gold => const Color(0xFFF59E0B);

  @override
  void initState() {
    super.initState();
    if (widget.initialTab != null &&
        _tabs.any((t) => t.$1 == widget.initialTab)) {
      _activeTab = widget.initialTab!;
    }
    unawaited(_bootstrap(syncUpstream: false));
  }

  @override
  void didUpdateWidget(covariant ArcadiaTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != null &&
        widget.initialTab != oldWidget.initialTab &&
        _tabs.any((t) => t.$1 == widget.initialTab)) {
      _activeTab = widget.initialTab!;
    }
    if (oldWidget.characterId != widget.characterId) {
      _selectedItemId = null;
      _itemCategoryFilter = '全部';
      _archiveData = null;
      _sessionUnavailable = false;
      _claimingQuestIds.clear();
      unawaited(_bootstrap(syncUpstream: false));
    } else if (oldWidget.refreshNonce != widget.refreshNonce) {
      unawaited(_bootstrap(syncUpstream: false, silent: true));
    }
  }

  @override
  void dispose() {
    _globalSearchCtrl.dispose();
    _channelNameCtrl.dispose();
    _channelWorldCtrl.dispose();
    _channelInputCtrl.dispose();
    _channelScrollCtrl.dispose();
    _workshopSearchCtrl.dispose();
    _worldDayCtrl.dispose();
    _worldRegionCtrl.dispose();
    _worldVisCtrl.dispose();
    _worldWeatherCtrl.dispose();
    _worldSceneCtrl.dispose();
    _extServerUrlCtrl.dispose();
    _extServerTokenCtrl.dispose();
    _upNameCtrl.dispose();
    _upSummaryCtrl.dispose();
    _upEffectsCtrl.dispose();
    _upPriceCtrl.dispose();
    _upPointPriceCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 12.2)),
          behavior: SnackBarBehavior.floating,
          backgroundColor: isError ? const Color(0xFFDC2626) : null,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _bootstrap({
    required bool syncUpstream,
    bool silent = false,
  }) async {
    final seq = ++_bootstrapReqSeq;
    if (!silent) {
      setState(() {
        if (syncUpstream) {
          _syncingUpstream = true;
        } else {
          _loading = true;
        }
        _error = null;
      });
    }
    try {
      Map<String, dynamic> data;
      var degradedReadOnly = widget.characterId.trim().isEmpty;
      if (widget.bootstrapLoaderOverride != null) {
        data = await widget.bootstrapLoaderOverride!(
          widget.characterId,
          syncUpstream,
        );
      } else {
        final cid = widget.characterId.trim();
        final q =
            '/api/arcadia/bootstrap?characterId=${Uri.encodeQueryComponent(cid)}'
            '${syncUpstream ? '&syncUpstream=true' : ''}';
        try {
          data = await TavernApiClient.instance.getJson(q);
        } catch (firstErr) {
          // 若当前角色已被删或不存在，自动降级拉取无会话只读视图，仍可畅游万界频道与工坊
          if (cid.isNotEmpty &&
              (firstErr.toString().contains('404') ||
                  firstErr.toString().contains('角色不存在'))) {
            degradedReadOnly = true;
            final fallbackQ =
                '/api/arcadia/bootstrap${syncUpstream ? '?syncUpstream=true' : ''}';
            data = await TavernApiClient.instance.getJson(fallbackQ);
          } else {
            rethrow;
          }
        }
      }
      if (!mounted || seq != _bootstrapReqSeq) return;
      final upstream = data['upstream'] is Map
          ? ArcadiaUpstreamInfo.fromJson(
              Map<String, dynamic>.from(data['upstream'] as Map),
            )
          : const ArcadiaUpstreamInfo();
      final profile = data['profile'] is Map
          ? ArcadiaCreatorProfile.fromJson(
              Map<String, dynamic>.from(data['profile'] as Map),
            )
          : const ArcadiaCreatorProfile();
      final state = data['state'] is Map
          ? ArcadiaSessionState.fromJson(
              Map<String, dynamic>.from(data['state'] as Map),
            )
          : const ArcadiaSessionState();

      final selChar = state.selectedCharacter;
      if (_channelNameCtrl.text.trim().isEmpty && selChar != null) {
        _channelNameCtrl.text = selChar.name;
      }
      if (_channelWorldCtrl.text.trim().isEmpty &&
          state.world.region.trim().isNotEmpty) {
        _channelWorldCtrl.text = state.world.region;
      }
      if (_extServerUrlCtrl.text.trim().isEmpty &&
          profile.externalServerUrl.trim().isNotEmpty) {
        _extServerUrlCtrl.text = profile.externalServerUrl;
      }
      _syncWorldControllers(state.world);
      setState(() {
        _upstream = upstream;
        _profile = profile;
        _state = state;
        _sessionUnavailable = degradedReadOnly;
        if (selChar != null) {
          final stillHas = selChar.items.any((it) => it.id == _selectedItemId);
          if (!stillHas) {
            _selectedItemId =
                selChar.items.isNotEmpty ? selChar.items.first.id : null;
          }
        } else {
          _selectedItemId = null;
        }
        _loading = false;
        _syncingUpstream = false;
      });
      if (widget.bootstrapLoaderOverride == null) {
        if (_activeTab == 'network') {
          if (_networkSubTab == 'channel') {
            unawaited(_loadChannelMessages());
          } else if (_networkSubTab == 'workshop' || _networkSubTab == 'mine') {
            unawaited(_loadWorkshop(mineOnly: _networkSubTab == 'mine'));
          }
        } else if (_activeTab == 'archive') {
          unawaited(_loadArchive());
        }
      }
      if (syncUpstream) {
        _snack(
          upstream.syncError.isNotEmpty
              ? upstream.syncError
              : '已同步上游 ArcadiaItemWorkshop-v2 v${upstream.version}',
        );
      }
    } catch (e) {
      if (!mounted || seq != _bootstrapReqSeq) return;
      setState(() {
        if (!silent) {
          _error = '阿卡狄亚终端初始化失败：$e';
        }
        _loading = false;
        _syncingUpstream = false;
      });
    }
  }

  Future<void> _persistState(ArcadiaSessionState next, {String? toast}) async {
    if (widget.bootstrapLoaderOverride == null && !_hasBoundCharacter) {
      _snack('当前未绑定有效角色会话，请从角色聊天室内打开终端后再保存修改', isError: true);
      return;
    }
    final prevState = _state;
    setState(() {
      _state = next;
      _saving = true;
    });
    if (widget.bootstrapLoaderOverride != null) {
      setState(() => _saving = false);
      if (toast != null) _snack(toast);
      return;
    }
    try {
      final resp = await TavernApiClient.instance.putJson(
        '/api/arcadia/session/${Uri.encodeComponent(widget.characterId.trim())}/state',
        <String, dynamic>{'state': next.toJson()},
      );
      if (!mounted) return;
      if (resp['state'] is Map) {
        final serverState = ArcadiaSessionState.fromJson(
          Map<String, dynamic>.from(resp['state'] as Map),
        );
        setState(() => _state = serverState);
        _syncWorldControllers(serverState.world);
      }
      widget.onStateChanged?.call();
      if (toast != null) _snack(toast);
    } catch (e) {
      if (!mounted) return;
      // 保存失败立刻回滚到先前一致状态，杜绝本地假成功
      setState(() => _state = prevState);
      _syncWorldControllers(prevState.world);
      _snack('保存终端状态失败（已撤销修改）：$e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String get _effectiveNetworkSource {
    if (_networkSourcePref == 'local') return 'local';
    if (_networkSourcePref == 'external') return 'external';
    return _profile.externalConnected ? 'external' : 'local';
  }

  int get _activeNetworkPoints =>
      _effectiveNetworkSource == 'external' && _profile.externalConnected
          ? _profile.externalPoints
          : _profile.points;

  Future<void> _syncFromDatabase() async {
    if (widget.bootstrapLoaderOverride != null) {
      _snack('当前处于离线预览模式');
      return;
    }
    if (!_hasBoundCharacter) {
      _snack('请先在角色聊天会话中打开阿卡狄亚终端后再拉取数据库', isError: true);
      return;
    }
    if (_syncingDb) return;
    setState(() => _syncingDb = true);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/session/${Uri.encodeComponent(widget.characterId.trim())}/sync-from-db?forceRefresh=true',
        const <String, dynamic>{},
      );
      if (!mounted) return;
      if (res['state'] is Map) {
        final nextState = ArcadiaSessionState.fromJson(
          Map<String, dynamic>.from(res['state'] as Map),
        );
        setState(() => _state = nextState);
        _syncWorldControllers(nextState.world);
        widget.onStateChanged?.call();
      }
      final stats = res['stats'] is Map
          ? Map<String, dynamic>.from(res['stats'] as Map)
          : const <String, dynamic>{};
      final charsCount = stats['charactersTotal'] ?? _state.characters.length;
      final locsCount = stats['locationsTotal'] ?? _state.world.locations.length;
      final wbEntries = stats['worldbookEntriesTotal'] ??
          _state.world.coverage.worldbookEntriesTotal;
      final removed = (stats['removedCardTitleCharacters'] as num?)?.toInt() ?? 0;
      _snack(
        '已同步：人物 $charsCount 位，世界书 $wbEntries 条，地点 $locsCount 处'
        '${removed > 0 ? '（已自动清理 $removed 条误识别卡名）' : ''}',
      );
    } catch (e) {
      _snack('从数据库拉取失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _syncingDb = false);
    }
  }

  Future<void> _openExternalLoginDialog() async {
    final updated = await showDialog<ArcadiaCreatorProfile>(
      context: context,
      builder: (_) => ArcadiaExternalLoginDialog(
        initialServerUrl: _profile.externalServerUrl,
        initialUsername: _profile.externalUsername,
        roseColor: _rose,
      ),
    );
    if (!mounted || updated == null) return;
    setState(() {
      _profile = updated;
      _extServerUrlCtrl.text = updated.externalServerUrl;
      _networkSourcePref = 'external';
      _networkAuthHint = null;
      _sessionOwnedWorkshopKeys.removeWhere((k) => k.startsWith('external|'));
    });
    _snack('已成功登录原插件服务器（${updated.externalUsername}），正在同步频道与兑换中心…');
    if (_networkSubTab == 'channel') {
      unawaited(_loadChannelMessages());
    } else if (_networkSubTab == 'workshop' || _networkSubTab == 'mine') {
      unawaited(_loadWorkshop(mineOnly: _networkSubTab == 'mine'));
    }
  }

  Future<void> _logoutExternalServer() async {
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/external/logout',
        const <String, dynamic>{},
      );
      if (!mounted) return;
      setState(() {
        if (res['profile'] is Map) {
          _profile = ArcadiaCreatorProfile.fromJson(
            Map<String, dynamic>.from(res['profile'] as Map),
          );
        } else {
          _profile = _profile.copyWith(
            hasExternalToken: false,
            externalConnected: false,
            externalUsername: '',
            externalPoints: 0,
          );
        }
        _networkSourcePref = 'local';
        _networkAuthHint = null;
        _sessionOwnedWorkshopKeys.removeWhere((k) => k.startsWith('external|'));
      });
      _snack('已退出原插件服务器并切换回墨屿本地服（已收录物品仍保留在本地市场中）');
      if (_archiveData != null) {
        unawaited(_loadArchive());
      }
      if (_networkSubTab == 'channel') {
        unawaited(_loadChannelMessages());
      } else if (_networkSubTab == 'workshop' || _networkSubTab == 'mine') {
        unawaited(_loadWorkshop(mineOnly: _networkSubTab == 'mine'));
      }
    } catch (e) {
      _snack('退出登录失败：$e', isError: true);
    }
  }

  Future<void> _loadChannelMessages() async {
    if (widget.bootstrapLoaderOverride != null) return;
    final seq = ++_channelReqSeq;
    final src = _effectiveNetworkSource;
    setState(() {
      _loadingChannel = true;
      _networkAuthHint = null;
    });
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/arcadia/channel/messages?source=${Uri.encodeQueryComponent(src)}',
      );
      if (!mounted || seq != _channelReqSeq) return;
      final raw = res['messages'] as List<dynamic>? ?? const [];
      final pts = (res['points'] as num?)?.toInt();
      final resSrc = (res['source'] ?? src).toString();
      final annMap = res['announcement'] is Map
          ? Map<String, dynamic>.from(res['announcement'] as Map)
          : null;
      setState(() {
        _lastNetworkSource = resSrc;
        _channelMessages = raw
            .whereType<Map>()
            .map(
              (e) => ArcadiaChannelMessageItem.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList();
        if (pts != null) {
          _profile = resSrc == 'external'
              ? _profile.copyWith(externalPoints: pts)
              : _profile.copyWith(points: pts);
        }
        if (annMap != null) {
          _upstream = _upstream.copyWith(
            announcement: ArcadiaAnnouncement.fromJson(annMap),
          );
        }
        _loadingChannel = false;
      });
      _scrollChannelToBottom();
    } catch (e) {
      if (!mounted || seq != _channelReqSeq) return;
      final errText = e.toString();
      setState(() {
        _loadingChannel = false;
        if (src == 'external' &&
            (errText.contains('401') || errText.contains('登录'))) {
          _networkAuthHint = '原插件服务器登录已失效或未登录，请点击上方「登录原插件服务器」重新验证。';
        }
      });
      _snack('刷新万界频道失败：$e', isError: true);
    }
  }

  Future<void> _sendChannelMessage() async {
    final text = _channelInputCtrl.text.trim();
    if (text.isEmpty || _sendingChannel) return;
    final src = _effectiveNetworkSource;
    setState(() => _sendingChannel = true);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/channel/messages',
        <String, dynamic>{
          'identityMode': _channelIdentityMode,
          'displayName': _channelNameCtrl.text.trim(),
          'worldLabel': _channelWorldCtrl.text.trim(),
          'content': text,
          'source': src,
        },
      );
      if (!mounted) return;
      _channelInputCtrl.clear();
      if (res['message'] is Map) {
        final msg = ArcadiaChannelMessageItem.fromJson(
          Map<String, dynamic>.from(res['message'] as Map),
        );
        setState(() {
          _channelMessages = <ArcadiaChannelMessageItem>[
            ..._channelMessages,
            msg,
          ];
          if (res['profile'] is Map) {
            _profile = ArcadiaCreatorProfile.fromJson(
              Map<String, dynamic>.from(res['profile'] as Map),
            );
          }
        });
        _scrollChannelToBottom();
      }
    } catch (e) {
      _snack('发送留言失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _sendingChannel = false);
    }
  }

  Future<void> _loadWorkshop({bool mineOnly = false}) async {
    if (widget.initialWorkshopItemsOverride != null) {
      if (mounted) {
        setState(() {
          _workshopItems = List<ArcadiaWorkshopItem>.from(
            widget.initialWorkshopItemsOverride!,
          );
          _loadingWorkshop = false;
        });
      }
      return;
    }
    if (widget.bootstrapLoaderOverride != null) return;
    final seq = ++_workshopReqSeq;
    final src = _effectiveNetworkSource;
    setState(() {
      _loadingWorkshop = true;
      _networkAuthHint = null;
    });
    try {
      final params = <String>[
        'source=${Uri.encodeQueryComponent(src)}',
        'scope=${Uri.encodeQueryComponent(_workshopScope)}',
        if (_workshopCat != '全部')
          'productCategory=${Uri.encodeQueryComponent(_workshopCat)}',
        if (_workshopQuality != '全部')
          'quality=${Uri.encodeQueryComponent(_workshopQuality)}',
        if (_workshopSearch.trim().isNotEmpty)
          'q=${Uri.encodeQueryComponent(_workshopSearch.trim())}',
        if (mineOnly) 'mine=true',
      ].join('&');
      final res =
          await TavernApiClient.instance.getJson('/api/arcadia/workshop?$params');
      if (!mounted || seq != _workshopReqSeq) return;
      final raw = res['items'] as List<dynamic>? ?? const [];
      final pts = (res['points'] as num?)?.toInt();
      final resSrc = (res['source'] ?? src).toString();
      setState(() {
        _lastNetworkSource = resSrc;
        _workshopItems = raw
            .whereType<Map>()
            .map((e) {
              final item =
                  ArcadiaWorkshopItem.fromJson(Map<String, dynamic>.from(e));
              final cacheKey = _workshopOwnedCacheKey(resSrc, item.id);
              if (item.owned) {
                _sessionOwnedWorkshopKeys.add(cacheKey);
                return item;
              }
              if (_sessionOwnedWorkshopKeys.contains(cacheKey)) {
                return item.copyWith(owned: true);
              }
              return item;
            })
            .toList();
        if (pts != null) {
          _profile = resSrc == 'external'
              ? _profile.copyWith(externalPoints: pts)
              : _profile.copyWith(points: pts);
        }
        _loadingWorkshop = false;
      });
    } catch (e) {
      if (!mounted || seq != _workshopReqSeq) return;
      final errText = e.toString();
      setState(() {
        _loadingWorkshop = false;
        if (src == 'external' &&
            (errText.contains('401') || errText.contains('登录'))) {
          _networkAuthHint = '原插件服务器登录已失效或未登录，请点击上方「登录原插件服务器」重新验证。';
        } else if (src == 'external') {
          _networkAuthHint =
              '原插件服务器暂时不可达，可点击上方「墨屿本地服」离线浏览并兑换已收录保存的物品。';
        }
      });
      _snack('加载工坊目录失败：$e', isError: true);
    }
  }

  Future<void> _loadArchive() async {
    if (widget.bootstrapLoaderOverride != null) return;
    setState(() => _loadingArchive = true);
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/arcadia/archive?characterId=${Uri.encodeQueryComponent(widget.characterId)}',
      );
      if (!mounted) return;
      setState(() {
        _archiveData = res;
        _loadingArchive = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingArchive = false);
      _snack('加载档案数据失败：$e', isError: true);
    }
  }

  void _switchTab(String tabId) {
    setState(() => _activeTab = tabId);
    if (tabId == 'world') {
      _syncWorldControllers(_state.world);
    } else if (tabId == 'network') {
      if (_networkSubTab == 'channel') {
        unawaited(_loadChannelMessages());
      } else {
        unawaited(_loadWorkshop(mineOnly: _networkSubTab == 'mine'));
      }
    } else if (tabId == 'archive') {
      unawaited(_loadArchive());
    }
  }

  Future<void> _openAiEditDialog() async {
    if (widget.bootstrapLoaderOverride == null && !_hasBoundCharacter) {
      _snack('请先在角色聊天会话中打开阿卡狄亚终端后再使用 AI 编辑', isError: true);
      return;
    }
    final currentProtag = _state.characters.firstWhere(
      (c) => c.role == 'protagonist',
      orElse: () => _state.characters.isNotEmpty
          ? _state.characters.first
          : const ArcadiaRoleCharacter(id: '', name: '', role: 'protagonist'),
    );
    final candidateNames = _state.characters
        .map((c) => c.name.trim())
        .where((n) => n.isNotEmpty && !RegExp(r'^角色\s*\d+$').hasMatch(n))
        .toList();
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ArcadiaAiEditDialog(
        characterId: widget.characterId.trim(),
        initialProtagonistName: RegExp(r'^角色\s*\d+$').hasMatch(currentProtag.name.trim())
            ? ''
            : currentProtag.name.trim(),
        candidateCharacterNames: candidateNames,
        roseColor: _rose,
        onError: (msg) => _snack(msg, isError: true),
      ),
    );
    if (!mounted || res == null) return;
    if (res['state'] is Map) {
      final nextState = ArcadiaSessionState.fromJson(
        Map<String, dynamic>.from(res['state'] as Map),
      );
      setState(() => _state = nextState);
      _syncWorldControllers(nextState.world);
      widget.onStateChanged?.call();
    }
    _snack((res['summary'] ?? 'AI 编辑已完成并同步落库').toString());
  }

  Future<void> _openItemEditorDialog({
    required ArcadiaRoleCharacter owner,
    ArcadiaItemRecord? existing,
  }) async {
    final cats = _upstream.categories.isNotEmpty
        ? _upstream.categories
        : const <String>[
            '道具', '装备', '饰品', '武器', '消耗品', '材料', '纪念品', '改造', '纹身', '生物', '特殊',
          ];
    final record = await showDialog<ArcadiaItemRecord>(
      context: context,
      builder: (_) => _ArcadiaItemEditorDialog(
        existing: existing,
        categories: cats,
        typesByCategory: _upstream.typesByCategory,
        currencyUnit: _state.currencyUnit,
        defaultEquipped: _bagTabEquipped,
        roseColor: _rose,
      ),
    );
    if (!mounted || record == null) return;
    final nextItems = List<ArcadiaItemRecord>.from(owner.items);
    final idx = nextItems.indexWhere((x) => x.id == record.id);
    if (idx >= 0) {
      nextItems[idx] = record;
    } else {
      nextItems.insert(0, record);
    }
    final nextChars = _state.characters
        .map((c) => c.id == owner.id ? c.copyWith(items: nextItems) : c)
        .toList();
    _selectedItemId = record.id;
    unawaited(
      _persistState(
        _state.copyWith(enabled: true, characters: nextChars),
        toast: existing == null
            ? '已添加物品《${record.name}》'
            : '已更新物品《${record.name}》',
      ),
    );
  }

  Future<void> _exportItemToWorldbook(ArcadiaItemRecord item) async {
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/export-worldbook',
        <String, dynamic>{
          'characterId': widget.characterId,
          'item': item.toJson(),
        },
      );
      _snack(
        '已将《${item.name}》编译写入世界书「${res['worldbookTitle'] ?? '阿卡狄亚设定集'}」',
      );
      widget.onStateChanged?.call();
    } catch (e) {
      _snack('导出世界书失败：$e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final bg = tokens.isDark ? const Color(0xFF0E1017) : const Color(0xFFF6F7FB);
    final panelBg =
        tokens.isDark ? const Color(0xFF141722) : const Color(0xFFFFFFFF);
    final borderCol = tokens.isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.08);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 760;
        final isMid = constraints.maxWidth >= 520;
        return Container(
          key: const Key('arcadia_terminal_root'),
          color: bg,
          child: Column(
            children: [
              // 顶部阿卡狄亚终端导航条（严格对齐截图 1 & 2）
              Container(
                padding: EdgeInsets.fromLTRB(isMid ? 12 : 8, 8, isMid ? 10 : 8, 6),
                decoration: BoxDecoration(
                  color: panelBg,
                  border: Border(bottom: BorderSide(color: borderCol)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.explore_outlined, size: 17, color: _rose),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '阿卡狄亚终端',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: _rose.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _upstream.version,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: _rose,
                            ),
                          ),
                        ),
                        if (_saving) ...[
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: _rose,
                            ),
                          ),
                        ],
                        const Spacer(),
                        // AI 编辑按钮
                        Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: const Key('arcadia_ai_edit_btn'),
                            borderRadius: BorderRadius.circular(8),
                            onTap: _openAiEditDialog,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4.5,
                              ),
                              decoration: BoxDecoration(
                                color: _rose.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: _rose.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 13,
                                    color: _rose,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'AI 编辑',
                                    style: TextStyle(
                                      fontSize: 11.4,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: const Key('arcadia_sync_upstream_btn'),
                          tooltip: '实时同步上游仓库 (${_upstream.repo})',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints.tightFor(width: 28, height: 28),
                          icon: _syncingUpstream
                              ? SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: _rose,
                                  ),
                                )
                              : Icon(
                                  Icons.sync_rounded,
                                  size: 16,
                                  color: tokens.secondaryText,
                                ),
                          onPressed: _syncingUpstream
                              ? null
                              : () => _bootstrap(syncUpstream: true),
                        ),
                        if (widget.onClose != null) ...[
                          const SizedBox(width: 2),
                          IconButton(
                            key: const Key('arcadia_dialog_close_btn'),
                            tooltip: '关闭阿卡狄亚终端',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: tokens.secondaryText,
                            ),
                            onPressed: widget.onClose,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    // 7 大模块横向导航条
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: _tabs.map((tab) {
                          final selected = _activeTab == tab.$1;
                          return Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Material(
                              type: MaterialType.transparency,
                              child: InkWell(
                                key: Key('arcadia_tab_${tab.$1}'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _switchTab(tab.$1),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? _rose.withValues(
                                            alpha: tokens.isDark ? 0.22 : 0.14,
                                          )
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: selected
                                          ? _rose.withValues(alpha: 0.55)
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        tab.$3,
                                        size: 13.5,
                                        color: selected
                                            ? _rose
                                            : tokens.secondaryText,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        tab.$2,
                                        style: TextStyle(
                                          fontSize: 11.8,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: selected
                                              ? tokens.primaryText
                                              : tokens.secondaryText,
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
                    ),
                  ],
                ),
              ),

              // 世界实况摘要条（对齐图 2 顶栏状态条）
              if (!_loading && _error == null && _activeTab != 'network')
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: tokens.isDark
                        ? Colors.white.withValues(alpha: 0.025)
                        : Colors.black.withValues(alpha: 0.025),
                    border: Border(bottom: BorderSide(color: borderCol)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 13,
                        color: tokens.secondaryText,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '${_state.world.dayLabel} · ${_state.world.region} · ${_state.world.visibility}'
                          '${_state.world.weather.isNotEmpty ? ' · ${_state.world.weather}' : ''}'
                          ' · 在场 ${_state.world.presentCount}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${_profile.points} 狄隆',
                        style: TextStyle(
                          fontSize: 11.2,
                          fontWeight: FontWeight.w700,
                          color: _gold,
                        ),
                      ),
                    ],
                  ),
                ),

              // 主体内容
              Expanded(
                child: _loading
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: _rose,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '正在连接阿卡狄亚终端…',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      )
                    : _error != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _error!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  FilledButton.tonal(
                                    onPressed: () =>
                                        _bootstrap(syncUpstream: false),
                                    child: const Text('重试'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _buildTabBody(
                            context,
                            isWide: isWide,
                            isMid: isMid,
                            panelBg: panelBg,
                            borderCol: borderCol,
                          ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTabBody(
    BuildContext context, {
    required bool isWide,
    required bool isMid,
    required Color panelBg,
    required Color borderCol,
  }) {
    switch (_activeTab) {
      case 'characters':
        return _buildCharactersTab(context, panelBg, borderCol);
      case 'items':
        return _buildItemsTab(
          context,
          isWide: isWide,
          panelBg: panelBg,
          borderCol: borderCol,
        );
      case 'network':
        return _buildNetworkTab(context, isMid, panelBg, borderCol);
      case 'quests':
        return _buildQuestsTab(context, panelBg, borderCol);
      case 'world':
        return _buildWorldTab(context, panelBg, borderCol);
      case 'archive':
        return _buildArchiveTab(context, panelBg, borderCol);
      case 'tools':
        return _buildToolsTab(context, panelBg, borderCol);
      default:
        return _buildItemsTab(
          context,
          isWide: isWide,
          panelBg: panelBg,
          borderCol: borderCol,
        );
    }
  }

  // ─────────────── 1. 物品页（宽屏复刻图 2 三栏，窄屏紧凑流） ───────────────

  Widget _buildItemsTab(
    BuildContext context, {
    required bool isWide,
    required Color panelBg,
    required Color borderCol,
  }) {
    final selChar = _state.selectedCharacter;
    if (selChar == null) {
      return const Center(child: Text('暂无人物数据'));
    }
    final filteredItems = selChar.items.where((it) {
      if (it.equipped != _bagTabEquipped) return false;
      if (_itemCategoryFilter != '全部' &&
          it.category != _itemCategoryFilter &&
          it.itemType != _itemCategoryFilter) {
        return false;
      }
      final q = _itemSearch.trim().toLowerCase();
      if (q.isEmpty) return true;
      return it.name.toLowerCase().contains(q) ||
          it.category.toLowerCase().contains(q) ||
          it.itemType.toLowerCase().contains(q) ||
          it.description.toLowerCase().contains(q) ||
          it.origin.toLowerCase().contains(q) ||
          it.effects.any((e) => e.toLowerCase().contains(q));
    }).toList();

    final selectedItem = selChar.items.cast<ArcadiaItemRecord?>().firstWhere(
          (x) => x?.id == _selectedItemId,
          orElse: () => filteredItems.isNotEmpty ? filteredItems.first : null,
        );

    final mainColumn = _buildItemCenterColumn(
      context,
      selChar: selChar,
      items: filteredItems,
      selectedItem: selectedItem,
      isWide: isWide,
      panelBg: panelBg,
      borderCol: borderCol,
    );

    if (!isWide) {
      return Column(
        children: [
          _buildCompactCharacterStrip(context, selChar, borderCol),
          Expanded(child: mainColumn),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 左侧人物列表（对齐图 2）
        Container(
          width: 186,
          decoration: BoxDecoration(
            color: panelBg,
            border: Border(right: BorderSide(color: borderCol)),
          ),
          child: _buildCharacterSidebar(context, selChar),
        ),
        // 中间背包/装备 + 2列卡片网格
        Expanded(child: mainColumn),
        // 右侧物品详情抽屉（对齐图 2）
        if (selectedItem != null)
          Container(
            width: 268,
            decoration: BoxDecoration(
              color: panelBg,
              border: Border(left: BorderSide(color: borderCol)),
            ),
            child: _buildItemDetailPane(context, selChar, selectedItem),
          ),
      ],
    );
  }

  Widget _buildCompactCharacterStrip(
    BuildContext context,
    ArcadiaRoleCharacter selChar,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    return Container(
      height: 40,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: borderCol)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        children: _state.characters.map((c) {
          final selected = c.id == selChar.id;
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() {
                  _state = _state.copyWith(selectedCharacterId: c.id);
                  _itemCategoryFilter = '全部';
                  _selectedItemId = c.items.isNotEmpty ? c.items.first.id : null;
                }),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: selected
                        ? _rose.withValues(alpha: 0.22)
                        : tokens.primaryText.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: selected
                          ? _rose.withValues(alpha: 0.55)
                          : Colors.transparent,
                    ),
                  ),
                  child: Text(
                    '${c.name}${c.role == 'protagonist' ? '·主角' : ''}',
                    style: TextStyle(
                      fontSize: 11.4,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? tokens.primaryText : tokens.secondaryText,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildCharacterSidebar(
    BuildContext context,
    ArcadiaRoleCharacter selChar,
  ) {
    final tokens = context.tavernTokens;
    final groups = <(String role, String label)>[
      ('protagonist', '主角'),
      ('favorite', '收藏'),
      ('major', '重要角色'),
      ('minor', '次要角色'),
    ];
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        Text(
          '人物列表',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: tokens.secondaryText,
          ),
        ),
        const SizedBox(height: 8),
        for (final g in groups) ...[
          Builder(
            builder: (_) {
              final list = _state.characters
                  .where((c) => c.role == g.$1)
                  .toList();
              if (list.isEmpty && g.$1 == 'protagonist') {
                return const SizedBox.shrink();
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (g.$1 != 'protagonist')
                    Padding(
                      padding: const EdgeInsets.fromLTRB(2, 8, 2, 4),
                      child: Row(
                        children: [
                          Text(
                            g.$2,
                            style: TextStyle(
                              fontSize: 10.8,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${list.length}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ...list.map((c) {
                    final selected = c.id == selChar.id;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => setState(() {
                            _state = _state.copyWith(selectedCharacterId: c.id);
                            _itemCategoryFilter = '全部';
                            _selectedItemId =
                                c.items.isNotEmpty ? c.items.first.id : null;
                          }),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? _rose.withValues(alpha: 0.16)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: selected
                                    ? _rose.withValues(alpha: 0.55)
                                    : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  radius: 13,
                                  backgroundColor:
                                      _rose.withValues(alpha: 0.22),
                                  child: Text(
                                    c.name.isNotEmpty ? c.name[0] : '?',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: _rose,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        c.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Text(
                                        c.role == 'protagonist'
                                            ? '主角'
                                            : (c.relation.isNotEmpty
                                                ? c.relation
                                                : c.title),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.4,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (c.role != 'protagonist')
                                  Text(
                                    c.affinity >= 0
                                        ? '+${c.affinity}'
                                        : '${c.affinity}',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: _rose,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _buildItemCenterColumn(
    BuildContext context, {
    required ArcadiaRoleCharacter selChar,
    required List<ArcadiaItemRecord> items,
    required ArcadiaItemRecord? selectedItem,
    required bool isWide,
    required Color panelBg,
    required Color borderCol,
  }) {
    final tokens = context.tavernTokens;
    final dynamicCats = <String>{
      '全部',
      ...selChar.items.map((e) => e.category),
      ...selChar.items.map((e) => e.itemType),
    }.toList();

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 角色标题 + 背包/装备切换 + 新增物品
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      selChar.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _rose.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _rose.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      selChar.role == 'protagonist'
                          ? '主角'
                          : (selChar.title.isNotEmpty ? selChar.title : '角色'),
                      style: TextStyle(
                        fontSize: 10.5,
                        color: _rose,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              key: const Key('arcadia_add_item_btn'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              onPressed: () => _openItemEditorDialog(owner: selChar),
              icon: const Icon(Icons.add_rounded, size: 15),
              label: const Text('新增物品', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _UnderlineTab(
              label: '背包',
              selected: !_bagTabEquipped,
              accent: _rose,
              onTap: () => setState(() => _bagTabEquipped = false),
            ),
            const SizedBox(width: 14),
            _UnderlineTab(
              label: '装备',
              selected: _bagTabEquipped,
              accent: _rose,
              onTap: () => setState(() => _bagTabEquipped = true),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // 金钱栏（对齐图 2）
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: panelBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderCol),
          ),
          child: Row(
            children: [
              Icon(Icons.account_balance_wallet_outlined, size: 15, color: _rose),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '金钱  ${selChar.currency} ${_state.currencyUnit}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 26),
                ),
                onPressed: () => _editCurrencyAndUnitDialog(selChar),
                child: Text(
                  '调金额',
                  style: TextStyle(fontSize: 11.2, color: tokens.secondaryText),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 分类筛选胶囊 + 搜索框
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${_bagTabEquipped ? '已装备' : '随身物品'} ${items.length}',
              style: TextStyle(
                fontSize: 12.2,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            ...dynamicCats.take(8).map((cat) {
              final sel = _itemCategoryFilter == cat;
              return Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _itemCategoryFilter = cat),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: sel ? _rose : tokens.primaryText.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      cat,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                        color: sel ? const Color(0xFF141118) : tokens.secondaryText,
                      ),
                    ),
                  ),
                ),
              );
            }),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 34,
          child: TextField(
            controller: _globalSearchCtrl,
            onChanged: (v) => setState(() => _itemSearch = v),
            style: const TextStyle(fontSize: 12),
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索名称、类型、效果、来历…',
              prefixIcon: const Icon(Icons.search_rounded, size: 15),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 物品卡片网格（宽屏 2 列，窄屏 1 列，对齐图 2 品质边框与操作图标）
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                _bagTabEquipped ? '当前角色暂无已穿戴装备' : '背包空空如也，可点击「新增物品」或前往「阿卡狄亚网络」兑换道具',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
            ),
          )
        else
          LayoutBuilder(
            builder: (ctx, box) {
              final cols = box.maxWidth >= 420 ? 2 : 1;
              final cardW = cols == 2 ? (box.maxWidth - 10) / 2 : box.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: items.map((item) {
                  final qColor = arcadiaQualityColor(item.quality);
                  final isSel = selectedItem?.id == item.id;
                  return SizedBox(
                    width: cardW,
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: Key('arcadia_item_card_${item.id}'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          setState(() => _selectedItemId = item.id);
                          if (!isWide) {
                            _openCompactItemDetailModal(selChar, item);
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: panelBg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSel
                                  ? qColor.withValues(alpha: 0.85)
                                  : (item.quality == '传说' || item.quality == '神话'
                                      ? qColor.withValues(alpha: 0.48)
                                      : borderCol),
                              width: isSel ? 1.4 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 30,
                                    height: 30,
                                    decoration: BoxDecoration(
                                      color: qColor.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: qColor.withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Icon(
                                      item.equipped
                                          ? Icons.shield_outlined
                                          : Icons.inventory_2_outlined,
                                      size: 16,
                                      color: qColor,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                item.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: item.quality == '传说' ||
                                                          item.quality == '神话'
                                                      ? qColor
                                                      : tokens.primaryText,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              '×${item.quantity}${item.unit}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${item.quality} · ${item.itemType}'
                                          '${item.value > 0 ? ' · ${item.value}${_state.currencyUnit}' : ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.8,
                                            color: qColor,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (item.description.isNotEmpty ||
                                  item.effects.isNotEmpty) ...[
                                const SizedBox(height: 7),
                                Text(
                                  item.effects.isNotEmpty
                                      ? item.effects.first
                                      : item.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  _TinyIconBtn(
                                    tooltip: '编辑物品',
                                    icon: Icons.edit_outlined,
                                    onTap: () => _openItemEditorDialog(
                                      owner: selChar,
                                      existing: item,
                                    ),
                                  ),
                                  _TinyIconBtn(
                                    tooltip: item.locked ? '取消锁定' : '锁定防误删',
                                    icon: item.locked
                                        ? Icons.lock_rounded
                                        : Icons.lock_open_rounded,
                                    color: item.locked ? _gold : null,
                                    onTap: () => _toggleItemLock(selChar, item),
                                  ),
                                  _TinyIconBtn(
                                    tooltip: '删除',
                                    icon: Icons.delete_outline_rounded,
                                    onTap: item.locked
                                        ? () => _snack('物品已锁定，请先解锁后再删除')
                                        : () => _deleteItem(selChar, item),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),
      ],
    );
  }

  Widget _buildItemDetailPane(
    BuildContext context,
    ArcadiaRoleCharacter owner,
    ArcadiaItemRecord item, {
    VoidCallback? onAfterToggleEquip,
  }) {
    final tokens = context.tavernTokens;
    final qColor = arcadiaQualityColor(item.quality);
    final durRatio = item.maxDurability > 0
        ? (item.durability / item.maxDurability).clamp(0.0, 1.0)
        : 0.0;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                item.name,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: qColor,
                ),
              ),
            ),
            Text(
              '×${item.quantity}${item.unit}',
              style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${item.quality} · ${item.category} / ${item.itemType}'
          '${item.slot.isNotEmpty ? ' · 部位：${item.slot}' : ''}',
          style: TextStyle(fontSize: 11.2, color: tokens.secondaryText),
        ),
        if (item.description.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            item.description,
            style: TextStyle(
              fontSize: 12.2,
              height: 1.5,
              color: tokens.primaryText,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Text('状态', style: TextStyle(fontSize: 11.5, color: tokens.secondaryText)),
            const Spacer(),
            Text(
              item.state,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text('耐久', style: TextStyle(fontSize: 11.5, color: tokens.secondaryText)),
            const SizedBox(width: 8),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: durRatio,
                  minHeight: 5,
                  backgroundColor: tokens.primaryText.withValues(alpha: 0.1),
                  color: const Color(0xFF34D399),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${item.durability}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ],
        ),
        if (item.effects.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            '效果',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: _rose,
            ),
          ),
          const SizedBox(height: 6),
          ...item.effects.map(
            (ef) => Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('• ', style: TextStyle(color: _rose, fontWeight: FontWeight.w700)),
                  Expanded(
                    child: Text(
                      ef,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (item.origin.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '来历：${item.origin}',
            style: TextStyle(fontSize: 11.2, color: tokens.secondaryText),
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () {
                final toggled = item.copyWith(equipped: !item.equipped);
                final nextChars = _state.characters
                    .map((c) => c.id == owner.id
                        ? c.copyWith(
                            items: c.items
                                .map((x) => x.id == item.id ? toggled : x)
                                .toList(),
                          )
                        : c)
                    .toList();
                unawaited(
                  _persistState(
                    _state.copyWith(enabled: true, characters: nextChars),
                    toast: toggled.equipped ? '已穿戴《${item.name}》' : '已卸下《${item.name}》',
                  ),
                );
                onAfterToggleEquip?.call();
              },
              icon: Icon(
                item.equipped ? Icons.backpack_outlined : Icons.shield_outlined,
                size: 14,
              ),
              label: Text(
                item.equipped ? '卸下到背包' : '穿戴装备',
                style: const TextStyle(fontSize: 11.5),
              ),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => unawaited(_exportItemToWorldbook(item)),
              icon: const Icon(Icons.menu_book_rounded, size: 14),
              label: const Text('写入世界书', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
      ],
    );
  }

  void _openCompactItemDetailModal(
    ArcadiaRoleCharacter owner,
    ArcadiaItemRecord item,
  ) {
    final tokens = context.tavernTokens;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (dlgCtx, setDlg) {
            final liveOwner = _state.characters.cast<ArcadiaRoleCharacter?>().firstWhere(
                  (c) => c?.id == owner.id,
                  orElse: () => owner,
                ) ??
                owner;
            final liveItem = liveOwner.items.cast<ArcadiaItemRecord?>().firstWhere(
                  (x) => x?.id == item.id,
                  orElse: () => item,
                ) ??
                item;
            final sz = MediaQuery.sizeOf(dlgCtx);
            final w = math.min(360.0, math.max(220.0, sz.width - 36.0));
            final h = math.min(480.0, math.max(220.0, sz.height - 64.0));
            return Dialog(
              backgroundColor:
                  tokens.isDark ? const Color(0xFF151824) : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: SizedBox(
                width: w,
                height: h,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 6, 0),
                      child: Row(
                        children: [
                          Text(
                            liveItem.equipped ? '装备详情' : '背包物品详情',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '关闭',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close_rounded, size: 17),
                            onPressed: () => Navigator.of(dlgCtx).pop(),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: _buildItemDetailPane(
                        dlgCtx,
                        liveOwner,
                        liveItem,
                        onAfterToggleEquip: () => setDlg(() {}),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _toggleItemLock(ArcadiaRoleCharacter owner, ArcadiaItemRecord item) {
    final nextChars = _state.characters
        .map((c) => c.id == owner.id
            ? c.copyWith(
                items: c.items
                    .map((x) => x.id == item.id
                        ? x.copyWith(locked: !x.locked)
                        : x)
                    .toList(),
              )
            : c)
        .toList();
    unawaited(_persistState(_state.copyWith(characters: nextChars)));
  }

  void _deleteItem(ArcadiaRoleCharacter owner, ArcadiaItemRecord item) {
    final nextChars = _state.characters
        .map((c) => c.id == owner.id
            ? c.copyWith(
                items: c.items.where((x) => x.id != item.id).toList(),
              )
            : c)
        .toList();
    if (_selectedItemId == item.id) _selectedItemId = null;
    unawaited(
      _persistState(
        _state.copyWith(characters: nextChars),
        toast: '已删除物品《${item.name}》',
      ),
    );
  }

  Future<void> _editCurrencyAndUnitDialog(ArcadiaRoleCharacter ch) async {
    final res = await showDialog<(int, String)>(
      context: context,
      builder: (_) => _ArcadiaCurrencyDialog(
        characterName: ch.name,
        initialMoney: ch.currency,
        initialUnit: _state.currencyUnit,
      ),
    );
    if (!mounted || res == null) return;
    final nextChars = _state.characters
        .map((c) => c.id == ch.id ? c.copyWith(currency: res.$1) : c)
        .toList();
    unawaited(
      _persistState(
        _state.copyWith(
          enabled: true,
          currencyUnit: res.$2,
          characters: nextChars,
        ),
        toast: '已更新货币为 ${res.$1} ${res.$2}',
      ),
    );
  }

  // ─────────────── 2. 阿卡狄亚网络（万界频道 / 兑换中心 / 上传 / 我的） ───────────────

  Widget _buildNetworkTab(
    BuildContext context,
    bool isMid,
    Color panelBg,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    final usingExternal = _effectiveNetworkSource == 'external';
    final extHost = Uri.tryParse(_profile.externalServerUrl)?.host ?? '';
    return Column(
      children: [
        // 顶栏子导航 + 余额
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: panelBg,
            border: Border(bottom: BorderSide(color: borderCol)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      _NetSubBtn(
                        key: const Key('arcadia_net_channel'),
                        label: '万界频道',
                        selected: _networkSubTab == 'channel',
                        accent: _rose,
                        onTap: () {
                          setState(() => _networkSubTab = 'channel');
                          unawaited(_loadChannelMessages());
                        },
                      ),
                      _NetSubBtn(
                        key: const Key('arcadia_net_workshop'),
                        label: '兑换中心',
                        selected: _networkSubTab == 'workshop',
                        accent: _rose,
                        onTap: () {
                          setState(() => _networkSubTab = 'workshop');
                          unawaited(_loadWorkshop(mineOnly: false));
                        },
                      ),
                      _NetSubBtn(
                        key: const Key('arcadia_net_upload'),
                        label: '上传道具',
                        selected: _networkSubTab == 'upload',
                        accent: _rose,
                        onTap: () => setState(() => _networkSubTab = 'upload'),
                      ),
                      _NetSubBtn(
                        key: const Key('arcadia_net_mine'),
                        label: '我上传的',
                        selected: _networkSubTab == 'mine',
                        accent: _rose,
                        onTap: () {
                          setState(() => _networkSubTab = 'mine');
                          unawaited(_loadWorkshop(mineOnly: true));
                        },
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        usingExternal ? '原服余额 ' : '余额 ',
                        style: TextStyle(
                            fontSize: 11.2, color: tokens.secondaryText),
                      ),
                      Text(
                        '$_activeNetworkPoints 狄隆',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w800,
                          color: _gold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 原插件服务器联机状态与账号密码登录条（直连万界频道与兑换中心）
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: _profile.externalConnected
                      ? const Color(0xFF10B981).withValues(alpha: 0.1)
                      : _rose.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: _profile.externalConnected
                        ? const Color(0xFF10B981).withValues(alpha: 0.35)
                        : _rose.withValues(alpha: 0.32),
                  ),
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      _profile.externalConnected
                          ? Icons.cloud_done_rounded
                          : Icons.cloud_off_rounded,
                      size: 14,
                      color: _profile.externalConnected
                          ? const Color(0xFF34D399)
                          : _rose,
                    ),
                    Text(
                      _profile.externalConnected
                          ? '原插件服：${_profile.externalUsername.isNotEmpty ? _profile.externalUsername : '已登录'}${extHost.isNotEmpty ? ' ($extHost)' : ''}'
                          : '未登录原插件服务器（当前为墨屿本地服）',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    if (_profile.externalConnected) ...[
                      _NetSubBtn(
                        key: const Key('arcadia_src_external_btn'),
                        label: '原插件服',
                        selected: usingExternal,
                        accent: const Color(0xFF34D399),
                        onTap: () {
                          setState(() => _networkSourcePref = 'external');
                          if (_networkSubTab == 'channel') {
                            unawaited(_loadChannelMessages());
                          } else if (_networkSubTab == 'workshop' ||
                              _networkSubTab == 'mine') {
                            unawaited(_loadWorkshop(
                                mineOnly: _networkSubTab == 'mine'));
                          }
                        },
                      ),
                      _NetSubBtn(
                        key: const Key('arcadia_src_local_btn'),
                        label: '墨屿本地服',
                        selected: !usingExternal,
                        accent: _rose,
                        onTap: () {
                          setState(() => _networkSourcePref = 'local');
                          if (_networkSubTab == 'channel') {
                            unawaited(_loadChannelMessages());
                          } else if (_networkSubTab == 'workshop' ||
                              _networkSubTab == 'mine') {
                            unawaited(_loadWorkshop(
                                mineOnly: _networkSubTab == 'mine'));
                          }
                        },
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(0, 24),
                        ),
                        onPressed: _openExternalLoginDialog,
                        child: const Text('切换账号',
                            style: TextStyle(fontSize: 10.8)),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(0, 24),
                          foregroundColor: const Color(0xFFF87171),
                        ),
                        onPressed: _logoutExternalServer,
                        child: const Text('退出',
                            style: TextStyle(fontSize: 10.8)),
                      ),
                    ] else
                      FilledButton.tonalIcon(
                        key: const Key('arcadia_external_login_btn'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          minimumSize: const Size(0, 26),
                        ),
                        onPressed: _openExternalLoginDialog,
                        icon: const Icon(Icons.login_rounded, size: 13.5),
                        label: const Text(
                          '连接原插件服 / 账号密码登录',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
              if (_networkAuthHint != null) ...[
                const SizedBox(height: 5),
                Text(
                  _networkAuthHint!,
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFFF87171)),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _networkSubTab == 'channel'
              ? _buildWorldChannelView(context, panelBg, borderCol)
              : _networkSubTab == 'upload'
                  ? _buildUploadWorkshopItemView(context, panelBg, borderCol)
                  : _buildWorkshopCatalogView(
                      context,
                      mineOnly: _networkSubTab == 'mine',
                      panelBg: panelBg,
                      borderCol: borderCol,
                    ),
        ),
      ],
    );
  }

  Widget _buildWorldChannelView(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        // 系统公告可折叠条（对齐图 1）
        Container(
          margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: _rose.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _rose.withValues(alpha: 0.32)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '系统公告',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _rose,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: _rose.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      _upstream.announcement.version,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: _rose,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _upstream.announcement.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新万界频道',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 24, height: 24),
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 14.5,
                      color: tokens.secondaryText,
                    ),
                    onPressed: _loadingChannel ? null : _loadChannelMessages,
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: () => setState(
                      () => _announcementExpanded = !_announcementExpanded,
                    ),
                    child: Text(
                      _announcementExpanded ? '收起' : '展开',
                      style: TextStyle(fontSize: 11.2, color: _rose),
                    ),
                  ),
                ],
              ),
              if (_announcementExpanded &&
                  _upstream.announcement.body.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  _upstream.announcement.body,
                  style: TextStyle(
                    fontSize: 11.4,
                    height: 1.45,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ],
          ),
        ),
        // 频道留言流
        Expanded(
          child: _loadingChannel
              ? Center(child: CircularProgressIndicator(strokeWidth: 2, color: _rose))
              : _channelMessages.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '万界频道暂无留言，来发出第一声跨世界问候吧！',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _loadChannelMessages,
                            icon: const Icon(Icons.refresh_rounded, size: 15),
                            label: const Text('刷新频道'),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      controller: _channelScrollCtrl,
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                      itemCount: _channelMessages.length,
                      separatorBuilder: (_, __) => Divider(
                        height: 14,
                        color: borderCol,
                      ),
                      itemBuilder: (ctx, idx) {
                        final m = _channelMessages[idx];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (m.titleBadge.isNotEmpty)
                                  Text(
                                    m.titleBadge,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: _rose,
                                    ),
                                  ),
                                Text(
                                  m.displayName,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                if (m.worldLabel.isNotEmpty)
                                  Text(
                                    m.worldLabel,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                if (m.shortCode.isNotEmpty)
                                  Text(
                                    m.shortCode,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                if (m.activeLabel.isNotEmpty)
                                  Text(
                                    '● ${m.activeLabel}',
                                    style: const TextStyle(
                                      fontSize: 10.4,
                                      color: Color(0xFF34D399),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              m.content,
                              style: TextStyle(
                                fontSize: 12.6,
                                height: 1.45,
                                color: tokens.primaryText,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
        ),
        // 底部身份选择 + 发送框（对齐图 1：账号 | 角色 | 匿名）
        Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          decoration: BoxDecoration(
            color: panelBg,
            border: Border(top: BorderSide(color: borderCol)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  for (final m in [
                    ('account', '账号'),
                    ('character', '角色'),
                    ('anonymous', '匿名'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _NetSubBtn(
                        label: m.$2,
                        selected: _channelIdentityMode == m.$1,
                        accent: _rose,
                        onTap: () => setState(() => _channelIdentityMode = m.$1),
                      ),
                    ),
                  const Spacer(),
                  Text(
                    _channelIdentityMode == 'anonymous' ? '匿名隐藏身份' : '公开身份',
                    style: TextStyle(fontSize: 10.8, color: tokens.secondaryText),
                  ),
                ],
              ),
              if (_channelIdentityMode != 'anonymous') ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (_channelIdentityMode == 'character') ...[
                      Expanded(
                        child: SizedBox(
                          height: 32,
                          child: TextField(
                            controller: _channelNameCtrl,
                            style: const TextStyle(fontSize: 11.8),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '角色名',
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 6,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: SizedBox(
                        height: 32,
                        child: TextField(
                          controller: _channelWorldCtrl,
                          style: const TextStyle(fontSize: 11.8),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '所在世界 / 地点',
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 6,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        key: const Key('arcadia_channel_input'),
                        controller: _channelInputCtrl,
                        style: const TextStyle(fontSize: 12.2),
                        onSubmitted: (_) => unawaited(_sendChannelMessage()),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '在万界频道公开留言…',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    key: const Key('arcadia_channel_send_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _rose,
                      foregroundColor: const Color(0xFF141118),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                    ),
                    onPressed: _sendingChannel
                        ? null
                        : () => unawaited(_sendChannelMessage()),
                    child: Text(
                      _sendingChannel ? '…' : '发送',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildWorkshopCatalogView(
    BuildContext context, {
    required bool mineOnly,
    required Color panelBg,
    required Color borderCol,
  }) {
    final tokens = context.tavernTokens;
    final cats = <String>['全部', ..._upstream.categories];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 33,
                  child: TextField(
                    controller: _workshopSearchCtrl,
                    style: const TextStyle(fontSize: 12),
                    onChanged: (v) => _workshopSearch = v,
                    onSubmitted: (_) =>
                        unawaited(_loadWorkshop(mineOnly: mineOnly)),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '搜索工坊道具名称、作者、标签…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 15),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: '搜索/刷新',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                onPressed: () => unawaited(_loadWorkshop(mineOnly: mineOnly)),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 34,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            children: cats.map((c) {
              final sel = _workshopCat == c;
              return Padding(
                padding: const EdgeInsets.only(right: 5),
                child: _NetSubBtn(
                  label: c,
                  selected: sel,
                  accent: _rose,
                  onTap: () {
                    setState(() => _workshopCat = c);
                    unawaited(_loadWorkshop(mineOnly: mineOnly));
                  },
                ),
              );
            }).toList(),
          ),
        ),
        // 来源与品质二次筛选条
        SizedBox(
          height: 32,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            children: [
              for (final sc in const [
                ('all', '全部来源'),
                ('collected', '已收录'),
                ('default_item', '主线目录'),
                ('workshop', '玩家工坊'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: _NetSubBtn(
                    key: Key('arcadia_workshop_scope_${sc.$1}'),
                    label: sc.$2,
                    selected: _workshopScope == sc.$1,
                    accent: sc.$1 == 'collected' ? const Color(0xFF34D399) : _gold,
                    onTap: () {
                      setState(() => _workshopScope = sc.$1);
                      unawaited(_loadWorkshop(mineOnly: mineOnly));
                    },
                  ),
                ),
              for (final q in <String>['全部', ...kArcadiaQualities])
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: _NetSubBtn(
                    label: q == '全部' ? '全品质' : q,
                    selected: _workshopQuality == q,
                    accent: q == '全部' ? _rose : arcadiaQualityColor(q),
                    onTap: () {
                      setState(() => _workshopQuality = q);
                      unawaited(_loadWorkshop(mineOnly: mineOnly));
                    },
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _loadingWorkshop
              ? Center(child: CircularProgressIndicator(strokeWidth: 2, color: _rose))
              : _workshopItems.isEmpty
                  ? Center(
                      child: Text(
                        mineOnly ? '你还没有上传工坊道具' : '当前筛选下暂无工坊道具',
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.secondaryText,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(10),
                      itemCount: _workshopItems.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, idx) {
                        final it = _workshopItems[idx];
                        final qColor = arcadiaQualityColor(it.quality);
                        return Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: panelBg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: qColor.withValues(alpha: 0.35)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              InkWell(
                                key: Key('arcadia_workshop_card_${it.id}'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => unawaited(_openWorkshopItemDetail(it)),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              it.name,
                                              style: TextStyle(
                                                fontSize: 13.2,
                                                fontWeight: FontWeight.w700,
                                                color: qColor,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '${it.quality} · ${it.productCategory}/${it.itemType}',
                                            style: TextStyle(
                                              fontSize: 10.6,
                                              color: tokens.secondaryText,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(
                                            Icons.chevron_right_rounded,
                                            size: 16,
                                            color: tokens.secondaryText,
                                          ),
                                        ],
                                      ),
                                      if (it.summary.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          it.summary,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.6,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    '作者：${it.authorName} · 兑换 ${it.redeemPrice} 狄隆',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: _gold,
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    key: Key('arcadia_workshop_detail_btn_${it.id}'),
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                    ),
                                    onPressed: () => unawaited(_openWorkshopItemDetail(it)),
                                    icon: const Icon(Icons.visibility_outlined, size: 13),
                                    label: const Text(
                                      '详情',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  FilledButton.tonal(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 2,
                                      ),
                                    ),
                                    onPressed: (it.scope == 'workshop' &&
                                            it.pointPrice > 0 &&
                                            !it.owned &&
                                            !it.isMine)
                                        ? () => unawaited(_collectWorkshopItem(it))
                                        : () => unawaited(_redeemItemToBag(it)),
                                    child: Text(
                                      (it.scope == 'workshop' &&
                                              it.pointPrice > 0 &&
                                              !it.owned &&
                                              !it.isMine)
                                          ? '先收录授权'
                                          : '兑换进背包',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  if (!it.owned)
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                      ),
                                      onPressed: _collectingItemIds.contains(it.id)
                                          ? null
                                          : () => unawaited(_collectWorkshopItem(it)),
                                      child: Text(
                                        _collectingItemIds.contains(it.id)
                                            ? '收录中…'
                                            : (it.pointPrice > 0
                                                ? '收录 (${it.pointPrice})'
                                                : '免费收录'),
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    )
                                  else
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF34D399)
                                            .withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        it.isLocalCached ? '✓ 已保存本地' : '✓ 已收录',
                                        style: const TextStyle(
                                          fontSize: 10.6,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF34D399),
                                        ),
                                      ),
                                    ),
                                  if (!it.isLocalCached) ...[
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => unawaited(_voteWorkshopItem(it, 'like')),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          '👍 ${it.likesCount}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: it.myVote == 'like'
                                                ? _rose
                                                : tokens.secondaryText,
                                          ),
                                        ),
                                      ),
                                    ),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => unawaited(_voteWorkshopItem(it, 'dislike')),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          '👎 ${it.dislikesCount}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: it.myVote == 'dislike'
                                                ? const Color(0xFFF87171)
                                                : tokens.secondaryText,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (it.source != 'external')
                                      InkWell(
                                        borderRadius: BorderRadius.circular(6),
                                        onTap: () => unawaited(_toggleFavoriteWorkshopItem(it)),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                            vertical: 2,
                                          ),
                                          child: Icon(
                                            it.favorite
                                                ? Icons.star_rounded
                                                : Icons.star_border_rounded,
                                            size: 16,
                                            color: it.favorite
                                                ? _gold
                                                : tokens.secondaryText,
                                          ),
                                        ),
                                      ),
                                  ] else
                                    TextButton.icon(
                                      key: Key('arcadia_workshop_remove_cache_btn_${it.id}'),
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        foregroundColor: tokens.secondaryText,
                                      ),
                                      onPressed: () =>
                                          unawaited(_removeLocalCollectedCache(it)),
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 13.5,
                                      ),
                                      label: const Text(
                                        '移出本地',
                                        style: TextStyle(fontSize: 10.6),
                                      ),
                                    ),
                                  if (it.isMine)
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        foregroundColor: const Color(0xFFF87171),
                                      ),
                                      onPressed: () => unawaited(_deleteWorkshopItem(it)),
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 14,
                                      ),
                                      label: const Text(
                                        '下架',
                                        style: TextStyle(fontSize: 11),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  String _resolveItemRequestSource(ArcadiaWorkshopItem it) {
    if (it.isLocalCached) return 'local';
    if (it.source == 'external') {
      return _profile.externalConnected ? 'external' : 'local';
    }
    return (_lastNetworkSource == 'external' && _profile.externalConnected)
        ? 'external'
        : 'local';
  }

  Future<void> _openWorkshopItemDetail(ArcadiaWorkshopItem it) async {
    final src = _resolveItemRequestSource(it);
    await showDialog<void>(
      context: context,
      builder: (_) => _ArcadiaWorkshopDetailDialog(
        initialItem: it,
        source: src,
        roseColor: _rose,
        goldColor: _gold,
        offlinePreview: widget.bootstrapLoaderOverride != null,
        onItemRefreshed: (fresh) {
          if (!mounted) return;
          final cacheOwned = _sessionOwnedWorkshopKeys
              .contains(_workshopOwnedCacheKey(src, fresh.id));
          final mergedFresh =
              (fresh.owned || it.owned || cacheOwned) ? fresh.copyWith(owned: true) : fresh;
          setState(() {
            _workshopItems = _workshopItems
                .map((x) => x.id == mergedFresh.id ? mergedFresh : x)
                .toList();
          });
        },
        onCollect: (cur) async {
          await _collectWorkshopItem(cur);
          if (!mounted) return null;
          return _workshopItems
              .where((x) => x.id == cur.id)
              .cast<ArcadiaWorkshopItem?>()
              .firstOrNull;
        },
        onRedeem: (cur) => _redeemItemToBag(cur),
        onVote: (cur, vote) async {
          await _voteWorkshopItem(cur, vote);
          if (!mounted) return null;
          return _workshopItems
              .where((x) => x.id == cur.id)
              .cast<ArcadiaWorkshopItem?>()
              .firstOrNull;
        },
        onCopied: () => _snack('已复制商品完整设定原文'),
      ),
    );
  }

  Future<void> _redeemItemToBag(ArcadiaWorkshopItem it) async {
    if (widget.bootstrapLoaderOverride == null && !_hasBoundCharacter) {
      _snack('请先在角色聊天会话中打开终端，再将道具兑换进角色背包', isError: true);
      return;
    }
    final src = _resolveItemRequestSource(it);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}/redeem-to-bag',
        <String, dynamic>{
          'characterId': widget.characterId.trim(),
          'targetRoleCharId': _state.selectedCharacterId,
          'source': src,
          if (src == 'external') 'externalItem': it.toExternalSnapshot(),
        },
      );
      if (!mounted) return;
      final collected = res['collected'] == true;
      final wbSynced = res['worldbookSynced'] == true;
      if (collected) {
        _sessionOwnedWorkshopKeys.add(_workshopOwnedCacheKey(src, it.id));
      }
      setState(() {
        if (res['state'] is Map) {
          _state = ArcadiaSessionState.fromJson(
            Map<String, dynamic>.from(res['state'] as Map),
          );
        }
        final pts = (res['points'] as num?)?.toInt();
        final localPts = (res['localPoints'] as num?)?.toInt();
        if (pts != null) {
          _profile = src == 'external'
              ? _profile.copyWith(
                  externalPoints: pts,
                  points: localPts ?? _profile.points,
                )
              : _profile.copyWith(points: pts);
        } else if (localPts != null) {
          _profile = _profile.copyWith(points: localPts);
        }
        if (collected) {
          _workshopItems = _workshopItems
              .map((x) => x.id == it.id ? x.copyWith(owned: true) : x)
              .toList();
        }
      });
      if (_archiveData != null) {
        unawaited(_loadArchive());
      }
      widget.onStateChanged?.call();
      final targetName = (res['targetCharacterName'] ?? '主角').toString();
      _snack(
        wbSynced
            ? '已兑换《${it.name}》放入「$targetName」背包，并同步至世界书与「世界」词条！'
            : '已兑换《${it.name}》并放入「$targetName」背包！',
      );
    } catch (e) {
      _snack('兑换失败：$e', isError: true);
    }
  }

  Future<void> _collectWorkshopItem(ArcadiaWorkshopItem it) async {
    if (_collectingItemIds.contains(it.id)) return;
    final src = _resolveItemRequestSource(it);
    setState(() => _collectingItemIds.add(it.id));
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}/collect',
        <String, dynamic>{
          'source': src,
          'characterId': widget.characterId.trim(),
          'free': it.pointPrice == 0,
          'expectedPrice': it.pointPrice,
          'ifUpdatedAt': it.updatedAt,
          if (src == 'external') 'externalItem': it.toExternalSnapshot(),
        },
      );
      if (!mounted) return;
      final alreadyOwned = res['alreadyOwned'] == true;
      final wbSynced = res['worldbookSynced'] == true;
      final boundToSession = res['boundToSession'] == true;
      final pts = (res['points'] as num?)?.toInt();
      final updatedMap = res['item'] is Map
          ? Map<String, dynamic>.from(res['item'] as Map)
          : null;
      _sessionOwnedWorkshopKeys.add(_workshopOwnedCacheKey(src, it.id));
      setState(() {
        if (res['state'] is Map) {
          _state = ArcadiaSessionState.fromJson(
            Map<String, dynamic>.from(res['state'] as Map),
          );
        }
        if (pts != null) {
          _profile = src == 'external'
              ? _profile.copyWith(externalPoints: pts)
              : _profile.copyWith(points: pts);
        }
        if (updatedMap != null) {
          final updated =
              ArcadiaWorkshopItem.fromJson(updatedMap).copyWith(owned: true);
          _workshopItems = _workshopItems
              .map((x) => x.id == it.id ? updated : x)
              .toList();
        } else {
          _workshopItems = _workshopItems
              .map((x) => x.id == it.id ? x.copyWith(owned: true) : x)
              .toList();
        }
      });
      if (_archiveData != null) {
        unawaited(_loadArchive());
      }
      widget.onStateChanged?.call();
      if (wbSynced && boundToSession) {
        _snack(
          alreadyOwned
              ? '已同步《${it.name}》至本地市场、当前角色世界书与「世界」词条'
              : '已收录《${it.name}》并保存至本地市场（离线可用），同步写入世界书与「世界」词条！',
        );
      } else if (wbSynced) {
        _snack(
          alreadyOwned
              ? '《${it.name}》已保存在本地市场并同步至「阿卡狄亚终端 · 物品设定集」世界书'
              : '已收录《${it.name}》至本地市场（离线可用）并写入「阿卡狄亚终端 · 物品设定集」世界书！',
        );
      } else {
        _snack(
          alreadyOwned
              ? '你已拥有《${it.name}》并保存在本地市场'
              : '已永久收录《${it.name}》并保存在本地市场（离线可用）',
        );
      }
    } catch (e) {
      _snack('收录失败：$e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _collectingItemIds.remove(it.id));
      }
    }
  }

  Future<void> _voteWorkshopItem(ArcadiaWorkshopItem it, String vote) async {
    final src = _resolveItemRequestSource(it);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}/vote?vote=$vote&source=${Uri.encodeQueryComponent(src)}',
        const <String, dynamic>{},
      );
      if (!mounted) return;
      if (res['item'] is Map) {
        var updated = ArcadiaWorkshopItem.fromJson(
          Map<String, dynamic>.from(res['item'] as Map),
        );
        final cacheKey = _workshopOwnedCacheKey(src, it.id);
        if (!updated.owned &&
            (it.owned || _sessionOwnedWorkshopKeys.contains(cacheKey))) {
          updated = updated.copyWith(owned: true);
        }
        setState(() {
          _workshopItems = _workshopItems
              .map((x) => x.id == it.id ? updated : x)
              .toList();
        });
      }
    } catch (e) {
      _snack('操作失败：$e', isError: true);
    }
  }

  Future<void> _toggleFavoriteWorkshopItem(ArcadiaWorkshopItem it) async {
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}/favorite',
        const <String, dynamic>{},
      );
      if (!mounted) return;
      final fav = res['favorite'] == true;
      setState(() {
        _workshopItems = _workshopItems
            .map((x) => x.id == it.id ? x.copyWith(favorite: fav) : x)
            .toList();
      });
      _snack(fav ? '已收藏《${it.name}》' : '已取消收藏《${it.name}》');
    } catch (e) {
      _snack('收藏操作失败：$e', isError: true);
    }
  }

  Future<void> _removeLocalCollectedCache(ArcadiaWorkshopItem it) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移出本地已收录市场', style: TextStyle(fontSize: 15)),
        content: Text(
          '确定要将《${it.name}》从本地市场移除吗？（仅移除本机离线收录缓存，不影响原插件服务器或已放入角色背包的物品）',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认移出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await TavernApiClient.instance.deleteJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}/collected-cache',
      );
      if (!mounted) return;
      setState(() {
        _workshopItems = _workshopItems.where((x) => x.id != it.id).toList();
        _sessionOwnedWorkshopKeys.remove(_workshopOwnedCacheKey('local', it.id));
        _sessionOwnedWorkshopKeys.remove(_workshopOwnedCacheKey('external', it.id));
      });
      if (_archiveData != null) {
        unawaited(_loadArchive());
      }
      _snack('已将《${it.name}》移出本地已收录市场');
    } catch (e) {
      _snack('移出失败：$e', isError: true);
    }
  }

  Future<void> _deleteWorkshopItem(ArcadiaWorkshopItem it) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认下架作品', style: TextStyle(fontSize: 15)),
        content: Text(
          '确定要从阿卡狄亚创意工坊下架《${it.name}》吗？（已收录玩家的永久快照不受影响）',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认下架'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final src = it.source == 'external' ? 'external' : _lastNetworkSource;
    try {
      await TavernApiClient.instance.deleteJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(it.id)}?source=${Uri.encodeQueryComponent(src)}',
      );
      if (!mounted) return;
      setState(() {
        _workshopItems = _workshopItems.where((x) => x.id != it.id).toList();
        _profile = _profile.copyWith(
          worksCount: math.max(0, _profile.worksCount - 1),
        );
      });
      _snack('已下架作品《${it.name}》');
    } catch (e) {
      _snack('下架失败：$e', isError: true);
    }
  }

  // 上传道具表单
  final TextEditingController _upNameCtrl = TextEditingController();
  final TextEditingController _upSummaryCtrl = TextEditingController();
  final TextEditingController _upEffectsCtrl = TextEditingController();
  final TextEditingController _upPriceCtrl = TextEditingController(text: '20');
  final TextEditingController _upPointPriceCtrl = TextEditingController(text: '0');
  String _upCategory = '道具';
  String _upItemType = '工具';
  String _upQuality = '稀有';

  Widget _buildUploadWorkshopItemView(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    final cats = _upstream.categories.isNotEmpty
        ? _upstream.categories
        : const <String>['道具', '装备', '饰品', '武器', '消耗品'];
    if (!cats.contains(_upCategory)) _upCategory = cats.first;
    final subTypes = _upstream.typesByCategory[_upCategory] ?? const <String>['特殊道具'];
    if (!subTypes.contains(_upItemType)) _upItemType = subTypes.first;

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          '发布道具至阿卡狄亚创意工坊（arcadia-item v2 规范）',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _rose),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _upNameCtrl,
          decoration: const InputDecoration(labelText: '道具名称 *', isDense: true),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _upCategory,
                isDense: true,
                decoration: const InputDecoration(labelText: '商品大类'),
                items: cats
                    .map((c) => DropdownMenuItem(value: c, child: Text(c, style: const TextStyle(fontSize: 12))))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _upCategory = v);
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _upItemType,
                isDense: true,
                decoration: const InputDecoration(labelText: '细分类型'),
                items: subTypes
                    .map((t) => DropdownMenuItem(value: t, child: Text(t, style: const TextStyle(fontSize: 12))))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _upItemType = v);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _upQuality,
                isDense: true,
                decoration: const InputDecoration(labelText: '品质'),
                items: kArcadiaQualities
                    .map((q) => DropdownMenuItem(value: q, child: Text(q, style: TextStyle(fontSize: 12, color: arcadiaQualityColor(q)))))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _upQuality = v);
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _upPriceCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '单次兑换价 (狄隆)', isDense: true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _upPointPriceCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '收录授权价 (0=免费)', isDense: true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _upSummaryCtrl,
          maxLines: 2,
          decoration: const InputDecoration(labelText: '展示简介', isDense: true),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _upEffectsCtrl,
          maxLines: 4,
          decoration: const InputDecoration(labelText: '物品效果（每行一条）', isDense: true),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _rose),
          onPressed: _publishingItem
              ? null
              : () async {
                  final name = _upNameCtrl.text.trim();
                  if (name.isEmpty) {
                    _snack('请填写道具名称', isError: true);
                    return;
                  }
                  final redeemPrice = int.tryParse(_upPriceCtrl.text.trim());
                  final pointPrice = int.tryParse(_upPointPriceCtrl.text.trim());
                  if (redeemPrice == null || redeemPrice < 0) {
                    _snack('单次兑换价必须为非负整数', isError: true);
                    return;
                  }
                  if (pointPrice == null || pointPrice < 0) {
                    _snack('收录授权价必须为非负整数', isError: true);
                    return;
                  }
                  setState(() => _publishingItem = true);
                  try {
                    final res = await TavernApiClient.instance.postJson(
                      '/api/arcadia/workshop',
                      <String, dynamic>{
                        'source': _effectiveNetworkSource,
                        'name': name,
                        'productCategory': _upCategory,
                        'itemType': _upItemType,
                        'quality': _upQuality,
                        'pointPrice': pointPrice,
                        'redeemPrice': redeemPrice,
                        'summary': _upSummaryCtrl.text.trim(),
                        'effects': _upEffectsCtrl.text
                            .split('\n')
                            .map((e) => e.trim())
                            .where((e) => e.isNotEmpty)
                            .toList(),
                      },
                    );
                    if (!mounted) return;
                    _upNameCtrl.clear();
                    _upSummaryCtrl.clear();
                    _upEffectsCtrl.clear();
                    _upPriceCtrl.text = '20';
                    _upPointPriceCtrl.text = '0';
                    if (res['profile'] is Map) {
                      _profile = ArcadiaCreatorProfile.fromJson(
                        Map<String, dynamic>.from(res['profile'] as Map),
                      );
                    }
                    _snack('作品《$name》已发布至阿卡狄亚创意工坊！');
                    setState(() => _networkSubTab = 'workshop');
                    await _loadWorkshop(mineOnly: false);
                  } catch (e) {
                    _snack('发布失败：$e', isError: true);
                  } finally {
                    if (mounted) setState(() => _publishingItem = false);
                  }
                },
          icon: _publishingItem
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.cloud_upload_outlined, size: 16),
          label: Text(_publishingItem ? '正在发布…' : '确认发布至创意工坊'),
        ),
      ],
    );
  }

  // ─────────────── 3. 人物页（完整 7 大模块：概览/技能/效果/身体/关系/纹身/改造 + 分组人物列表） ───────────────

  (List<ArcadiaRoleCharacter>, String) _applyCharacterRoleChange(
    List<ArcadiaRoleCharacter> existing,
    ArcadiaRoleCharacter target, {
    bool isNew = false,
  }) {
    final prev = existing.where((x) => x.id == target.id).firstOrNull;
    final promotedToProtag = target.role == 'protagonist' &&
        (isNew || prev == null || prev.role != 'protagonist');
    final demotedFromProtag = !isNew &&
        prev != null &&
        prev.role == 'protagonist' &&
        target.role != 'protagonist';

    final list = <ArcadiaRoleCharacter>[];
    final demotedOldNames = <String>[];
    for (final c in existing) {
      if (c.id == target.id) {
        continue;
      }
      if (target.role == 'protagonist' && c.role == 'protagonist') {
        demotedOldNames.add(c.name);
        list.add(
          c.copyWith(
            role: 'major',
            relation: c.relation.trim() == '本人' ? '剧情人物' : c.relation,
          ),
        );
      } else {
        list.add(c);
      }
    }

    final finalTarget = target.role == 'protagonist'
        ? target.copyWith(
            locked: true,
            relation: target.relation.trim().isEmpty ||
                    target.relation.trim() == '剧情人物'
                ? '本人'
                : target.relation,
          )
        : target;

    if (finalTarget.role == 'protagonist') {
      list.insert(0, finalTarget);
    } else if (isNew) {
      list.add(finalTarget);
    } else {
      final oldIdx = existing.indexWhere((x) => x.id == target.id);
      final insertAt =
          (oldIdx >= 0 && oldIdx <= list.length) ? oldIdx : list.length;
      list.insert(insertAt, finalTarget);
    }

    String toast;
    if (promotedToProtag) {
      toast = demotedOldNames.isNotEmpty
          ? '已将「${finalTarget.name}」设为唯一主角（原主角「${demotedOldNames.join('、')}」已转为重要角色）'
          : '已将「${finalTarget.name}」设为唯一主角并锁定身份';
    } else if (demotedFromProtag) {
      toast = '已将「${finalTarget.name}」调整为配角，可在人物列表指定新的唯一主角';
    } else if (isNew) {
      toast = '已登记人物「${finalTarget.name}」';
    } else {
      toast = '已更新人物「${finalTarget.name}」档案';
    }
    return (list, toast);
  }

  Widget _buildCharactersTab(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    return ArcadiaCharacterDetailPanel(
      state: _state,
      panelBg: panelBg,
      borderCol: borderCol,
      roseColor: _rose,
      goldColor: _gold,
      syncingDb: _syncingDb,
      onSelectCharacter: (cid) => setState(() {
        _state = _state.copyWith(selectedCharacterId: cid);
      }),
      onUpdateCharacter: (updated) {
        final (nextChars, toast) =
            _applyCharacterRoleChange(_state.characters, updated);
        unawaited(
          _persistState(
            _state.copyWith(
              enabled: true,
              selectedCharacterId: updated.id,
              characters: nextChars,
            ),
            toast: toast,
          ),
        );
      },
      onDeleteCharacter: (removed) {
        final nextChars =
            _state.characters.where((x) => x.id != removed.id).toList();
        final nextSel = nextChars.isNotEmpty ? nextChars.first.id : '';
        unawaited(
          _persistState(
            _state.copyWith(
              characters: nextChars,
              selectedCharacterId: nextSel,
            ),
            toast: '已移除人物「${removed.name}」',
          ),
        );
      },
      onOpenAddCharacter: _openAddCharacterDialog,
      onOpenBag: (c) => setState(() {
        _state = _state.copyWith(selectedCharacterId: c.id);
        _itemCategoryFilter = '全部';
        _selectedItemId = c.items.isNotEmpty ? c.items.first.id : null;
        _activeTab = 'items';
      }),
      onSyncFromDatabase: _syncFromDatabase,
      onOpenAiSync: _openAiEditDialog,
    );
  }

  Future<void> _openAddCharacterDialog() async {
    final added = await showDialog<ArcadiaRoleCharacter>(
      context: context,
      builder: (_) => _ArcadiaAddCharacterDialog(
        defaultLocation: _state.world.region,
      ),
    );
    if (!mounted || added == null) return;
    final (nextChars, toast) =
        _applyCharacterRoleChange(_state.characters, added, isNew: true);
    unawaited(
      _persistState(
        _state.copyWith(
          enabled: true,
          selectedCharacterId: added.id,
          characters: nextChars,
        ),
        toast: toast,
      ),
    );
  }

  // ─────────────── 4. 任务页（任务大厅联动 + E~SSS 评级 + 完成直接修改人物属性与领狄隆） ───────────────

  Widget _buildQuestsTab(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '当前委托任务 (${_state.quests.length})',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: _openAddQuestDialog,
              icon: const Icon(Icons.add_task_rounded, size: 15),
              label: const Text('新建委托', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '在右侧「任务」大厅点击「接取到阿卡狄亚」即可绑定人物与属性奖励；完成结算后自动写入目标人物属性并同步正文。',
          style: TextStyle(fontSize: 11, color: tokens.secondaryText),
        ),
        const SizedBox(height: 10),
        ..._state.quests.map((q) {
          final rCol = arcadiaRankColor(q.rank);
          final claimed = q.status == 'claimed';
          final ruleExpanded = _expandedQuestRuleIds.contains(q.id);
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: panelBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: rCol.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: rCol.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${q.rank} 级',
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight: FontWeight.w800,
                          color: rCol,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (q.source == 'task_hall') ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: _rose.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          q.category.isNotEmpty ? q.category : '任务大厅',
                          style: TextStyle(
                            fontSize: 10.2,
                            fontWeight: FontWeight.w700,
                            color: _rose,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        q.title,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Text(
                      '+${q.rewardDilong} 狄隆',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: _gold,
                      ),
                    ),
                  ],
                ),
                if (q.targetCharacterName.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    '目标人物：${q.targetCharacterName}',
                    style: TextStyle(
                      fontSize: 11.2,
                      fontWeight: FontWeight.w600,
                      color: _rose,
                    ),
                  ),
                ],
                if (q.description.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    q.description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.6,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
                if (q.rewardEffects.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: q.rewardEffects
                        .map(
                          (ef) => Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: _rose.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                  color: _rose.withValues(alpha: 0.3)),
                            ),
                            child: Text(
                              ef.displayLabel,
                              style: TextStyle(
                                fontSize: 10.6,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ],
                if (q.ruleContent.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  InkWell(
                    onTap: () => setState(() {
                      if (ruleExpanded) {
                        _expandedQuestRuleIds.remove(q.id);
                      } else {
                        _expandedQuestRuleIds.add(q.id);
                      }
                    }),
                    child: Text(
                      ruleExpanded ? '收起任务规则详情 ▲' : '展开任务规则详情 ▼',
                      style: TextStyle(fontSize: 11, color: _rose),
                    ),
                  ),
                  if (ruleExpanded) ...[
                    const SizedBox(height: 5),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tokens.primaryText.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        q.ruleContent,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.45,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ],
                if (claimed && q.appliedChanges.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFF10B981).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '已结算人物属性变更：',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF34D399),
                          ),
                        ),
                        const SizedBox(height: 3),
                        ...q.appliedChanges.map(
                          (line) => Text(
                            '• $line',
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (claimed)
                      const Text(
                        '✓ 已结算属性并领取奖励',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFF34D399),
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    else
                      FilledButton.tonal(
                        key: Key('arcadia_claim_quest_${q.id}'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _claimingQuestIds.contains(q.id)
                            ? null
                            : () => unawaited(_claimQuest(q)),
                        child: Text(
                          _claimingQuestIds.contains(q.id)
                              ? '结算中…'
                              : (q.rewardEffects.isNotEmpty
                                  ? '完成并修改属性'
                                  : '完成并领取狄隆'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Future<void> _claimQuest(ArcadiaQuestRecord q) async {
    if (_claimingQuestIds.contains(q.id)) return;
    if (widget.bootstrapLoaderOverride == null && !_hasBoundCharacter) {
      _snack('请先在角色聊天会话中打开终端后再领取任务奖励', isError: true);
      return;
    }
    setState(() => _claimingQuestIds.add(q.id));
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/quests/claim',
        <String, dynamic>{
          'characterId': widget.characterId.trim(),
          'questId': q.id,
          'title': q.title,
          'rank': q.rank,
          'rewardDilong': q.rewardDilong,
          'completionMode': q.completionMode,
        },
      );
      if (!mounted) return;
      final applied = (res['appliedChanges'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.trim().isNotEmpty)
          .toList();
      setState(() {
        if (res['state'] is Map) {
          _state = ArcadiaSessionState.fromJson(
            Map<String, dynamic>.from(res['state'] as Map),
          );
        } else {
          _state = _state.copyWith(
            quests: _state.quests
                .map((x) => x.id == q.id
                    ? x.copyWith(status: 'claimed', appliedChanges: applied)
                    : x)
                .toList(),
          );
        }
        if (res['profile'] is Map) {
          _profile = ArcadiaCreatorProfile.fromJson(
            Map<String, dynamic>.from(res['profile'] as Map),
          );
        }
      });
      widget.onStateChanged?.call();
      if (res['alreadyClaimed'] == true) {
        _snack('该任务奖励已领取过');
      } else if (applied.isNotEmpty) {
        _snack('任务完成！+${q.rewardDilong} 狄隆，已修改：${applied.take(2).join('；')}');
      } else {
        _snack('任务完成！已到账 +${q.rewardDilong} 狄隆');
      }
    } catch (e) {
      _snack('领奖失败：$e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _claimingQuestIds.remove(q.id));
      }
    }
  }

  Future<void> _openAddQuestDialog() async {
    final added = await showDialog<ArcadiaQuestRecord>(
      context: context,
      builder: (_) => _ArcadiaAddQuestDialog(
        characters: _state.characters,
      ),
    );
    if (!mounted || added == null) return;
    unawaited(
      _persistState(
        _state.copyWith(
          enabled: true,
          quests: <ArcadiaQuestRecord>[added, ..._state.quests],
        ),
        toast: '已创建委托《${added.title}》',
      ),
    );
  }

  // ─────────────── 5. 世界页（全量世界图谱 + 地点全图 + 势力 + 世界词条与事件 + 当前场景切片） ───────────────

  Widget _buildWorldTab(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    return ArcadiaWorldFullPanel(
      world: _state.world,
      dayCtrl: _worldDayCtrl,
      regionCtrl: _worldRegionCtrl,
      visCtrl: _worldVisCtrl,
      weatherCtrl: _worldWeatherCtrl,
      sceneCtrl: _worldSceneCtrl,
      panelBg: panelBg,
      borderCol: borderCol,
      roseColor: _rose,
      syncingDb: _syncingDb,
      onSaveWorld: (nextWorld) {
        unawaited(
          _persistState(
            _state.copyWith(
              enabled: true,
              world: nextWorld,
            ),
            toast: '已保存全量世界观与当前实况',
          ),
        );
      },
      onSyncFromDatabase: _syncFromDatabase,
      onOpenAiSync: _openAiEditDialog,
    );
  }

  // ─────────────── 6. 档案页（原生记忆编年史 + 称号成就 + 兑换权 + 流水） ───────────────

  Widget _buildArchiveTab(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    if (_loadingArchive) {
      return Center(child: CircularProgressIndicator(strokeWidth: 2, color: _rose));
    }
    final chronicle = (_archiveData?['chronicle'] as List<dynamic>? ?? const []);
    final directives =
        (_archiveData?['directives'] as List<dynamic>? ?? const []);
    final licenses = (_archiveData?['licenses'] as List<dynamic>? ?? const []);
    final favorites =
        (_archiveData?['favorites'] as List<dynamic>? ?? const []);
    final privateItems =
        (_archiveData?['privateItems'] as List<dynamic>? ?? const []);
    final drafts = (_archiveData?['drafts'] as List<dynamic>? ?? const []);
    final ledger = (_archiveData?['ledger'] as List<dynamic>? ?? const []);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 创作者称号卡片
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderCol),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '旅人称号与成就（当前佩戴：${_profile.activeTitleName} · 累计任务 ${_profile.questTotal}）',
                style: TextStyle(
                  fontSize: 12.4,
                  fontWeight: FontWeight.w700,
                  color: _rose,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _profile.titles.map((t) {
                  final active = t.id == _profile.activeTitleId;
                  return ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      t.unlocked ? t.name : '🔒 ${t.name}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    onPressed: !t.unlocked || active
                        ? null
                        : () async {
                            try {
                              final r = await TavernApiClient.instance.postJson(
                                '/api/arcadia/profile/title',
                                <String, dynamic>{'titleId': t.id},
                              );
                              if (r['profile'] is Map && mounted) {
                                setState(() {
                                  _profile = ArcadiaCreatorProfile.fromJson(
                                    Map<String, dynamic>.from(r['profile'] as Map),
                                  );
                                });
                              }
                              _snack('已佩戴称号「${t.name}」');
                            } catch (e) {
                              _snack('切换称号失败：$e', isError: true);
                            }
                          },
                  );
                }).toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '墨屿原生剧情编年史（同步读取 ${_archiveData?['chronicleCount'] ?? 0} 条）',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 6),
        if (chronicle.isEmpty)
          Text(
            '当前角色暂无已提取的剧情纪要',
            style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
          )
        else
          ...chronicle.reversed.take(12).map((e) {
            final m = e is Map ? e : const {};
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: panelBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '#${m['entryIndex'] ?? ''} ${m['title'] ?? '剧情纪要'}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    (m['summary'] ?? '').toString(),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.3,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
            );
          }),
        if (directives.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            '长期写作约定 (${directives.length})',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 6),
          ...directives.take(8).map((d) {
            final m = d is Map ? d : const {};
            return Container(
              margin: const EdgeInsets.only(bottom: 5),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: panelBg,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: borderCol),
              ),
              child: Text(
                '${m['title'] ?? '约定'}：${m['summary'] ?? ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.4, color: tokens.secondaryText),
              ),
            );
          }),
        ],
        const SizedBox(height: 10),
        Text(
          '已收录兑换权 (${licenses.length}) · 收藏 (${favorites.length})',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 6),
        if (licenses.isEmpty && favorites.isEmpty)
          Text(
            '暂无收录或收藏的工坊作品',
            style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
          )
        else ...[
          ...licenses.take(20).map((lic) {
            final m = lic is Map ? Map<String, dynamic>.from(lic) : <String, dynamic>{};
            final licItem = ArcadiaWorkshopItem(
              id: (m['entryId'] ?? m['id'] ?? '').toString(),
              name: (m['name'] ?? '兑换权快照').toString(),
              source: (m['source'] ?? 'local').toString(),
              authorName: (m['authorName'] ?? '').toString(),
              productCategory: (m['category'] ?? '道具').toString(),
              itemType: (m['itemType'] ?? '特殊道具').toString(),
              quality: (m['quality'] ?? '普通').toString(),
              pointPrice: (m['pointPrice'] as num?)?.toInt() ?? 0,
              redeemPrice: (m['redeemPrice'] as num?)?.toInt() ?? 0,
              worldName: (m['worldName'] ?? '阿卡狄亚').toString(),
              summary: (m['summary'] ?? '').toString(),
              rawContent: (m['rawContent'] ?? '').toString(),
              owned: true,
              package: m['snapshot'] is Map
                  ? Map<String, dynamic>.from(m['snapshot'] as Map)
                  : const <String, dynamic>{},
            );
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.verified_outlined, size: 16, color: _gold),
              onTap: licItem.id.isNotEmpty
                  ? () => unawaited(_openWorkshopItemDetail(licItem))
                  : null,
              title: Text(
                licItem.name,
                style: const TextStyle(fontSize: 12),
              ),
              subtitle: Text(
                [
                  if (licItem.isLocalCached)
                    '本地已保存'
                  else if (licItem.source == 'external')
                    '原插件服',
                  licItem.quality,
                  if (licItem.productCategory.trim().isNotEmpty)
                    licItem.productCategory.trim(),
                  '兑换 ${licItem.redeemPrice} 狄隆',
                ].join(' · '),
                style: TextStyle(fontSize: 10.8, color: tokens.secondaryText),
              ),
              trailing: licItem.id.isNotEmpty
                  ? FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                      ),
                      onPressed: () => unawaited(_redeemItemToBag(licItem)),
                      child: const Text(
                        '兑换入袋',
                        style: TextStyle(fontSize: 10.6),
                      ),
                    )
                  : null,
            );
          }),
          ...favorites.take(8).map((fav) {
            final m = fav is Map ? fav : const {};
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.star_rounded, size: 16, color: _rose),
              title: Text(
                (m['name'] ?? '收藏作品').toString(),
                style: const TextStyle(fontSize: 12),
              ),
              subtitle: Text(
                '${m['quality'] ?? '普通'} · 作者 ${m['authorName'] ?? ''}',
                style: TextStyle(fontSize: 10.8, color: tokens.secondaryText),
              ),
            );
          }),
        ],
        if (privateItems.isNotEmpty || drafts.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            '私人道具归档 (${privateItems.length}) · 草稿箱 (${drafts.length})',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 6),
          for (final rec in [...privateItems.take(8), ...drafts.take(8)])
            if (rec is Map)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  (rec['title'] ?? '未命名归档').toString(),
                  style: const TextStyle(fontSize: 12),
                ),
                subtitle: Text(
                  '版本 r${rec['revision'] ?? 1}',
                  style: TextStyle(fontSize: 10.5, color: tokens.secondaryText),
                ),
                trailing: IconButton(
                  tooltip: '删除归档',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  onPressed: () async {
                    final rid = (rec['id'] ?? '').toString();
                    if (rid.isEmpty) return;
                    try {
                      await TavernApiClient.instance
                          .deleteJson('/api/arcadia/archive/${Uri.encodeComponent(rid)}');
                      _snack('已删除归档记录');
                      await _loadArchive();
                    } catch (e) {
                      _snack('删除失败：$e', isError: true);
                    }
                  },
                ),
              ),
        ],
        const SizedBox(height: 10),
        Text(
          '狄隆流水 (${ledger.length})',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 6),
        ...ledger.take(10).map((item) {
          final m = item is Map ? item : const {};
          final amt = (m['amount'] as num?)?.toInt() ?? 0;
          return ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              (m['title'] ?? '').toString(),
              style: const TextStyle(fontSize: 12),
            ),
            trailing: Text(
              '${amt >= 0 ? '+$amt' : '$amt'} 狄隆 (余 ${m['balance'] ?? 0})',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: amt >= 0 ? const Color(0xFF34D399) : _rose,
              ),
            ),
          );
        }),
      ],
    );
  }

  // ─────────────── 7. 工具页（正文注入开关 + 上游仓库实时更新 + 导入导出） ───────────────

  Widget _buildToolsTab(
    BuildContext context,
    Color panelBg,
    Color borderCol,
  ) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 同步注入正文控制卡
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderCol),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '启用阿卡狄亚终端（同步注入酒馆正文上下文）',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    '开启后，AI 生成正文将实时感知角色金钱、随身物品、装备、进行中任务与世界状态',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: _state.enabled,
                  onChanged: (v) => unawaited(
                    _persistState(
                      _state.copyWith(enabled: v),
                      toast: v ? '已启用阿卡狄亚终端正文联动' : '已关闭正文联动',
                    ),
                  ),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '附带注入官方常驻条目（终端简介）',
                    style: TextStyle(fontSize: 12.2),
                  ),
                  value: _state.injectResidentEntries,
                  onChanged: (v) => unawaited(
                    _persistState(_state.copyWith(injectResidentEntries: v)),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 上游 GitHub 仓库实时同步卡片
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _rose.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.cloud_sync_rounded, size: 17, color: _rose),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '上游仓库实时跟踪 · v${_upstream.version}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '跟踪仓库：${_upstream.repo}\n'
                '同步来源：${_upstream.source} · 已同步 ${_upstream.categories.length} 大商品分类与 ${_upstream.tagGroups.length} 组词库标签'
                '${_upstream.lastSyncAt.isNotEmpty ? '\n最近同步：${_upstream.lastSyncAt}' : ''}',
                style: TextStyle(
                  fontSize: 11.4,
                  height: 1.45,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _syncingUpstream
                    ? null
                    : () => _bootstrap(syncUpstream: true),
                icon: const Icon(Icons.sync_rounded, size: 15),
                label: Text(
                  _syncingUpstream ? '正在同步上游…' : '同步 GitHub 最新词库与版本',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.6),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 可选外接上游 ArcadiaItemWorkshop-v2 独立服务端配置
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderCol),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '可选：连接原插件 ArcadiaItemWorkshop-v2/v1 服务端',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '推荐使用账号密码一键登录（支持 HTTPS 与公网 HTTP 地址），登录后万界频道与兑换中心自动直连原服；也支持下方手动填令牌。',
                style: TextStyle(fontSize: 11, color: tokens.secondaryText),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _rose,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _openExternalLoginDialog,
                    icon: const Icon(Icons.login_rounded, size: 15),
                    label: Text(
                      _profile.externalConnected
                          ? '已登录原服 (${_profile.externalUsername}) · 切换账号'
                          : '账号密码登录原插件服务器',
                      style: const TextStyle(fontSize: 11.6),
                    ),
                  ),
                  if (_profile.externalConnected)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _logoutExternalServer,
                      icon: const Icon(Icons.logout_rounded, size: 14),
                      label: const Text('退出原服登录',
                          style: TextStyle(fontSize: 11.4)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _extServerUrlCtrl,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '外部服务器地址（HTTPS 或公网 HTTP，留空停用）',
                  hintText: 'https://your-arcadia-server.example.com',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _extServerTokenCtrl,
                obscureText: true,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: _profile.hasExternalToken
                      ? '访问令牌（已配置，留空保持不变，输入新令牌则覆盖）'
                      : '访问令牌（可选）',
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _savingExternalServer
                    ? null
                    : () async {
                        setState(() => _savingExternalServer = true);
                        try {
                          final res = await TavernApiClient.instance.putJson(
                            '/api/arcadia/external-server',
                            <String, dynamic>{
                              'serverUrl': _extServerUrlCtrl.text.trim(),
                              'token': _extServerTokenCtrl.text.trim(),
                            },
                          );
                          if (!mounted) return;
                          setState(() {
                            _profile = _profile.copyWith(
                              externalServerUrl:
                                  (res['externalServerUrl'] ?? '').toString(),
                              hasExternalToken: res['hasExternalToken'] == true,
                            );
                          });
                          _extServerTokenCtrl.clear();
                          _snack('已保存外部服务器配置');
                        } catch (e) {
                          _snack('保存外部服务器配置失败：$e', isError: true);
                        } finally {
                          if (mounted) {
                            setState(() => _savingExternalServer = false);
                          }
                        }
                      },
                icon: const Icon(Icons.link_rounded, size: 15),
                label: Text(
                  _savingExternalServer ? '保存中…' : '保存外部服务配置',
                  style: const TextStyle(fontSize: 11.6),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 导出 JSON
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () {
                final raw = const JsonEncoder.withIndent('  ')
                    .convert(_state.toJson());
                unawaited(
                  Clipboard.setData(ClipboardData(text: raw)).catchError((_) {}),
                );
                _snack('已复制当前阿卡狄亚终端完整 JSON 配置');
              },
              icon: const Icon(Icons.copy_rounded, size: 15),
              label: const Text('导出终端 JSON'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 宽屏大窗形态打开「阿卡狄亚终端」（完美呈现三栏桌面大师视图）
Future<void> showArcadiaTerminalDialog(
  BuildContext context, {
  required String characterId,
  required Color accentColor,
  String? initialTab,
  VoidCallback? onStateChanged,
}) {
  final tokens = context.tavernTokens;
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final sz = MediaQuery.sizeOf(ctx);
      final w = math.min(1180.0, math.max(0.0, sz.width - 28.0));
      final h = math.min(820.0, math.max(0.0, sz.height - 28.0));
      return Dialog(
        backgroundColor:
            tokens.isDark ? const Color(0xFF0E1017) : const Color(0xFFF6F7FB),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: tokens.glassBorder),
        ),
        insetPadding: const EdgeInsets.all(14),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            width: w,
            height: h,
            child: ArcadiaTerminalView(
              characterId: characterId,
              accentColor: accentColor,
              compact: false,
              initialTab: initialTab,
              onClose: () => Navigator.of(ctx).pop(),
              onStateChanged: onStateChanged,
            ),
          ),
        ),
      );
    },
  );
}

class _UnderlineTab extends StatelessWidget {
  const _UnderlineTab({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.only(bottom: 5),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? accent : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? accent : tokens.secondaryText,
          ),
        ),
      ),
    );
  }
}

class _NetSubBtn extends StatelessWidget {
  const _NetSubBtn({
    super.key,
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: tokens.isDark ? 0.24 : 0.16)
                : tokens.primaryText.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.55)
                  : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.2,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? tokens.primaryText : tokens.secondaryText,
            ),
          ),
        ),
      ),
    );
  }
}

class _TinyIconBtn extends StatelessWidget {
  const _TinyIconBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.color,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            icon,
            size: 14,
            color: color ?? tokens.secondaryText,
          ),
        ),
      ),
    );
  }
}

// ─────────────── 独立生命周期弹窗（确保所有控制器在退出动画完全结束后由 State.dispose 安全释放） ───────────────

class _ArcadiaAiEditDialog extends StatefulWidget {
  const _ArcadiaAiEditDialog({
    required this.characterId,
    required this.roseColor,
    required this.onError,
    this.initialProtagonistName = '',
    this.candidateCharacterNames = const <String>[],
  });

  final String characterId;
  final Color roseColor;
  final ValueChanged<String> onError;
  final String initialProtagonistName;
  final List<String> candidateCharacterNames;

  @override
  State<_ArcadiaAiEditDialog> createState() => _ArcadiaAiEditDialogState();
}

class _ArcadiaAiEditDialogState extends State<_ArcadiaAiEditDialog> {
  final TextEditingController _instCtrl = TextEditingController();
  late final TextEditingController _protagCtrl =
      TextEditingController(text: widget.initialProtagonistName);
  String _mode = 'sync_from_chat';
  bool _running = false;

  @override
  void dispose() {
    _instCtrl.dispose();
    _protagCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_running) return;
    setState(() => _running = true);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/ai-edit',
        <String, dynamic>{
          'characterId': widget.characterId,
          'mode': _mode,
          'instruction': _instCtrl.text.trim(),
          'protagonistName': _protagCtrl.text.trim(),
        },
        timeout: const Duration(seconds: 95),
      );
      if (!mounted) return;
      Navigator.of(context).pop(res);
    } catch (e) {
      if (mounted) setState(() => _running = false);
      widget.onError('AI 编辑失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final sz = MediaQuery.sizeOf(context);
    final dialogW = math.min(440.0, math.max(240.0, sz.width - 72.0));
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        backgroundColor:
            tokens.isDark ? const Color(0xFF151824) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: widget.roseColor.withValues(alpha: 0.35)),
        ),
        title: Row(
          children: [
            Icon(Icons.auto_awesome_rounded, color: widget.roseColor, size: 19),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'AI 编辑 · 直连酒馆当前模型',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: dialogW,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'sync_from_chat',
                      label: Text('同步最新剧情', style: TextStyle(fontSize: 12)),
                      icon: Icon(Icons.sync_rounded, size: 15),
                    ),
                    ButtonSegment(
                      value: 'instruction',
                      label: Text('按指令生成/修改', style: TextStyle(fontSize: 12)),
                      icon: Icon(Icons.edit_rounded, size: 15),
                    ),
                  ],
                  selected: <String>{_mode},
                  onSelectionChanged:
                      _running ? null : (s) => setState(() => _mode = s.first),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _protagCtrl,
                  enabled: !_running,
                  style: const TextStyle(fontSize: 12.5),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: '锁定唯一主角（防止 AI 错认或覆盖主角）',
                    hintText: '输入唯一主角真名（如：小糖），留空则沿用当前主角',
                    prefixIcon: Icon(
                      Icons.shield_outlined,
                      size: 16,
                      color: widget.roseColor,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                if (widget.candidateCharacterNames.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: widget.candidateCharacterNames.take(6).map((n) {
                      final active = _protagCtrl.text.trim() == n;
                      return ChoiceChip(
                        label: Text(n, style: const TextStyle(fontSize: 11)),
                        selected: active,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: _running
                            ? null
                            : (_) => setState(() => _protagCtrl.text = n),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _instCtrl,
                  enabled: !_running,
                  maxLines: 4,
                  style: const TextStyle(fontSize: 12.8),
                  decoration: InputDecoration(
                    hintText: _mode == 'sync_from_chat'
                        ? '可选补充说明（已开启增量保护：仅补全最新物品/状态，不会清空背包或乱改既有角色属性）'
                        : '例如：给小糖添加传说品质「分离环」并加入背包（未提及的角色与属性将自动完整保留）',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _running ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: widget.roseColor),
            onPressed: _running ? null : () => unawaited(_submit()),
            icon: _running
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome_rounded, size: 15),
            label: Text(_running ? '执行中…' : '立即执行'),
          ),
        ],
      ),
    );
  }
}

class _ArcadiaItemEditorDialog extends StatefulWidget {
  const _ArcadiaItemEditorDialog({
    required this.existing,
    required this.categories,
    required this.typesByCategory,
    required this.currencyUnit,
    required this.defaultEquipped,
    required this.roseColor,
  });

  final ArcadiaItemRecord? existing;
  final List<String> categories;
  final Map<String, List<String>> typesByCategory;
  final String currencyUnit;
  final bool defaultEquipped;
  final Color roseColor;

  @override
  State<_ArcadiaItemEditorDialog> createState() =>
      _ArcadiaItemEditorDialogState();
}

class _ArcadiaItemEditorDialogState extends State<_ArcadiaItemEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _unitCtrl;
  late final TextEditingController _valCtrl;
  late final TextEditingController _slotCtrl;
  late final TextEditingController _stateCtrl;
  late final TextEditingController _durCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _effCtrl;
  late final TextEditingController _originCtrl;
  late String _cat;
  late String _itemType;
  late String _quality;
  late bool _equipped;

  List<String> _typesFor(String c) =>
      widget.typesByCategory[c] ?? const <String>['特殊道具'];

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _nameCtrl = TextEditingController(text: ex?.name ?? '');
    _qtyCtrl = TextEditingController(text: '${ex?.quantity ?? 1}');
    _unitCtrl = TextEditingController(text: ex?.unit ?? '件');
    _valCtrl = TextEditingController(text: '${ex?.value ?? 0}');
    _slotCtrl = TextEditingController(text: ex?.slot ?? '');
    _stateCtrl = TextEditingController(text: ex?.state ?? '完美');
    _durCtrl = TextEditingController(text: '${ex?.durability ?? 100}');
    _descCtrl = TextEditingController(text: ex?.description ?? '');
    _effCtrl = TextEditingController(
      text: (ex?.effects ?? const <String>[]).join('\n'),
    );
    _originCtrl = TextEditingController(text: ex?.origin ?? '');

    _cat = widget.categories.contains(ex?.category)
        ? ex!.category
        : widget.categories.first;
    final subTypes = _typesFor(_cat);
    _itemType = subTypes.contains(ex?.itemType) ? ex!.itemType : subTypes.first;
    _quality =
        kArcadiaQualities.contains(ex?.quality) ? ex!.quality : '普通';
    _equipped = ex?.equipped ?? widget.defaultEquipped;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _qtyCtrl.dispose();
    _unitCtrl.dispose();
    _valCtrl.dispose();
    _slotCtrl.dispose();
    _stateCtrl.dispose();
    _durCtrl.dispose();
    _descCtrl.dispose();
    _effCtrl.dispose();
    _originCtrl.dispose();
    super.dispose();
  }

  Widget _responsiveTriple(bool narrow, List<Widget> children) {
    if (narrow) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            children[i],
          ],
        ],
      );
    }
    return Row(
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: children[i]),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final subTypes = _typesFor(_cat);
    if (!subTypes.contains(_itemType)) _itemType = subTypes.first;
    final sz = MediaQuery.sizeOf(context);
    final dialogW = math.min(480.0, math.max(240.0, sz.width - 72.0));
    final narrow = dialogW < 360.0;

    return AlertDialog(
      backgroundColor: tokens.isDark ? const Color(0xFF151824) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: tokens.glassBorder),
      ),
      title: Text(
        widget.existing == null
            ? '新增随身物品'
            : '编辑物品 · ${widget.existing!.name}',
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: dialogW,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '物品名称 *',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              _responsiveTriple(narrow, [
                DropdownButtonFormField<String>(
                  initialValue: _cat,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '分类'),
                  items: widget.categories
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c, style: const TextStyle(fontSize: 12.5)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _cat = v);
                  },
                ),
                DropdownButtonFormField<String>(
                  initialValue: _itemType,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '类型'),
                  items: subTypes
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(t, style: const TextStyle(fontSize: 12.5)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _itemType = v);
                  },
                ),
                DropdownButtonFormField<String>(
                  initialValue: _quality,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '品质'),
                  items: kArcadiaQualities
                      .map(
                        (q) => DropdownMenuItem(
                          value: q,
                          child: Text(
                            q,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: arcadiaQualityColor(q),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _quality = v);
                  },
                ),
              ]),
              const SizedBox(height: 10),
              _responsiveTriple(narrow, [
                TextField(
                  controller: _qtyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '数量',
                    isDense: true,
                  ),
                ),
                TextField(
                  controller: _unitCtrl,
                  decoration: const InputDecoration(
                    labelText: '单位',
                    isDense: true,
                  ),
                ),
                TextField(
                  controller: _valCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '估值 (${widget.currencyUnit})',
                    isDense: true,
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              _responsiveTriple(narrow, [
                TextField(
                  controller: _stateCtrl,
                  decoration: const InputDecoration(
                    labelText: '状态（如 完美/磨损）',
                    isDense: true,
                  ),
                ),
                TextField(
                  controller: _durCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '耐久 (0-100)',
                    isDense: true,
                  ),
                ),
                TextField(
                  controller: _slotCtrl,
                  decoration: const InputDecoration(
                    labelText: '装备部位',
                    isDense: true,
                  ),
                ),
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  '当前已穿戴 / 装备',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _equipped,
                onChanged: (v) => setState(() => _equipped = v),
              ),
              TextField(
                controller: _descCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '外观与详细描述',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _effCtrl,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '效果列表（每行一条效果）',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _originCtrl,
                decoration: const InputDecoration(
                  labelText: '来历备注',
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: widget.roseColor),
          onPressed: () {
            final n = _nameCtrl.text.trim();
            if (n.isEmpty) return;
            final record = ArcadiaItemRecord(
              id: widget.existing?.id ??
                  'itm_${DateTime.now().millisecondsSinceEpoch}',
              name: n,
              category: _cat,
              itemType: _itemType,
              quality: _quality,
              quantity: math.max(1, int.tryParse(_qtyCtrl.text.trim()) ?? 1),
              unit: _unitCtrl.text.trim().isEmpty ? '件' : _unitCtrl.text.trim(),
              value: math.max(0, int.tryParse(_valCtrl.text.trim()) ?? 0),
              state: _stateCtrl.text.trim().isEmpty
                  ? '完美'
                  : _stateCtrl.text.trim(),
              durability:
                  (int.tryParse(_durCtrl.text.trim()) ?? 100).clamp(0, 100),
              slot: _slotCtrl.text.trim(),
              description: _descCtrl.text.trim(),
              effects: _effCtrl.text
                  .split('\n')
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList(),
              origin: _originCtrl.text.trim(),
              locked: widget.existing?.locked ?? false,
              equipped: _equipped,
            );
            Navigator.of(context).pop(record);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ArcadiaCurrencyDialog extends StatefulWidget {
  const _ArcadiaCurrencyDialog({
    required this.characterName,
    required this.initialMoney,
    required this.initialUnit,
  });

  final String characterName;
  final int initialMoney;
  final String initialUnit;

  @override
  State<_ArcadiaCurrencyDialog> createState() => _ArcadiaCurrencyDialogState();
}

class _ArcadiaCurrencyDialogState extends State<_ArcadiaCurrencyDialog> {
  late final TextEditingController _moneyCtrl;
  late final TextEditingController _unitCtrl;

  @override
  void initState() {
    super.initState();
    _moneyCtrl = TextEditingController(text: '${widget.initialMoney}');
    _unitCtrl = TextEditingController(text: widget.initialUnit);
  }

  @override
  void dispose() {
    _moneyCtrl.dispose();
    _unitCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('调整货币与单位', style: TextStyle(fontSize: 15)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _moneyCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '${widget.characterName} 持有金额',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _unitCtrl,
            decoration: const InputDecoration(
              labelText: '本世界货币单位（如 加隆/金币/信用点）',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final nextMoney = math.max(
              0,
              int.tryParse(_moneyCtrl.text.trim()) ?? widget.initialMoney,
            );
            final nextUnit = _unitCtrl.text.trim().isEmpty
                ? widget.initialUnit
                : _unitCtrl.text.trim();
            Navigator.of(context).pop((nextMoney, nextUnit));
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ArcadiaAddCharacterDialog extends StatefulWidget {
  const _ArcadiaAddCharacterDialog({required this.defaultLocation});

  final String defaultLocation;

  @override
  State<_ArcadiaAddCharacterDialog> createState() =>
      _ArcadiaAddCharacterDialogState();
}

class _ArcadiaAddCharacterDialogState
    extends State<_ArcadiaAddCharacterDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _relCtrl = TextEditingController();
  final TextEditingController _bioCtrl = TextEditingController();
  String _role = 'major';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _titleCtrl.dispose();
    _relCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('登记新人物', style: TextStyle(fontSize: 15)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(labelText: '姓名 *', isDense: true),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _role,
              isExpanded: true,
              isDense: true,
              decoration: const InputDecoration(labelText: '角色定位（主角/配角）'),
              items: const [
                DropdownMenuItem(
                  value: 'protagonist',
                  child: Text(
                    '主角（设为唯一主角）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'favorite',
                  child: Text(
                    '收藏角色（核心配角）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'major',
                  child: Text(
                    '重要角色（主要配角）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'minor',
                  child: Text(
                    '次要角色（普通配角）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _role = v);
              },
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(labelText: '头衔/身份', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _relCtrl,
              decoration: const InputDecoration(labelText: '与主角关系', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _bioCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: '简介', isDense: true),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final n = _nameCtrl.text.trim();
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaRoleCharacter(
                id: 'char_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                role: _role,
                title: _titleCtrl.text.trim(),
                relation: _relCtrl.text.trim(),
                location: widget.defaultLocation,
                bio: _bioCtrl.text.trim(),
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ArcadiaAddQuestDialog extends StatefulWidget {
  const _ArcadiaAddQuestDialog({this.characters = const <ArcadiaRoleCharacter>[]});

  final List<ArcadiaRoleCharacter> characters;

  @override
  State<_ArcadiaAddQuestDialog> createState() => _ArcadiaAddQuestDialogState();
}

class _ArcadiaAddQuestDialogState extends State<_ArcadiaAddQuestDialog> {
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _rewardCtrl = TextEditingController(text: '80');
  String _rank = 'C';
  String _targetCharId = '';
  List<ArcadiaQuestRewardEffect> _rewardEffects = <ArcadiaQuestRewardEffect>[];

  @override
  void initState() {
    super.initState();
    if (widget.characters.isNotEmpty) {
      _targetCharId = widget.characters.first.id;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _rewardCtrl.dispose();
    super.dispose();
  }

  Future<void> _addEffect() async {
    final added = await showDialog<ArcadiaQuestRewardEffect>(
      context: context,
      builder: (_) => const ArcadiaRewardEffectEditorDialog(),
    );
    if (added != null && mounted) {
      setState(() => _rewardEffects = [..._rewardEffects, added]);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建委托任务', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _titleCtrl,
                decoration:
                    const InputDecoration(labelText: '任务标题 *', isDense: true),
              ),
              const SizedBox(height: 8),
              if (widget.characters.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  initialValue: _targetCharId,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: '绑定目标人物（完成后修改其属性）',
                    isDense: true,
                  ),
                  items: widget.characters
                      .map((c) => DropdownMenuItem(
                            value: c.id,
                            child: Text(c.name, overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _targetCharId = v);
                  },
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _rank,
                      isDense: true,
                      decoration: const InputDecoration(labelText: '评级'),
                      items: kArcadiaQuestRanks
                          .map(
                            (r) => DropdownMenuItem(value: r, child: Text('$r 级')),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _rank = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _rewardCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '狄隆奖励 (0-500)',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _descCtrl,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '任务目标描述', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('完成属性奖励 (${_rewardEffects.length})',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact),
                    onPressed: _addEffect,
                    icon: const Icon(Icons.add_rounded, size: 15),
                    label:
                        const Text('添加属性变化', style: TextStyle(fontSize: 11.2)),
                  ),
                ],
              ),
              if (_rewardEffects.isNotEmpty)
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: _rewardEffects
                      .map(
                        (ef) => InputChip(
                          label: Text(ef.displayLabel,
                              style: const TextStyle(fontSize: 11)),
                          onDeleted: () => setState(() => _rewardEffects =
                              _rewardEffects
                                  .where((x) => x.id != ef.id)
                                  .toList()),
                        ),
                      )
                      .toList(),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final t = _titleCtrl.text.trim();
            if (t.isEmpty) return;
            final targetChar = widget.characters
                .where((c) => c.id == _targetCharId)
                .cast<ArcadiaRoleCharacter?>()
                .firstOrNull;
            Navigator.of(context).pop(
              ArcadiaQuestRecord(
                id: 'q_${DateTime.now().millisecondsSinceEpoch}',
                title: t,
                rank: _rank,
                rewardDilong:
                    (int.tryParse(_rewardCtrl.text.trim()) ?? 50).clamp(0, 500),
                description: _descCtrl.text.trim(),
                targetCharacterId: targetChar?.id ?? '',
                targetCharacterName: targetChar?.name ?? '',
                rewardEffects: _rewardEffects,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ArcadiaWorkshopDetailDialog extends StatefulWidget {
  const _ArcadiaWorkshopDetailDialog({
    required this.initialItem,
    required this.source,
    required this.roseColor,
    required this.goldColor,
    required this.offlinePreview,
    required this.onItemRefreshed,
    required this.onCollect,
    required this.onRedeem,
    required this.onVote,
    required this.onCopied,
  });

  final ArcadiaWorkshopItem initialItem;
  final String source;
  final Color roseColor;
  final Color goldColor;
  final bool offlinePreview;
  final ValueChanged<ArcadiaWorkshopItem> onItemRefreshed;
  final Future<ArcadiaWorkshopItem?> Function(ArcadiaWorkshopItem) onCollect;
  final Future<void> Function(ArcadiaWorkshopItem) onRedeem;
  final Future<ArcadiaWorkshopItem?> Function(ArcadiaWorkshopItem, String) onVote;
  final VoidCallback onCopied;

  @override
  State<_ArcadiaWorkshopDetailDialog> createState() =>
      _ArcadiaWorkshopDetailDialogState();
}

class _ArcadiaWorkshopDetailDialogState
    extends State<_ArcadiaWorkshopDetailDialog> {
  late ArcadiaWorkshopItem _item = widget.initialItem;
  bool _loadingRemote = false;
  bool _busyAction = false;
  bool _showRawContent = false;

  @override
  void initState() {
    super.initState();
    if (!widget.offlinePreview) {
      unawaited(_fetchDetail());
    }
  }

  Future<void> _fetchDetail() async {
    setState(() => _loadingRemote = true);
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/arcadia/workshop/${Uri.encodeComponent(_item.id)}'
        '?source=${Uri.encodeQueryComponent(widget.source)}'
        '&scope=${Uri.encodeQueryComponent(_item.scope)}',
      );
      if (!mounted) return;
      if (res['item'] is Map) {
        final fetched = ArcadiaWorkshopItem.fromJson(
          Map<String, dynamic>.from(res['item'] as Map),
        );
        final merged = _item.owned && !fetched.owned
            ? fetched.copyWith(owned: true)
            : fetched;
        setState(() => _item = merged);
        widget.onItemRefreshed(merged);
      }
    } catch (_) {
      // 上游无独立详情端点或临时超时时静默保留列表已有完整数据，绝不打断阅读
    } finally {
      if (mounted) {
        setState(() => _loadingRemote = false);
      }
    }
  }

  Widget _buildSectionBlock({
    required String title,
    required Widget child,
    required Color panelBg,
    required Color borderCol,
    required Color accentColor,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: panelBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: accentColor,
            ),
          ),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final sz = MediaQuery.sizeOf(context);
    final dialogW = math.min(540.0, math.max(260.0, sz.width - 48.0));
    final maxBodyH = math.min(520.0, math.max(240.0, sz.height * 0.62));
    final qColor = arcadiaQualityColor(_item.quality);
    final panelBg = tokens.isDark
        ? Colors.white.withValues(alpha: 0.04)
        : Colors.black.withValues(alpha: 0.03);
    final borderCol = tokens.isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.08);

    final desc = _item.detailDescription;
    final effects = _item.effectLines;
    final mechanism = _item.mechanismUsage;
    final origin = _item.originText;
    final scenarios = _item.roleplayScenarios;
    final rawText = _item.displayRawContent;
    final needCollectFirst = _item.scope == 'workshop' &&
        _item.pointPrice > 0 &&
        !_item.owned &&
        !_item.isMine;

    return AlertDialog(
      key: const Key('arcadia_workshop_detail_dialog'),
      backgroundColor: tokens.isDark ? const Color(0xFF151824) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: qColor.withValues(alpha: 0.45)),
      ),
      titlePadding: const EdgeInsets.fromLTRB(16, 14, 10, 6),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: qColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: qColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  _item.quality,
                  style: TextStyle(
                    fontSize: 10.8,
                    fontWeight: FontWeight.w700,
                    color: qColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _item.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: qColor,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭详情',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          if (_loadingRemote)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(
                minHeight: 2,
                color: widget.roseColor,
                backgroundColor: borderCol,
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: dialogW,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxBodyH),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 元数据胶囊区
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _metaPill(
                      '${_item.productCategory} / ${_item.itemType}',
                      tokens.secondaryText,
                      panelBg,
                      borderCol,
                    ),
                    _metaPill(
                      '作者：${_item.authorName.isEmpty ? '阿卡狄亚工坊' : _item.authorName}',
                      widget.goldColor,
                      panelBg,
                      borderCol,
                    ),
                    _metaPill(
                      '兑换 ${_item.redeemPrice} 狄隆',
                      widget.goldColor,
                      panelBg,
                      borderCol,
                    ),
                    _metaPill(
                      _item.pointPrice > 0
                          ? '收录 ${_item.pointPrice} 积分'
                          : '免费收录',
                      widget.roseColor,
                      panelBg,
                      borderCol,
                    ),
                    if (_item.worldName.isNotEmpty)
                      _metaPill(
                        '来源：${_item.worldName}',
                        tokens.secondaryText,
                        panelBg,
                        borderCol,
                      ),
                    if (_item.owned)
                      _metaPill(
                        _item.isLocalCached
                            ? '✓ 已保存本地市场（离线可用）'
                            : '✓ 已收录兑换权',
                        const Color(0xFF34D399),
                        const Color(0xFF34D399).withValues(alpha: 0.12),
                        const Color(0xFF34D399).withValues(alpha: 0.4),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                // 互动统计条
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(
                      '👍 ${_item.likesCount}   👎 ${_item.dislikesCount}',
                      style: TextStyle(fontSize: 11.2, color: tokens.secondaryText),
                    ),
                    if (_item.collectionsCount > 0 || _item.downloadsCount > 0)
                      Text(
                        '收录 ${_item.collectionsCount} · 下载 ${_item.downloadsCount}',
                        style: TextStyle(fontSize: 11.2, color: tokens.secondaryText),
                      ),
                  ],
                ),
                if (_item.tags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: _item.tags
                        .map(
                          (t) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: widget.roseColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '#$t',
                              style: TextStyle(
                                fontSize: 10.6,
                                color: widget.roseColor,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ],
                const SizedBox(height: 10),
                if (desc.isNotEmpty)
                  _buildSectionBlock(
                    title: '道具简介与设定',
                    panelBg: panelBg,
                    borderCol: borderCol,
                    accentColor: widget.roseColor,
                    child: SelectableText(
                      desc,
                      style: TextStyle(
                        fontSize: 12.2,
                        height: 1.5,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                if (effects.isNotEmpty)
                  _buildSectionBlock(
                    title: '核心效果 (${effects.length})',
                    panelBg: panelBg,
                    borderCol: borderCol,
                    accentColor: qColor,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: effects
                          .map(
                            (e) => Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '• ',
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w700,
                                      color: qColor,
                                    ),
                                  ),
                                  Expanded(
                                    child: SelectableText(
                                      e,
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 1.45,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                if (mechanism.isNotEmpty)
                  _buildSectionBlock(
                    title: '机制与使用说明',
                    panelBg: panelBg,
                    borderCol: borderCol,
                    accentColor: widget.roseColor,
                    child: SelectableText(
                      mechanism,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.48,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                if (origin.isNotEmpty)
                  _buildSectionBlock(
                    title: '来历与背景',
                    panelBg: panelBg,
                    borderCol: borderCol,
                    accentColor: widget.goldColor,
                    child: SelectableText(
                      origin,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.48,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                if (scenarios.isNotEmpty)
                  _buildSectionBlock(
                    title: '剧情演绎参考',
                    panelBg: panelBg,
                    borderCol: borderCol,
                    accentColor: widget.roseColor,
                    child: SelectableText(
                      scenarios,
                      style: TextStyle(
                        fontSize: 11.8,
                        height: 1.45,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                if (rawText.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: panelBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: borderCol),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () => setState(
                                    () => _showRawContent = !_showRawContent),
                                child: Row(
                                  children: [
                                    Icon(
                                      _showRawContent
                                          ? Icons.expand_less_rounded
                                          : Icons.expand_more_rounded,
                                      size: 17,
                                      color: tokens.secondaryText,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      _showRawContent ? '收起完整设定原文' : '展开完整设定原文',
                                      style: TextStyle(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                              ),
                              onPressed: () {
                                unawaited(
                                  Clipboard.setData(ClipboardData(text: rawText)),
                                );
                                widget.onCopied();
                              },
                              icon: const Icon(Icons.copy_rounded, size: 13),
                              label: const Text('复制原文', style: TextStyle(fontSize: 11)),
                            ),
                          ],
                        ),
                        if (_showRawContent) ...[
                          const SizedBox(height: 6),
                          SelectableText(
                            rawText,
                            style: TextStyle(
                              fontSize: 11.4,
                              height: 1.45,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      actions: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!_item.isLocalCached) ...[
              TextButton(
                onPressed: _busyAction
                    ? null
                    : () async {
                        setState(() => _busyAction = true);
                        final updated = await widget.onVote(_item, 'like');
                        if (mounted) {
                          setState(() {
                            if (updated != null) _item = updated;
                            _busyAction = false;
                          });
                        }
                      },
                child: Text(
                  '👍 ${_item.likesCount}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _item.myVote == 'like'
                        ? widget.roseColor
                        : tokens.secondaryText,
                  ),
                ),
              ),
              TextButton(
                onPressed: _busyAction
                    ? null
                    : () async {
                        setState(() => _busyAction = true);
                        final updated = await widget.onVote(_item, 'dislike');
                        if (mounted) {
                          setState(() {
                            if (updated != null) _item = updated;
                            _busyAction = false;
                          });
                        }
                      },
                child: Text(
                  '👎 ${_item.dislikesCount}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _item.myVote == 'dislike'
                        ? const Color(0xFFF87171)
                        : tokens.secondaryText,
                  ),
                ),
              ),
            ],
            if (!_item.owned)
              OutlinedButton(
                onPressed: _busyAction
                    ? null
                    : () async {
                        setState(() => _busyAction = true);
                        final updated = await widget.onCollect(_item);
                        if (mounted) {
                          setState(() {
                            if (updated != null) _item = updated;
                            _busyAction = false;
                          });
                        }
                      },
                child: Text(
                  _item.pointPrice > 0 ? '收录 (${_item.pointPrice})' : '免费收录',
                  style: const TextStyle(fontSize: 11.8),
                ),
              ),
            FilledButton.tonal(
              onPressed: _busyAction
                  ? null
                  : () async {
                      setState(() => _busyAction = true);
                      if (needCollectFirst) {
                        final updated = await widget.onCollect(_item);
                        if (mounted) {
                          setState(() {
                            if (updated != null) _item = updated;
                            _busyAction = false;
                          });
                        }
                      } else {
                        await widget.onRedeem(_item);
                        if (mounted) setState(() => _busyAction = false);
                      }
                    },
              child: Text(
                needCollectFirst ? '先收录授权' : '兑换进背包',
                style: const TextStyle(fontSize: 11.8),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _metaPill(String text, Color fg, Color bg, Color border) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}
