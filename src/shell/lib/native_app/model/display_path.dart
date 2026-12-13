/// [path] as a native tile names it: the home directory ([home]) spelled
/// `~`, so `~/Documents` rather than `/home/user/Documents`; any other path
/// as it is.
String homeRelativePath(String path, {String? home}) {
  if (home == null || home.isEmpty || home == '/') {
    return path;
  }
  if (path == home) {
    return '~';
  }
  if (path.startsWith('$home/')) {
    return '~${path.substring(home.length)}';
  }
  return path;
}
