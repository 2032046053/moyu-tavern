/// 墨屿酒馆 Android 原生动态立绘（循环 MP4 / 透明 Live2D 舞台）PlatformView 常量定义
class TavernPortraitHostChannels {
  static const String videoViewType = 'icu.moyubooks.tavern/portrait_video';
  static const String live2dViewType = 'icu.moyubooks.tavern/portrait_live2d';

  static String videoControlChannel(int viewId) =>
      'icu.moyubooks.tavern/portrait_video_$viewId';

  static String live2dControlChannel(int viewId) =>
      'icu.moyubooks.tavern/portrait_live2d_$viewId';
}
