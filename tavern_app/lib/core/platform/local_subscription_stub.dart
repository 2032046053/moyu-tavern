import 'package:flutter/foundation.dart';
import 'local_subscription_types.dart';

bool get supportsLocalSubscription => false;

class LocalSubscriptionManager {
  LocalSubscriptionManager._();
  static final LocalSubscriptionManager instance = LocalSubscriptionManager._();

  final ValueNotifier<LocalSubscriptionState> stateNotifier =
      ValueNotifier<LocalSubscriptionState>(
    const LocalSubscriptionState.disconnected(),
  );

  LocalSubscriptionState get state => stateNotifier.value;

  bool get isChatGptBridgeReady => false;

  void cancelPendingConnect() {}

  Future<LocalConnectResult> connectGemini({
    required void Function(String status) onStatus,
  }) async {
    throw const LocalSubscriptionException('当前平台不支持本机 Gemini 订阅通道，请在 Windows 桌面端使用');
  }

  Future<LocalConnectResult> connectChatGpt({
    required void Function(String status) onStatus,
  }) async {
    throw const LocalSubscriptionException('当前平台不支持本机 ChatGPT 订阅通道，请在 Windows 桌面端使用');
  }

  void activateGemini(
    LocalSubscriptionModel model, {
    required List<LocalSubscriptionModel> allModels,
    Map<String, dynamic>? quota,
    String accountSummary = '',
  }) {}

  bool activateChatGpt(
    LocalSubscriptionModel model, {
    required List<LocalSubscriptionModel> allModels,
  }) =>
      false;

  void selectModel(LocalSubscriptionModel model) {}

  Future<void> refreshGeminiQuota() async {}

  Stream<LocalStreamEvent> streamCompletion(
    List<Map<String, String>> messages,
  ) async* {
    throw const LocalSubscriptionException('当前平台不支持本机订阅流式生成');
  }

  void abortActiveStream() {}

  void disconnect() {
    stateNotifier.value = const LocalSubscriptionState.disconnected();
  }
}

LocalSubscriptionManager get localSubscriptionManager =>
    LocalSubscriptionManager.instance;
