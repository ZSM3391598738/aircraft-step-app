/// 一次检测会话（对应一份检测报告）
class MeasurementSession {
  final int? id;

  /// 工件编号
  final String workOrder;

  /// 操作者
  final String operator;

  /// 设备序列号（来自握手包）
  final String deviceSn;

  /// 固件版本（来自握手包）
  final String firmware;

  /// 本次判定阈值（±mm）
  final double threshold;

  final DateTime startedAt;
  final DateTime? endedAt;

  const MeasurementSession({
    this.id,
    required this.workOrder,
    required this.operator,
    required this.deviceSn,
    required this.firmware,
    required this.threshold,
    required this.startedAt,
    this.endedAt,
  });

  Map<String, Object?> toMap() => {
        'work_order': workOrder,
        'operator': operator,
        'device_sn': deviceSn,
        'firmware': firmware,
        'threshold': threshold,
        'started_at': startedAt.millisecondsSinceEpoch,
        'ended_at': endedAt?.millisecondsSinceEpoch,
      };

  static MeasurementSession fromMap(Map<String, Object?> m) => MeasurementSession(
        id: m['id'] as int?,
        workOrder: (m['work_order'] as String?) ?? '',
        operator: (m['operator'] as String?) ?? '',
        deviceSn: (m['device_sn'] as String?) ?? '',
        firmware: (m['firmware'] as String?) ?? '',
        threshold: (m['threshold'] as num?)?.toDouble() ?? 0.1,
        startedAt:
            DateTime.fromMillisecondsSinceEpoch((m['started_at'] as int?) ?? 0),
        endedAt: m['ended_at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(m['ended_at'] as int),
      );
}

/// 单条测量记录
class MeasurementRecord {
  final int? id;
  final int sessionId;

  /// 采样序号
  final int seq;

  /// 测量值，单位 mm
  final double value;

  /// 是否超差
  final bool isNg;

  final DateTime ts;

  const MeasurementRecord({
    this.id,
    required this.sessionId,
    required this.seq,
    required this.value,
    required this.isNg,
    required this.ts,
  });

  Map<String, Object?> toMap() => {
        'session_id': sessionId,
        'seq': seq,
        'value': value,
        'is_ng': isNg ? 1 : 0,
        'ts': ts.millisecondsSinceEpoch,
      };

  static MeasurementRecord fromMap(Map<String, Object?> m) => MeasurementRecord(
        id: m['id'] as int?,
        sessionId: (m['session_id'] as int?) ?? 0,
        seq: (m['seq'] as int?) ?? 0,
        value: (m['value'] as num?)?.toDouble() ?? 0,
        isNg: (m['is_ng'] as int?) == 1,
        ts: DateTime.fromMillisecondsSinceEpoch((m['ts'] as int?) ?? 0),
      );
}

/// 会话汇总结果
class SessionSummary {
  final int total;
  final int okCount;
  final int ngCount;
  final double maxValue;
  final double minValue;

  const SessionSummary({
    required this.total,
    required this.okCount,
    required this.ngCount,
    required this.maxValue,
    required this.minValue,
  });

  bool get passed => ngCount == 0;

  static const empty = SessionSummary(
    total: 0,
    okCount: 0,
    ngCount: 0,
    maxValue: 0,
    minValue: 0,
  );
}
