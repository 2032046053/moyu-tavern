import 'package:flutter/widgets.dart';

bool get supportsPlan => false;
String resolvePlanWorkerExecutablePath(String appDirPath, {required bool isGemini}) => '';
Future<void> openPlanWindow({bool gemini = false}) async {}
bool startPlanWindow(List<String> args, Widget app) => false;
