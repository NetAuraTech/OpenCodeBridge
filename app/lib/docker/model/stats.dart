// The Docker metrics snapshot contract shared by the bridge (which parses the
// host `docker stats --no-stream` output) and the app (which renders the
// container detail). Every field is nullable: a metric Docker did not report
// is an explicit unknown (`null`), never a fabricated zero.

/// One on-request CPU/memory/network snapshot for a container (issue #768).
class DockerStats {
  const DockerStats({
    this.cpuPercent,
    this.memoryUsageBytes,
    this.memoryLimitBytes,
    this.memoryPercent,
    this.networkRxBytes,
    this.networkTxBytes,
  });

  /// The snapshot with every metric unknown.
  static const DockerStats unknown = DockerStats();

  /// CPU usage as a percentage (`CPUPerc`), or `null` when Docker did not
  /// report it.
  final double? cpuPercent;

  /// Memory used in bytes (`MemUsage` numerator), or `null` when unknown.
  final int? memoryUsageBytes;

  /// Memory limit in bytes (`MemUsage` denominator), or `null` when unknown.
  final int? memoryLimitBytes;

  /// Memory usage as a percentage (`MemPerc`), or `null` when unknown.
  final double? memoryPercent;

  /// Bytes received on the container's network (`NetIO` numerator), or `null`
  /// when unknown.
  final int? networkRxBytes;

  /// Bytes transmitted on the container's network (`NetIO` denominator), or
  /// `null` when unknown.
  final int? networkTxBytes;

  Map<String, Object?> toJson() => {
    'cpuPercent': cpuPercent,
    'memoryUsageBytes': memoryUsageBytes,
    'memoryLimitBytes': memoryLimitBytes,
    'memoryPercent': memoryPercent,
    'networkRxBytes': networkRxBytes,
    'networkTxBytes': networkTxBytes,
  };

  factory DockerStats.fromJson(Object? json) {
    final map = json is Map<String, Object?> ? json : const {};
    double? percent(Object? value) =>
        value is num && value.isFinite ? value.toDouble() : null;
    int? bytes(Object? value) =>
        value is num && value.isFinite ? value.toInt() : null;
    return DockerStats(
      cpuPercent: percent(map['cpuPercent']),
      memoryUsageBytes: bytes(map['memoryUsageBytes']),
      memoryLimitBytes: bytes(map['memoryLimitBytes']),
      memoryPercent: percent(map['memoryPercent']),
      networkRxBytes: bytes(map['networkRxBytes']),
      networkTxBytes: bytes(map['networkTxBytes']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DockerStats &&
      other.cpuPercent == cpuPercent &&
      other.memoryUsageBytes == memoryUsageBytes &&
      other.memoryLimitBytes == memoryLimitBytes &&
      other.memoryPercent == memoryPercent &&
      other.networkRxBytes == networkRxBytes &&
      other.networkTxBytes == networkTxBytes;

  @override
  int get hashCode => Object.hash(
    cpuPercent,
    memoryUsageBytes,
    memoryLimitBytes,
    memoryPercent,
    networkRxBytes,
    networkTxBytes,
  );

  @override
  String toString() =>
      'DockerStats(cpuPercent: $cpuPercent, '
      'memoryUsageBytes: $memoryUsageBytes, '
      'memoryLimitBytes: $memoryLimitBytes, '
      'memoryPercent: $memoryPercent, '
      'networkRxBytes: $networkRxBytes, '
      'networkTxBytes: $networkTxBytes)';
}
