import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';

final companionPreferencesProvider =
    AsyncNotifierProvider<CompanionPreferences, UiPreferences>(
  CompanionPreferences.new,
);

/// 伴侣好友共用一套本机外观，按登录账号保存。
class CompanionPreferences extends AsyncNotifier<UiPreferences> {
  static final defaults = UiPreferences(
    bubbleStyle: ChatBubbleCustomization.fromPreset(
      ChatBubbleStylePreset.creamCompanion,
    ),
    chatStageOpacity: 0,
  );

  late String _key;

  @override
  Future<UiPreferences> build() async {
    final uid = ref.watch(authControllerProvider.select((s) => s.user?.id));
    final key = 'moyu_companion_style_v1_${uid ?? 'guest'}';
    _key = key;
    try {
      final storage = await SharedPreferences.getInstance();
      final raw = storage.getString(key);
      if (raw == null) return defaults;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return defaults.copyWith(
        bubbleStyle: data['bubble'] is Map
            ? ChatBubbleCustomization.fromJson(data['bubble'])
            : defaults.bubbleStyle,
        backdropDim: (data['dim'] as num?)?.toDouble().clamp(0.0, 0.85),
        cinematicRevealGeneration: data['reveal'] as bool?,
      );
    } on Exception {
      return defaults;
    } on TypeError {
      return defaults;
    }
  }

  Future<void> applyPreset(ChatBubbleStylePreset preset) {
    final prefs = state.requireValue;
    final previous = prefs.bubbleStyle;
    return save(prefs.copyWith(
      bubbleStyle: ChatBubbleCustomization(
        presetId: preset.id,
        aiBubble: preset.aiBubble.copyWith(
          textColorValue: previous.aiBubble.textColorValue,
        ),
        userBubble: preset.userBubble.copyWith(
          textColorValue: previous.userBubble.textColorValue,
        ),
      ),
      backdropDim: preset.recommendedBackdropDim,
    ));
  }

  Future<void> save(UiPreferences next) async {
    final key = _key;
    state = AsyncData(next);
    final storage = await SharedPreferences.getInstance();
    await storage.setString(
        key,
        jsonEncode({
          'bubble': next.bubbleStyle.toJson(),
          'dim': next.backdropDim,
          'reveal': next.cinematicRevealGeneration,
        }));
  }
}
