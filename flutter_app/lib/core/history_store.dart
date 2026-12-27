import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// 本地 SQLite 数据库：把拿到的聊天记录落在手机上。
///
/// 2026-12-27 性能改造（审计 P0/P1）：
///   - **增量写**：`saveDelta` 按 `msg_id` upsert，禁止每次整表 delete + 全量重插
///     （历史越长写放大越大的根因）；只有 `save`（强制全量对齐）才整会话重写。
///   - **WAL**：读写不互相阻塞，流式期间后台写库不再卡读路径。
///   - **会话/工作区缓存**：`sessions` / `workspaces` 表让抽屉和首页冷启动即可渲染，
///     断网时不再只剩一个空壳（local-first 的最小落地）。
///   - **同步游标**：`sync_state.rev` 记每会话最后落库的历史指纹，配合服务端
///     `historyRev` 判断「动没动」，没动就不写库。
class HistoryStore {
  HistoryStore();

  static HistoryStore? debugOverride;

  static final HistoryStore _default = HistoryStore();

  static HistoryStore get instance => debugOverride ?? _default;

  Database? _db;

  /// 一条历史在表里的主键片段：有 id 用 id；没有就用角色 + 时间戳 + 正文哈希，
  /// **不能带 seq**——前面补进旧消息后 seq 会整体后移，带 seq 会把同一条消息写成两行。
  static String _msgId(Map<String, dynamic> e, int seq) {
    final id = (e['id'] ?? '').toString();
    if (id.isNotEmpty) return id;
    final role = (e['role'] ?? '').toString();
    final tsRaw = e['timestamp'];
    final ts = tsRaw is num
        ? tsRaw.toInt()
        : int.tryParse('${tsRaw ?? ''}') ?? 0;
    final text = (e['text'] ?? '').toString();
    return 'r:$role|ts:$ts|len:${text.length}|h:${_fnv1a(text)}';
  }

  /// 稳定、跨运行一致的短哈希（FNV-1a 32 位），只用于本地消息去重键。
  static String _fnv1a(String s) {
    var hash = 0x811c9dc5;
    for (final code in s.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  Future<Database> _open() async {
    final existing = _db;
    if (existing != null && existing.isOpen) return existing;
    final dir = await getDatabasesPath();
    final db = await openDatabase(
      p.join(dir, 'dsh_remote_cache.db'),
      version: 2,
      onCreate: (db, version) async {
        await _createSchema(db);
      },
      onUpgrade: (db, from, to) async {
        if (from < 2) await _migrateV1ToV2(db);
      },
    );
    // WAL：写不阻塞读；流式期间每 16ms 合并帧后只在 rev 变化时写，写放大已很小，
    // WAL 再把读写互锁的代价消掉。
    try {
      await db.execute('PRAGMA journal_mode=WAL');
      // 写锁等待上限：多个写事务排队时不立刻报 SQLITE_BUSY。
      await db.execute('PRAGMA busy_timeout=5000');
    } catch (_) {
      // 个别平台不支持 WAL 时退回默认，不影响功能。
    }
    _db = db;
    return db;
  }

  Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS session_messages (
        session_id TEXT NOT NULL,
        seq INTEGER NOT NULL,
        msg_id TEXT NOT NULL,
        role TEXT,
        text TEXT,
        timestamp INTEGER,
        data TEXT NOT NULL,
        PRIMARY KEY (session_id, msg_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_session_messages_session ON session_messages(session_id, seq)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        workspace_id TEXT,
        title TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL DEFAULT 0,
        archived INTEGER NOT NULL DEFAULT 0,
        pinned INTEGER NOT NULL DEFAULT 0,
        raw TEXT NOT NULL DEFAULT '{}'
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sessions_ws ON sessions(workspace_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS workspaces (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL DEFAULT 0,
        raw TEXT NOT NULL DEFAULT '{}'
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_state (
        session_id TEXT PRIMARY KEY,
        rev TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  /// v1 → v2：旧表主键是 (session_id, seq)，没有 msg_id。不能直接 CREATE TABLE，
  /// 必须把旧表改名迁数据，再按新主键重建，否则老用户升级 1042 一开库就抛错。
  Future<void> _migrateV1ToV2(Database db) async {
    await db.transaction((txn) async {
      await txn.execute(
        'ALTER TABLE session_messages RENAME TO session_messages_v1',
      );
      await _createSchema(txn);
      final old = await txn.query('session_messages_v1');
      if (old.isNotEmpty) {
        final batch = txn.batch();
        for (final row in old) {
          Map<String, dynamic> e;
          try {
            final decoded = jsonDecode((row['data'] ?? '{}').toString());
            e = decoded is Map
                ? decoded.cast<String, dynamic>()
                : <String, dynamic>{};
          } catch (_) {
            e = {
              'role': row['role'],
              'text': row['text'],
              'timestamp': row['timestamp'],
            };
          }
          final seq = (row['seq'] as num?)?.toInt() ?? 0;
          batch.insert('session_messages', {
            'session_id': (row['session_id'] ?? '').toString(),
            'seq': seq,
            'msg_id': _msgId(e, seq),
            'role': (row['role'] ?? '').toString(),
            'text': (row['text'] ?? '').toString(),
            'timestamp': (row['timestamp'] as num?)?.toInt() ?? 0,
            'data': jsonEncode(e),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      }
      await txn.execute('DROP TABLE session_messages_v1');
      // 旧索引跟着改名后的旧表一起被 DROP 掉了，补回来。
      await txn.execute(
        'CREATE INDEX IF NOT EXISTS idx_session_messages_session ON session_messages(session_id, seq)',
      );
    });
  }

  /// 读某个会话已缓存的全部消息（按原顺序）。
  Future<List<Map<String, dynamic>>> load(String sessionId) async {
    try {
      final db = await _open();
      final rows = await db.query(
        'session_messages',
        columns: ['data'],
        where: 'session_id = ?',
        whereArgs: [sessionId],
        orderBy: 'seq ASC',
      );
      final out = <Map<String, dynamic>>[];
      for (final row in rows) {
        try {
          final decoded = jsonDecode((row['data'] ?? '').toString());
          if (decoded is Map) out.add(decoded.cast<String, dynamic>());
        } catch (_) {
          // 单条坏了跳过，别让整段历史打不开。
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 在所有已缓存的历史消息里按正文查找（本地全局搜索）。
  /// 返回最近命中的 user/assistant 消息，供搜索面板展示并跳回原会话。
  Future<List<Map<String, dynamic>>> searchMessages(
    String query, {
    int limit = 60,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final escaped = q
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');
    try {
      final db = await _open();
      final rows = await db.query(
        'session_messages',
        columns: ['session_id', 'seq', 'role', 'text', 'timestamp'],
        where: "role IN ('user', 'assistant') AND text LIKE ? ESCAPE '\\'",
        whereArgs: ['%$escaped%'],
        orderBy: 'timestamp DESC, seq DESC',
        limit: limit,
      );
      return rows
          .map(
            (r) => <String, dynamic>{
              'sessionId': (r['session_id'] ?? '').toString(),
              'seq': r['seq'],
              'role': (r['role'] ?? '').toString(),
              'text': (r['text'] ?? '').toString(),
              'timestamp': r['timestamp'],
            },
          )
          .where((r) => (r['sessionId'] as String).isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 整体覆盖保存某个会话的全部消息（强制全量对齐：只在服务端 rev 对不上、
  /// 或本地库疑似损坏时用；日常增量走 [saveDelta]）。
  Future<void> save(
    String sessionId,
    List<Map<String, dynamic>> entries, {
    String rev = '',
  }) async {
    if (sessionId.isEmpty) return;
    try {
      final db = await _open();
      await db.transaction((txn) async {
        await txn.delete(
          'session_messages',
          where: 'session_id = ?',
          whereArgs: [sessionId],
        );
        await _insertAll(txn, sessionId, entries);
        await txn.insert('sync_state', {
          'session_id': sessionId,
          'rev': rev,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });
    } catch (_) {
      // 写本地缓存失败不影响在线聊天。
    }
  }

  /// 增量落库：只 upsert 新增/变化的条目，按 `msg_id` 主键，**不删全表**。
  /// 返回真正新写入的条数（0 = 没变化，调用方据此跳过通知）。
  Future<int> saveDelta(
    String sessionId,
    List<Map<String, dynamic>> entries, {
    String rev = '',
  }) async {
    if (sessionId.isEmpty) return 0;
    if (entries.isEmpty) {
      if (rev.isEmpty) return 0;
      try {
        final db = await _open();
        await db.insert('sync_state', {
          'session_id': sessionId,
          'rev': rev,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } catch (_) {}
      return 0;
    }
    try {
      final db = await _open();
      var inserted = 0;
      await db.transaction((txn) async {
        // 先看现有 msg_id，再写：replace 语义下写后查永远「都见过」，数不出新增。
        final existing = await txn.query(
          'session_messages',
          columns: ['msg_id'],
          where: 'session_id = ?',
          whereArgs: [sessionId],
        );
        final known = existing
            .map((r) => (r['msg_id'] ?? '').toString())
            .toSet();
        final msgIds = <String>[];
        final batch = txn.batch();
        for (var i = 0; i < entries.length; i++) {
          final e = entries[i];
          final msgId = _msgId(e, i);
          msgIds.add(msgId);
          batch.insert('session_messages', {
            'session_id': sessionId,
            'seq': i,
            'msg_id': msgId,
            'role': (e['role'] ?? '').toString(),
            'text': (e['text'] ?? '').toString(),
            'timestamp': _tsOf(e),
            'data': jsonEncode(e),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
        inserted = msgIds.where((id) => !known.contains(id)).length;
        await txn.insert('sync_state', {
          'session_id': sessionId,
          'rev': rev,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });
      return inserted;
    } catch (_) {
      return 0;
    }
  }

  int _tsOf(Map<String, dynamic> e) {
    final tsRaw = e['timestamp'];
    return tsRaw is num ? tsRaw.toInt() : int.tryParse('${tsRaw ?? ''}') ?? 0;
  }

  Future<void> _insertAll(
    txn,
    String sessionId,
    List<Map<String, dynamic>> entries,
  ) async {
    if (entries.isEmpty) return;
    final batch = txn.batch();
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      batch.insert('session_messages', {
        'session_id': sessionId,
        'seq': i,
        'msg_id': _msgId(e, i),
        'role': (e['role'] ?? '').toString(),
        'text': (e['text'] ?? '').toString(),
        'timestamp': _tsOf(e),
        'data': jsonEncode(e),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  /// 每个会话最后落库的历史指纹（服务端 historyRev 的本地镜像）。
  Future<String> revOf(String sessionId) async {
    try {
      final db = await _open();
      final rows = await db.query(
        'sync_state',
        columns: ['rev'],
        where: 'session_id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      return rows.isEmpty ? '' : (rows.first['rev'] ?? '').toString();
    } catch (_) {
      return '';
    }
  }

  // ---- 会话列表 / 工作区缓存（local-first 最小落地）----

  /// 读本地缓存的所有会话（含工作区归属），冷启动先铺出来再等网络覆盖。
  Future<List<Map<String, dynamic>>> loadSessions() async {
    try {
      final db = await _open();
      final rows = await db.query('sessions', orderBy: 'updated_at DESC');
      final out = <Map<String, dynamic>>[];
      for (final row in rows) {
        try {
          final decoded = jsonDecode((row['raw'] ?? '{}').toString());
          if (decoded is Map) {
            out.add({
              ...decoded.cast<String, dynamic>(),
              'workspaceId': (row['workspace_id'] ?? '').toString(),
              'workspaceTitle': (decoded['workspaceTitle'] ?? '').toString(),
              '_cachedAt': row['updated_at'],
            });
          }
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 整体替换本地会话缓存（loadAllSessions 成功后调用；离线时读这份）。
  Future<void> saveSessions(List<Map<String, dynamic>> sessions) async {
    if (sessions.isEmpty) return;
    try {
      final db = await _open();
      await db.transaction((txn) async {
        await txn.delete('sessions');
        final batch = txn.batch();
        for (final s in sessions) {
          final id = (s['id'] ?? '').toString();
          if (id.isEmpty) continue;
          batch.insert('sessions', {
            'id': id,
            'workspace_id': (s['workspaceId'] ?? '').toString(),
            'title': (s['title'] ?? '').toString(),
            'updated_at':
                (s['updatedAt'] as num?)?.toInt() ??
                (s['createdAt'] as num?)?.toInt() ??
                0,
            'archived': (s['archived'] == true) ? 1 : 0,
            'pinned': (s['pinned'] == true) ? 1 : 0,
            'raw': jsonEncode(s),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });
    } catch (_) {}
  }

  /// 读本地缓存的工作区列表。
  Future<List<Map<String, dynamic>>> loadWorkspaces() async {
    try {
      final db = await _open();
      final rows = await db.query('workspaces', orderBy: 'updated_at DESC');
      final out = <Map<String, dynamic>>[];
      for (final row in rows) {
        try {
          final decoded = jsonDecode((row['raw'] ?? '{}').toString());
          if (decoded is Map) out.add(decoded.cast<String, dynamic>());
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveWorkspaces(List<Map<String, dynamic>> workspaces) async {
    if (workspaces.isEmpty) return;
    try {
      final db = await _open();
      await db.transaction((txn) async {
        await txn.delete('workspaces');
        final batch = txn.batch();
        for (final w in workspaces) {
          final id = (w['id'] ?? '').toString();
          if (id.isEmpty) continue;
          batch.insert('workspaces', {
            'id': id,
            'title': (w['title'] ?? '').toString(),
            'updated_at': (w['updatedAt'] as num?)?.toInt() ?? 0,
            'raw': jsonEncode(w),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });
    } catch (_) {}
  }
}
