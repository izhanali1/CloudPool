import 'package:sqflite/sqflite.dart';

import '../models/audit_event.dart' hide VerificationStatus;
import '../models/cloud_account.dart';
import '../models/migration_models.dart';
import '../models/backup_models.dart';
import '../models/cloud_file.dart';

class DatabaseService {
  Database? _database;

  Future<Database> get database async {
    _database ??= await _open();
    return _database!;
  }

  Future<Database> _open() async {
    return openDatabase(
      'cloudpool.db',
      version: 6,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE accounts(
            id TEXT PRIMARY KEY,
            provider TEXT NOT NULL,
            email TEXT NOT NULL,
            displayName TEXT NOT NULL,
            usedBytes INTEGER NOT NULL,
            totalBytes INTEGER NOT NULL,
            connected INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE operations(
            id TEXT PRIMARY KEY,
            operation TEXT NOT NULL,
            status TEXT NOT NULL,
            verification TEXT NOT NULL,
            createdAt TEXT NOT NULL,
            source TEXT,
            destination TEXT,
            fileName TEXT,
            fileSize INTEGER,
            error TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE migrations(
            id TEXT PRIMARY KEY,
            sourceAccountId TEXT NOT NULL,
            destinationAccountId TEXT NOT NULL,
            sourcePath TEXT NOT NULL,
            destinationPath TEXT NOT NULL,
            fileName TEXT NOT NULL,
            fileSize INTEGER NOT NULL,
            status TEXT NOT NULL,
            verification TEXT NOT NULL,
            createdAt TEXT NOT NULL,
            error TEXT,
            isFolder INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE favorites(
            id TEXT PRIMARY KEY,
            accountId TEXT NOT NULL,
            fileId TEXT NOT NULL,
            fileName TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE settings(
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE backup_jobs(
            id TEXT PRIMARY KEY,
            localUri TEXT NOT NULL,
            fileName TEXT NOT NULL,
            fileSize INTEGER NOT NULL,
            destinationAccountId TEXT NOT NULL,
            status TEXT NOT NULL,
            attempt INTEGER NOT NULL,
            createdAt TEXT NOT NULL,
            error TEXT,
            albumName TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE recent_files(
            accountId TEXT NOT NULL,
            fileId TEXT NOT NULL,
            fileName TEXT NOT NULL,
            accountEmail TEXT NOT NULL,
            provider TEXT NOT NULL,
            kind TEXT NOT NULL,
            size INTEGER NOT NULL,
            modified TEXT NOT NULL,
            mimeType TEXT,
            parentId TEXT,
            accessedAt TEXT NOT NULL,
            PRIMARY KEY(accountId, fileId)
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE backup_jobs ADD COLUMN albumName TEXT');
        }
        if (oldVersion < 4) {
          await db.execute(
            'ALTER TABLE migrations ADD COLUMN isFolder INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldVersion < 5) {
          await db.execute('DROP TABLE IF EXISTS vault_snapshots');
        }
        if (oldVersion < 6) {
          await db.execute('''
            CREATE TABLE recent_files(
              accountId TEXT NOT NULL,
              fileId TEXT NOT NULL,
              fileName TEXT NOT NULL,
              accountEmail TEXT NOT NULL,
              provider TEXT NOT NULL,
              kind TEXT NOT NULL,
              size INTEGER NOT NULL,
              modified TEXT NOT NULL,
              mimeType TEXT,
              parentId TEXT,
              accessedAt TEXT NOT NULL,
              PRIMARY KEY(accountId, fileId)
            )
          ''');
        }
      },
    );
  }

  Future<List<CloudAccount>> accounts() async {
    final db = await database;
    final rows = await db.query('accounts', orderBy: 'displayName');
    return rows.map(CloudAccount.fromMap).toList();
  }

  Future<void> saveAccount(CloudAccount account) async {
    final db = await database;
    await db.insert(
      'accounts',
      account.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> removeAccount(String id) async {
    final db = await database;
    await db.delete('accounts', where: 'id = ?', whereArgs: [id]);
    await db.delete('recent_files', where: 'accountId = ?', whereArgs: [id]);
  }

  Future<void> recordRecentFile(CloudFileItem file) async {
    final db = await database;
    await db.insert('recent_files', {
      'accountId': file.accountId,
      'fileId': file.id,
      'fileName': file.name,
      'accountEmail': file.accountEmail,
      'provider': file.provider,
      'kind': file.kind.name,
      'size': file.size,
      'modified': file.modified.toIso8601String(),
      'mimeType': file.mimeType,
      'parentId': file.parentId,
      'accessedAt': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<CloudFileItem>> recentFiles({int limit = 10}) async {
    final db = await database;
    final rows = await db.query(
      'recent_files',
      orderBy: 'accessedAt DESC',
      limit: limit,
    );
    return rows
        .map(
          (row) => CloudFileItem(
            id: row['fileId'] as String,
            name: row['fileName'] as String,
            accountId: row['accountId'] as String,
            accountEmail: row['accountEmail'] as String,
            provider: row['provider'] as String,
            kind: CloudFileKind.values.byName(row['kind'] as String),
            size: row['size'] as int,
            modified: DateTime.parse(row['modified'] as String),
            mimeType: row['mimeType'] as String?,
            parentId: row['parentId'] as String?,
          ),
        )
        .toList();
  }

  Future<List<AuditEvent>> operations() async {
    final db = await database;
    final rows = await db.query('operations', orderBy: 'createdAt DESC');
    return rows.map(AuditEvent.fromMap).toList();
  }

  Future<void> saveOperation(AuditEvent event) async {
    final db = await database;
    await db.insert(
      'operations',
      event.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> saveMigration(MigrationItem item) async {
    final db = await database;
    await db.insert(
      'migrations',
      item.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<MigrationItem>> migrations() async {
    final db = await database;
    final rows = await db.query('migrations', orderBy: 'createdAt DESC');
    return rows
        .map(
          (row) => MigrationItem(
            id: row['id'] as String,
            sourceAccountId: row['sourceAccountId'] as String,
            destinationAccountId: row['destinationAccountId'] as String,
            sourcePath: row['sourcePath'] as String,
            destinationPath: row['destinationPath'] as String,
            fileName: row['fileName'] as String,
            fileSize: row['fileSize'] as int,
            status: MigrationStatus.values.byName(row['status'] as String),
            verification: VerificationStatus.values.byName(
              row['verification'] as String,
            ),
            createdAt: DateTime.parse(row['createdAt'] as String),
            error: row['error'] as String?,
            isFolder: (row['isFolder'] as int? ?? 0) == 1,
          ),
        )
        .toList();
  }

  Future<void> saveSetting(String key, String value) async {
    final db = await database;
    await db.insert('settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> setting(String key) async {
    final db = await database;
    final rows = await db.query('settings', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<Map<String, String>> settings() async {
    final db = await database;
    final rows = await db.query('settings');
    return {
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
  }

  Future<void> saveBackupJob(BackupJob job) async {
    final db = await database;
    await db.insert('backup_jobs', {
      'id': job.id,
      'localUri': job.localUri,
      'fileName': job.fileName,
      'fileSize': job.fileSize,
      'destinationAccountId': job.destinationAccountId,
      'status': job.status.name,
      'attempt': job.attempt,
      'createdAt': job.createdAt.toIso8601String(),
      'error': job.error,
      'albumName': job.albumName,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<BackupJob>> backupJobs() async {
    final db = await database;
    final rows = await db.query('backup_jobs', orderBy: 'createdAt DESC');
    return rows
        .map(
          (row) => BackupJob(
            id: row['id'] as String,
            localUri: row['localUri'] as String,
            fileName: row['fileName'] as String,
            fileSize: row['fileSize'] as int,
            destinationAccountId: row['destinationAccountId'] as String,
            status: BackupStatus.values.byName(row['status'] as String),
            attempt: row['attempt'] as int,
            createdAt: DateTime.parse(row['createdAt'] as String),
            error: row['error'] as String?,
            albumName: row['albumName'] as String?,
          ),
        )
        .toList();
  }
}
