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
      version: 1,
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
            ts INTEGER NOT NULL
          )
        ''');
        await d.execute(
          'CREATE INDEX idx_rec_session ON records(session_id)',
        );
      },
    );
    return _db!;
  }
}
