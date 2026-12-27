final _tracking = RegExp(r'^utm_|^(fbclid|gclid)$');

/// Equal for two addresses of the same article, so a story posted on both
/// sites can be recognised. Null for a post that links nowhere.
String? articleKey(String? url) {
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return null;
  final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
  final path = uri.path.endsWith('/')
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  final query = [
    for (final part in uri.query.split('&'))
      if (part.isNotEmpty && !_tracking.hasMatch(part.split('=').first)) part,
  ]..sort();
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '$host$port$path${query.isEmpty ? '' : '?${query.join('&')}'}';
}
