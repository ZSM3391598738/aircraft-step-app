import 'models.dart';
import 'db_helper.dart';

/// 会话与记录的读写
class SessionRepo {
  /// 新建一次检测会话，返回会话 id
  static Future<int> createSession(MeasurementSession session) async {
    final db = await DbHelper.i.db;
    return db.insert('sessions', session.toMap());
  }

  /// 追加一条测量记录
  static Future<void> addRecord(MeasurementRecord record) async {
    final db = await DbHelper.i.db;
    await db.insert('records', record.toMap());
  }

  /// 结束会话，写入结束时间
  static Future<void> finishSession(int sessionId, DateTime end) async {
    final db = await DbHelper.i.db;
    await db.update(
      'sessions',
      {'ended_at': end.millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [sessionId],
    );
  }

  /// 最近的会话列表
  static Future<List<MeasurementSession>> listSessions({int limit = 30}) async {
    final db = await DbHelper.i.db;
    final rows = await db.query(
      'sessions',
      orderBy: 'started_at DESC',
      limit: limit,
    );
    return rows.map(MeasurementSession.fromMap).toList();
  }

  /// 某会话下的全部记录（按序号升序，便于出报告）
  static Future<List<MeasurementRecord>> listRecords(int sessionId) async {
    final db = await DbHelper.i.db;
    final rows = await db.query(
      'records',
      where: 'session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'seq ASC, id ASC',
    );
    return rows.map(MeasurementRecord.fromMap).toList();
  }

  /// 汇总统计
  ///
  /// 只统计「确认记录」(kind = 'measure')：归零数据是基准值，
  /// 不参与合格/超差与极值统计，避免把归零那一刻的偏差算成不合格。
  static Future<SessionSummary> summary(int sessionId) async {
    final db = await DbHelper.i.db;
    final rows = await db.rawQuery(
      "SELECT SUM(CASE WHEN kind = 'measure' THEN 1 ELSE 0 END) AS c, "
      "SUM(CASE WHEN kind = 'measure' AND is_ng = 1 THEN 1 ELSE 0 END) AS ng, "
      "SUM(CASE WHEN kind = 'zero' THEN 1 ELSE 0 END) AS zc, "
      "MAX(CASE WHEN kind = 'measure' THEN value END) AS mx, "
      "MIN(CASE WHEN kind = 'measure' THEN value END) AS mn "
      'FROM records WHERE session_id = ?',
      [sessionId],
    );
    if (rows.isEmpty) return SessionSummary.empty;
    final r = rows.first;
    final total = (r['c'] as int?) ?? 0;
    final ng = (r['ng'] as int?) ?? 0;
    final zero = (r['zc'] as int?) ?? 0;
    if (total == 0 && zero == 0) return SessionSummary.empty;
    return SessionSummary(
      total: total,
      okCount: total - ng,
      ngCount: ng,
      maxValue: (r['mx'] as num?)?.toDouble() ?? 0,
      minValue: (r['mn'] as num?)?.toDouble() ?? 0,
      zeroCount: zero,
    );
  }

  /// 清空全部历史数据
  static Future<void> clearAll() async {
    final db = await DbHelper.i.db;
    await db.delete('records');
    await db.delete('sessions');
  }
}
