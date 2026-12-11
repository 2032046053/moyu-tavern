import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:media_kit/media_kit.dart';

bool _initialized = false;

void ensureDesktopMediaInitialized() {
  if (_initialized || kIsWeb) return;
  if (defaultTargetPlatform != TargetPlatform.windows) return;
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  _initialized = true;
  MediaKit.ensureInitialized();
}
