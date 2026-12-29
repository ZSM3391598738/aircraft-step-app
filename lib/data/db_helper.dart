import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// SQLite 初始化
///
/// 数据全部存在手机本地，现场断网、断电都不丢。
class DbHelper {
  DbHelper._();
  static final DbHelper i = DbHelper._();

  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    final path = p.join(dir.path, 'step_detector.db');
    _db = await openDatabase(
      path,
      version: 2,
      onCreate: (d, version) async {
        await d.execute('''
          CREATE TABLE sessions(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            work_order TEXT NOT NULL DEFAULT '',
            operator TEXT NOT NULL DEFAULT '',
            device_sn TEXT NOT NULL DEFAULT '',
            firmware TEXT NOT NULL DEFAULT '',
            threshold REAL NOT NULL DEFAULT 0.1,
            started_at INTEGER NOT NULL,
            ended_at INTEGER
          )
        ''');
        await d.execute('''
          CREATE TABLE records(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER NOT NULL,
            seq INTEGER NOT NULL,
            value REAL NOT NULL,
            is_ng INTEGER NOT NULL DEFAULT 0,
            ts INTEGER NOT NULL,
            kind TEXT NOT NULL DEFAULT 'measure'
          )
        ''');
        await d.execute(
          'CREATE INDEX idx_rec_session ON records(session_id)',
        );
      },
      onUpgrade: (d, oldVersion, newVersion) async {
        // v1 -> v2：新增记录类型列（区分「确认记录」与「归零数据」）。
        // 老记录一律视为确认记录，历史数据不丢。
        if (oldVersion < 2) {
          await d.execute(
            "ALTER TABLE records ADD COLUMN kind TEXT NOT NULL DEFAULT 'measure'",
          );
        }
      },
    );
    return _db!;
  }
}
