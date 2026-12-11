import 'package:web/web.dart' as web;

Future<bool> openExternalDownloadUrl(String url) async {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  try {
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
    anchor.href = clean;
    anchor.target = '_blank';
    anchor.rel = 'noopener noreferrer';
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    return true;
  } catch (_) {
    try {
      web.window.open(clean, '_blank');
      return true;
    } catch (_) {
      return false;
    }
  }
}
