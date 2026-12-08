import 'package:flutter/material.dart';
import '../../../core/portrait_cache.dart';
import '../../../core/theme/tavern_theme.dart';

class MediaCacheTile extends StatefulWidget {
  const MediaCacheTile({
    super.key,
    this.compact = false,
  });

  final bool compact;

  @override
  State<MediaCacheTile> createState() => _MediaCacheTileState();
}

class _MediaCacheTileState extends State<MediaCacheTile> {
  int? _bytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final bytes = await PortraitCache.size();
      if (mounted) setState(() => _bytes = bytes);
    } catch (_) {
      // 页面仍可使用，清理失败时再显示具体操作结果。
    }
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    try {
      await PortraitCache.clear();
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('媒体缓存已清理，下次查看时会重新下载')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂时无法清理媒体缓存，请稍后重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return ListTile(
      contentPadding: widget.compact ? EdgeInsets.zero : null,
      dense: widget.compact,
      leading: Icon(
        Icons.storage_rounded,
        color: widget.compact ? tokens.accent : tokens.primaryText,
      ),
      title: Text(
        '媒体缓存',
        style: TextStyle(
          fontSize: widget.compact ? 14 : null,
          fontWeight: widget.compact ? FontWeight.w600 : null,
          color: tokens.primaryText,
        ),
      ),
      subtitle: Text(
        '${_bytes == null ? '图片、视频与 Live2D' : '${(_bytes! / 1048576).toStringAsFixed(1)} MiB'} · 上限 512 MiB',
        style: TextStyle(
          fontSize: widget.compact ? 12 : null,
          color: tokens.secondaryText,
        ),
      ),
      trailing: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: tokens.accent,
          visualDensity: VisualDensity.compact,
        ),
        onPressed: _clearing ? null : _clear,
        child: Text(_clearing ? '清理中…' : '清理'),
      ),
    );
  }
}
