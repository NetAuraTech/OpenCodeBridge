/// The host-path join of the app-owned files (issues #545/#546, spec #536):
/// one separator decision — the home's own shape — shared by the tunnel
/// domain and the AFK store, so the app-owned state files keep the same
/// relative shape on both hosts (a Windows profile joins with `\`, a POSIX
/// home with `/`).
library;

/// Joins [home] with the `/`-relative [relative] using the home's own
/// separator: a Windows-shaped home (`C:\Users\…`) joins with `\`, a POSIX
/// home with `/`. A pure string fact, so the domains need no `Platform`
/// check of their own.
String joinUnderHome(String home, String relative) {
  final separator = home.contains(r'\') ? r'\' : '/';
  return '$home$separator${relative.split('/').join(separator)}';
}

/// The last segment of a HOST path in either shape: split on `/` and `\`
/// alike, so a Windows host path (`C:\Users\…\checkout\.env`) yields the
/// file name and a POSIX path yields the same as a `/`-only split. The
/// container side of every path is a Linux path and never changes — only
/// the host-side basename is read here.
String hostPathBasename(String path) {
  final trimmed = path.replaceAll(r'\', '/');
  return trimmed.split('/').last;
}
