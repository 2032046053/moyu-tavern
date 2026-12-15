import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform, visibleForTesting;
import 'package:flutter/material.dart';

import '../platform/desktop_window_helper.dart';
import '../platform/web_env_helper.dart';
import '../theme/tavern_theme.dart';
import 'tavern_responsive.dart';

/// 测试期间强制指定主要输入方式。
///
/// 为 true 时模拟触控设备，为 false 时模拟键鼠设备。
/// 为 null 时恢复真实运行环境的自动判断。
///
/// 测试结束后应恢复为 null，避免影响其他测试。
@visibleForTesting
bool? debugForceTouchPrimary;

/// 测试期间强制指定目标平台。
///
/// 用于独立验证不同平台的触控尺寸、平台样式及交互分支。
/// 为 null 时使用真实运行环境的默认目标平台。
///
/// 测试结束后应恢复为 null，避免影响其他测试。
@visibleForTesting
TargetPlatform? debugForceTargetPlatform;

/// 墨屿酒馆统一自适应布局指标。
///
/// 统一管理视口尺寸、软键盘遮挡、安全区域、主要输入方式、
/// 平板与桌面布局断点，以及弹窗、聊天气泡和书架卡片的尺寸计算。
///
/// 所有尺寸均使用逻辑像素。
///
/// 布局模式由当前视口尺寸决定，交互模式由主要输入方式决定，
/// 避免将宽屏触控平板误判为传统键鼠桌面设备。
@immutable
class TavernAdaptiveMetrics {
  const TavernAdaptiveMetrics({
    required this.viewportSize,
    required this.viewInsets,
    required this.viewPadding,
    required this.isTouchPrimary,
    required this.platform,
  });

  /// 从当前组件上下文读取最新的自适应布局指标。
  ///
  /// 分别订阅所需的媒体查询属性，使窗口尺寸、软键盘和安全区域
  /// 发生变化时能够及时更新布局。
  factory TavernAdaptiveMetrics.of(BuildContext context) {
    final platform = debugForceTargetPlatform ?? defaultTargetPlatform;

    final isTouchPrimary = debugForceTouchPrimary ??
        (kIsWeb
            ? isTabletUserAgent ||
                isMobileUserAgent ||
                isConstrainedInAppWebView
            : platform == TargetPlatform.iOS ||
                platform == TargetPlatform.android);

    return TavernAdaptiveMetrics(
      viewportSize: MediaQuery.sizeOf(context),
      viewInsets: MediaQuery.viewInsetsOf(context),
      viewPadding: MediaQuery.viewPaddingOf(context),
      isTouchPrimary: isTouchPrimary,
      platform: platform,
    );
  }

  /// 当前应用视口尺寸，支持窗口缩放、横竖屏切换与分屏模式。
  final Size viewportSize;

  /// 当前被系统界面完全遮挡的区域，例如软键盘。
  final EdgeInsets viewInsets;

  /// 当前设备的系统安全区域，不随软键盘弹出而消失。
  final EdgeInsets viewPadding;

  /// 当前设备是否以触控作为主要输入方式。
  final bool isTouchPrimary;

  /// 当前目标平台，允许测试期间覆写。
  final TargetPlatform platform;

  /// 底部系统遮挡高度，通常为软键盘高度。
  double get bottomInset => viewInsets.bottom;

  /// 扣除上下系统遮挡后的可用视口高度。
  ///
  /// 此处不重复扣除安全区域，具体安全区域由页面布局负责处理。
  double get availableHeight =>
      math.max(0.0, viewportSize.height - viewInsets.vertical);

  /// 是否存在明显的软键盘遮挡。
  ///
  /// 使用阈值过滤较小的系统底部遮挡及瞬时尺寸变化。
  bool get isKeyboardVisible => viewInsets.bottom > 80.0;

  /// 当前视口是否达到平板布局断点。
  bool get isTabletOrLarger =>
      viewportSize.width >= kTabletTavernBreakpoint;

  /// 当前是否适合使用竖屏平板或中等宽度分屏布局。
  ///
  /// 原生桌面窗口使用独立的窗口布局策略。
  bool get isTabletPortraitOrSplit =>
      !isWindowsDesktopApp &&
      viewportSize.width >= kTabletTavernBreakpoint &&
      viewportSize.width < kDesktopTavernBreakpoint;

  /// 当前是否适合使用桌面或横屏平板布局。
  ///
  /// 原生桌面窗口允许在更窄的窗口宽度下进入多栏布局。
  bool get isDesktopOrLandscapeTablet =>
      viewportSize.width >=
      (isWindowsDesktopApp ? 760.0 : kDesktopTavernBreakpoint);

  /// 当前是否为达到平板布局断点的触控设备。
  bool get isTouchTablet => isTouchPrimary && isTabletOrLarger;

  /// 当前是否为适合宽屏布局的触控设备。
  bool get isTouchTabletLandscape =>
      isTouchPrimary && isDesktopOrLandscapeTablet;

  /// 当前是否为可用高度不足的宽屏布局。
  ///
  /// 覆盖横屏小窗口、上下分屏、软键盘弹出等高度受限场景。
  bool get isShortLandscape =>
      isDesktopOrLandscapeTablet && availableHeight < 560.0;

  /// 是否应收起次要工具栏、辅助信息和非必要装饰区域。
  bool get shouldCollapseSecondaryChrome =>
      isKeyboardVisible || isShortLandscape;

  /// 当前交互环境建议的最小触控热区。
  ///
  /// 安卓触控设备采用 48 像素，其他触控设备采用 44 像素，
  /// 键鼠设备采用相对紧凑的 32 像素。
  double get minTouchTarget =>
      isTouchPrimary ? (platform == TargetPlatform.android ? 48.0 : 44.0) : 32.0;

  /// 顶部工具栏按钮的建议视觉尺寸。
  ///
  /// 视觉尺寸与实际触控热区分离，避免工具栏过度膨胀。
  double get headerButtonExtent => isTouchTablet ? 36.0 : 30.0;

  /// 输入区操作按钮的建议视觉尺寸。
  double get inputActionExtent =>
      isTouchTablet ? 44.0 : (isTouchPrimary ? 40.0 : 42.0);

  /// 当前是否为苹果平台。
  bool get isApplePlatform =>
      platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;

  /// 计算弹窗内容区域的安全最大尺寸。
  ///
  /// [horizontalMargin] 和 [verticalMargin] 分别表示水平方向、
  /// 垂直方向两侧合计需要预留的空间，而不是单侧边距。
  ///
  /// 正常情况下优先满足期望尺寸，并为弹窗保留可用空间。
  /// 空间不足时尝试维持 240 像素宽、200 像素高的可用尺寸。
  ///
  /// 当视口本身不足以容纳保底尺寸时，视口安全上限拥有更高优先级，
  /// 避免最小尺寸反向撑破极小窗口或软键盘上方的剩余区域。
  ///
  /// 系统遮挡只参与可用尺寸计算，不额外生成系统遮挡内边距。
  /// 弹窗组件自身会处理系统遮挡对应的动画内边距。
  BoxConstraints modalConstraints({
    required double preferredMaxWidth,
    double preferredMaxHeight = 850.0,
    double horizontalMargin = 32.0,
    double verticalMargin = 32.0,
  }) {
    final availableWidth = math.max(
      0.0,
      viewportSize.width - viewInsets.horizontal,
    );

    final maxWidth = _modalAxisExtent(
      availableExtent: availableWidth,
      preferredExtent: preferredMaxWidth,
      preferredMargin: horizontalMargin,
      minimumExtent: 240.0,
    );

    final maxHeight = _modalAxisExtent(
      availableExtent: availableHeight,
      preferredExtent: preferredMaxHeight,
      preferredMargin: verticalMargin,
      minimumExtent: 200.0,
    );

    return BoxConstraints(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  }

  /// 计算单个方向上的弹窗安全尺寸。
  ///
  /// 始终优先保证尺寸非负，并至少尝试为两侧各预留 8 像素。
  /// 使用逐级取小、取大的方式处理极小视口，避免上下界倒置。
  static double _modalAxisExtent({
    required double availableExtent,
    required double preferredExtent,
    required double preferredMargin,
    required double minimumExtent,
  }) {
    const minimumTotalMargin = 16.0;

    final safeAvailableExtent =
        availableExtent.isNaN ? 0.0 : math.max(0.0, availableExtent);

    final safePreferredExtent =
        preferredExtent.isNaN ? minimumExtent : math.max(0.0, preferredExtent);

    final safeMargin = preferredMargin.isNaN
        ? minimumTotalMargin
        : math.max(minimumTotalMargin, preferredMargin);

    // 极小窗口下允许尺寸低于常规保底值，但不允许超出可用视口。
    final hardLimit = math.max(
      0.0,
      safeAvailableExtent - minimumTotalMargin,
    );

    // 正常情况下按照调用方提供的预留边距计算可用尺寸。
    final usableExtent = math.max(
      0.0,
      safeAvailableExtent - safeMargin,
    );

    // 保底尺寸仅在视口和调用方期望尺寸允许的范围内生效。
    final effectiveMinimum = math.min(
      minimumExtent,
      math.min(hardLimit, safePreferredExtent),
    );

    final desiredExtent = math.min(
      safePreferredExtent,
      usableExtent,
    );

    return math.min(
      hardLimit,
      math.max(effectiveMinimum, desiredExtent),
    );
  }

  /// 根据当前视口与软键盘状态计算弹窗外围留白。
  ///
  /// 返回值不包含系统遮挡区域，避免与弹窗内部的自动动画边距重复。
  ///
  /// 软键盘弹出及高度受限时优先释放垂直空间；
  /// 手机、竖屏平板和分屏窗口使用较紧凑的边距；
  /// 宽屏桌面则保留更充足的外围留白。
  EdgeInsets modalInsetPadding() {
    final double horizontal;
    final double vertical;

    if (isKeyboardVisible || isShortLandscape) {
      horizontal = isTabletOrLarger ? 14.0 : 10.0;
      vertical = 10.0;
    } else if (!isTabletOrLarger) {
      horizontal = 12.0;
      vertical = 14.0;
    } else if (isTabletPortraitOrSplit) {
      horizontal = 16.0;
      vertical = 18.0;
    } else if (isTouchTabletLandscape) {
      horizontal = 18.0;
      vertical = 18.0;
    } else if (viewportSize.width < kCompactDesktopBreakpoint) {
      horizontal = 20.0;
      vertical = 20.0;
    } else {
      horizontal = 24.0;
      vertical = 24.0;
    }

    // 极小窗口中进一步压缩外围留白，避免边距占满全部可用空间。
    final availableWidth = math.max(
      0.0,
      viewportSize.width - viewInsets.horizontal,
    );

    return EdgeInsets.symmetric(
      horizontal: math.min(horizontal, availableWidth / 4.0),
      vertical: math.min(vertical, availableHeight / 4.0),
    );
  }

  /// 根据当前聊天列的实际宽度计算聊天气泡最大宽度。
  ///
  /// [columnWidth] 应由聊天列自身的布局约束提供，而不是整个屏幕宽度。
  /// 这样在侧栏展开、平板分屏及桌面多栏布局中仍能保持正确比例。
  ///
  /// 普通聊天列采用约 80% 的宽度比例，最大不超过 660 像素。
  /// 紧凑聊天列采用约 84% 的宽度比例，最大不超过 560 像素。
  ///
  /// 始终为头像及其间距预留空间，极窄列允许气泡宽度收缩至零。
  static double chatBubbleMaxWidth(
    double columnWidth, {
    bool compact = false,
  }) {
    const avatarExtent = 48.0;
    const avatarSpacing = 12.0;
    const reservedExtent = avatarExtent + avatarSpacing;

    final maximumExtent = compact ? 560.0 : 660.0;
    final widthFactor = compact ? 0.84 : 0.80;

    if (columnWidth.isNaN || columnWidth <= 0.0) {
      return 0.0;
    }

    if (columnWidth.isInfinite) {
      return maximumExtent;
    }

    final availableExtent = math.max(
      0.0,
      columnWidth - reservedExtent,
    );

    final proportionalExtent = columnWidth * widthFactor;

    return math.min(
      maximumExtent,
      math.min(availableExtent, proportionalExtent),
    );
  }

  /// 根据书架网格的实际可用宽度计算列数。
  ///
  /// 默认目标卡片宽度为 280 像素，最少两列，最多三列。
  /// 默认配置下，600 至 839 像素使用两列，
  /// 达到 840 像素后自动切换为三列。
  ///
  /// 支持调用方为其他卡片网格自定义目标宽度及列数范围。
  /// 对无效列数范围进行修正，确保始终至少返回一列。
  static int shelfGridColumns(
    double availableWidth, {
    double targetCardWidth = 280.0,
    int minColumns = 2,
    int maxColumns = 3,
  }) {
    final safeMinColumns = math.max(1, minColumns);
    final safeMaxColumns = math.max(safeMinColumns, maxColumns);

    if (availableWidth.isNaN || availableWidth <= 0.0) {
      return safeMinColumns;
    }

    if (availableWidth.isInfinite) {
      return safeMaxColumns;
    }

    final safeTargetCardWidth =
        targetCardWidth.isFinite && targetCardWidth > 0.0
            ? targetCardWidth
            : 280.0;

    final estimatedColumns = availableWidth / safeTargetCardWidth;

    // 在转换为整数之前先处理边界，避免非有限数值参与取整。
    if (estimatedColumns >= safeMaxColumns) {
      return safeMaxColumns;
    }

    if (estimatedColumns <= safeMinColumns) {
      return safeMinColumns;
    }

    return estimatedColumns.floor();
  }

  /// 根据书架单张卡片的实际宽度平滑计算卡片高度。
  ///
  /// 先扣除列间距，再计算单卡宽度，使两列与三列布局在切换时
  /// 都能依据卡片自身尺寸维持合理视觉比例。
  ///
  /// 默认单卡宽度约为 280 像素时，高度约为 268 像素；
  /// 宽度增加时适度提高卡片高度，但不随宽度无限增长。
  ///
  /// 最终高度始终限制在 256 至 312 像素之间。
  static double shelfCardHeight(
    double availableWidth, {
    required int columns,
    double spacing = 16.0,
  }) {
    const minimumHeight = 256.0;
    const maximumHeight = 312.0;
    const referenceCardWidth = 280.0;
    const referenceCardHeight = 268.0;
    const heightGrowthFactor = 0.32;

    if (availableWidth.isNaN || availableWidth <= 0.0) {
      return minimumHeight;
    }

    if (availableWidth.isInfinite) {
      return maximumHeight;
    }

    final safeColumns = math.max(1, columns);
    final safeSpacing = spacing.isFinite ? math.max(0.0, spacing) : 16.0;

    final totalSpacing = (safeColumns - 1) * safeSpacing;

    final cardWidth = math.max(
          0.0,
          availableWidth - totalSpacing,
        ) /
        safeColumns;

    final calculatedHeight = referenceCardHeight +
        (cardWidth - referenceCardWidth) * heightGrowthFactor;

    return calculatedHeight.clamp(minimumHeight, maximumHeight).toDouble();
  }
}

/// 统一触控热区包装组件。
///
/// 在尽量保持子组件原有视觉尺寸的前提下，为小型图标、工具栏按钮、
/// 标签和自定义操作入口提供符合当前输入方式的最小交互区域。
///
/// 外层布局施加的紧约束仍然拥有更高优先级，因此不会强制撑破父布局。
///
/// 当提供 [onTap] 时，由当前组件负责点击识别；
/// 未提供时保留子组件自身的交互与语义能力。
class TavernTouchTarget extends StatelessWidget {
  const TavernTouchTarget({
    super.key,
    required this.child,
    this.onTap,
    this.semanticLabel,
    this.tooltip,
    this.minSize,
    this.behavior = HitTestBehavior.opaque,
  });

  /// 原始视觉组件。
  final Widget child;

  /// 点击回调，为空时不额外创建点击手势识别器。
  final VoidCallback? onTap;

  /// 无障碍语义标签。
  final String? semanticLabel;

  /// 鼠标悬停或长按时显示的提示文字。
  final String? tooltip;

  /// 自定义最小热区尺寸，未指定时使用当前平台建议值。
  final double? minSize;

  /// 点击命中测试行为，默认使透明留白区域同样可以响应点击。
  final HitTestBehavior behavior;

  @override
  Widget build(BuildContext context) {
    final metrics = TavernAdaptiveMetrics.of(context);
    final requestedSize = minSize ?? metrics.minTouchTarget;

    final effectiveSize = requestedSize.isFinite
        ? math.max(0.0, requestedSize)
        : metrics.minTouchTarget;

    final effectiveLabel = semanticLabel?.trim();
    final effectiveTooltip = tooltip?.trim();

    final hasSemanticLabel =
        effectiveLabel != null && effectiveLabel.isNotEmpty;
    final hasTooltip =
        effectiveTooltip != null && effectiveTooltip.isNotEmpty;

    // 仅扩大外层热区，内部视觉组件保持自身自然尺寸并居中显示。
    Widget result = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: effectiveSize,
        minHeight: effectiveSize,
      ),
      child: Center(
        widthFactor: 1.0,
        heightFactor: 1.0,
        child: child,
      ),
    );

    if (onTap != null) {
      // 手势识别器必须位于最小尺寸约束之外，使整个热区均可点击。
      result = GestureDetector(
        behavior: behavior,
        onTap: onTap,
        excludeFromSemantics: true,
        child: result,
      );
    }

    if (hasTooltip) {
      result = Tooltip(
        message: effectiveTooltip,
        // 已有独立语义标签时，避免辅助功能重复朗读提示文字。
        excludeFromSemantics: hasSemanticLabel,
        child: result,
      );
    }

    return Semantics(
      container: hasSemanticLabel || onTap != null,
      label: hasSemanticLabel ? effectiveLabel : null,
      button: onTap != null ? true : null,
      enabled: onTap != null ? true : null,
      onTap: onTap,
      child: result,
    );
  }
}

/// 高定工坊统一自适应弹窗壳层。
///
/// 为上下文编译、故事状态、世界线及群组管理等复杂弹窗提供统一的
/// 尺寸约束、背景颜色、圆角裁剪与软键盘适配能力。
///
/// 弹窗内部内容仍由调用方负责组织，较长内容应自行提供滚动能力。
///
/// 本组件不额外包裹系统遮挡内边距，避免软键盘弹出时重复压缩高度。
class TavernAdaptiveDialogShell extends StatelessWidget {
  const TavernAdaptiveDialogShell({
    super.key,
    required this.child,
    this.preferredMaxWidth = 980.0,
    this.preferredMaxHeight = 820.0,
    this.backgroundColor,
    this.borderRadius = 22.0,
  });

  /// 弹窗主体内容。
  final Widget child;

  /// 空间充足时弹窗内容的期望最大宽度。
  final double preferredMaxWidth;

  /// 空间充足时弹窗内容的期望最大高度。
  final double preferredMaxHeight;

  /// 自定义弹窗背景色，默认使用当前酒馆主题的抬升表面色。
  final Color? backgroundColor;

  /// 弹窗圆角半径。
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final metrics = TavernAdaptiveMetrics.of(context);
    final tokens = context.tavernTokens;
    final insetPadding = metrics.modalInsetPadding();

    final effectiveBorderRadius =
        borderRadius.isFinite ? math.max(0.0, borderRadius) : 22.0;

    // 传入两侧合计边距，使内容尺寸上限与弹窗实际外围留白保持一致。
    // 系统遮挡已经参与可用尺寸计算，不在这里额外添加内边距。
    final constraints = metrics.modalConstraints(
      preferredMaxWidth: preferredMaxWidth,
      preferredMaxHeight: preferredMaxHeight,
      horizontalMargin: insetPadding.horizontal,
      verticalMargin: insetPadding.vertical,
    );

    return Dialog(
      backgroundColor: backgroundColor ?? tokens.surfaceElevated,
      insetPadding: insetPadding,
      // 移除默认最小宽度限制，允许极窄分屏窗口继续安全收缩。
      constraints: const BoxConstraints(minWidth: 0.0),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveBorderRadius),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: constraints,
        child: child,
      ),
    );
  }
}
