const int _maxUrlLength = 2048;

/// A usable API base: an absolute http(s) URL with a host, no credentials, no query, no fragment. Returns null for anything else (and never
/// echoes the input). Whether `http` is acceptable is the CONFIG's decision (loopback in debug only), not this function's.
Uri? parseBase(String raw) {
  if (raw.isEmpty || raw.length > _maxUrlLength || raw != raw.trim()) {
    return null;
  }
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      !uri.isAbsolute ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  return uri;
}
