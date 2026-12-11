Future<String> resolveWindowsCachedMediaPath(String resolvedUrl) async =>
    resolvedUrl;

Future<({int fileCount, int totalBytes})> getWindowsMediaCacheStats() async =>
    (fileCount: 0, totalBytes: 0);

Future<void> clearWindowsMediaCache() async {}
