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
///
/// 只记录两类数据（不再逐帧自动保存）：
/// - [kind] = 'measure'：操作者按「确认记录」时的当前读数，可多次按、每次一条
/// - [kind] = 'zero'：按「置零」那一刻的读数（归零基准），不参与合格判定统计
class MeasurementRecord {
  static const String kindMeasure = 'measure';
  static const String kindZero = 'zero';

  final int? id;
  final int sessionId;

  /// 记录序号（确认/归零统一从 1 递增）
  final int seq;

  /// 测量值，单位 mm
  final double value;

  /// 是否超差（归零记录恒为 false）
  final bool isNg;

  final DateTime ts;

  /// 记录类型：measure = 确认记录，zero = 归零数据
  final String kind;

  const MeasurementRecord({
    this.id,
    required this.sessionId,
    required this.seq,
    required this.value,
    required this.isNg,
    required this.ts,
    this.kind = kindMeasure,
  });

  /// 是否为归零记录
  bool get isZero => kind == kindZero;

  Map<String, Object?> toMap() => {
        'session_id': sessionId,
        'seq': seq,
        'value': value,
        'is_ng': isNg ? 1 : 0,
        'ts': ts.millisecondsSinceEpoch,
        'kind': kind,
      };

  static MeasurementRecord fromMap(Map<String, Object?> m) => MeasurementRecord(
        id: m['id'] as int?,
        sessionId: (m['session_id'] as int?) ?? 0,
        seq: (m['seq'] as int?) ?? 0,
        value: (m['value'] as num?)?.toDouble() ?? 0,
        isNg: (m['is_ng'] as int?) == 1,
        ts: DateTime.fromMillisecondsSinceEpoch((m['ts'] as int?) ?? 0),
        kind: (m['kind'] as String?) ?? kindMeasure,
      );
}

/// 会话汇总结果
///
/// total/okCount/ngCount/极值 只统计「确认记录」；
/// zeroCount 单独统计归零数据条数（不计入合格判定）。
class SessionSummary {
  final int total;
  final int okCount;
  final int ngCount;
  final double maxValue;
  final double minValue;
  final int zeroCount;

  const SessionSummary({
    required this.total,
    required this.okCount,
    required this.ngCount,
    required this.maxValue,
    required this.minValue,
    this.zeroCount = 0,
  });

  bool get passed => ngCount == 0;

  static const empty = SessionSummary(
    total: 0,
    okCount: 0,
    ngCount: 0,
    maxValue: 0,
    minValue: 0,
    zeroCount: 0,
  );
}
