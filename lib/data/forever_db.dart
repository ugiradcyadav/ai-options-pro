import 'dart:typed_data';
import 'package:ai_options_pro/core/app_error_logger.dart';
import 'dart:io';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../core/models.dart';

typedef DbRow = Map<String, dynamic>;

class ForeverDatabase {
  static final ForeverDatabase instance = ForeverDatabase._();
  ForeverDatabase._();

  static const int _dbVersion = 13;

  /// Pass 3 Hardening: Composite indexes on `one_min_bars` for fast Kronos, Backtest & Gap-Sync queries.
  static const List<String> pass3IndexStatements = [
    'CREATE INDEX IF NOT EXISTS idx_one_min_bars_idx_type_ts ON one_min_bars(index_name, option_type, timestamp_ms DESC)',
    'CREATE INDEX IF NOT EXISTS idx_one_min_bars_contract_ts ON one_min_bars(contract_id, timestamp_ms DESC)',
    'CREATE INDEX IF NOT EXISTS idx_one_min_bars_idx_exp_ts ON one_min_bars(index_name, expiry, timestamp_ms DESC)',
  ];

  Future<void> _createPass3PerformanceIndexes(Database db) async {
    for (final sql in pass3IndexStatements) {
      await db.execute(sql);
    }
  }
  static const String _dbFileName = 'ai_options_pro_forever.db';
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = join(dbPath, _dbFileName);
    _db = await openDatabase(
      fullPath,
      version: _dbVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return _db!;
  }

  Future<void> _onCreate(Database db, int version) async {
    await _createCoreTables(db);
    await _createRecordedChainTable(db);
    await _createOptionCandleDeltasTable(db);
    await _createEvaluationHistoryTable(db);
    await _createMlCalibrationStateTable(db);
    await _createIvDailyHistoryTable(db);
    await _createStep8IntelligenceTables(db);
    await _createStep9MonthlyInstitutionalTables(db);
    await _createStep17PatternScorecardTable(db);
    await _createStep18PreSpikeRadarTable(db);
    await _createStep19UnusualFlowTable(db);
    await _createPass3PerformanceIndexes(db);
  }

  Future<void> _onUpgrade(
      Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 13) {
      await _createPass3PerformanceIndexes(db);
    }
    if (oldVersion < 12) {
      await _createStep19UnusualFlowTable(db);
    }
    if (oldVersion < 11) {
      await _createStep18PreSpikeRadarTable(db);
    }
    if (oldVersion < 10) {
      await _createStep17PatternScorecardTable(db);
    }
    if (oldVersion < 9) {
      await _createStep9MonthlyInstitutionalTables(db);
    }
    if (oldVersion < 8) {
      await _createStep8IntelligenceTables(db);
    }
    if (oldVersion < 7) {
      await _createIvDailyHistoryTable(db);
    }
    if (oldVersion < 6) {
      await _createEvaluationHistoryTable(db);
      await _createMlCalibrationStateTable(db);
    }
    if (oldVersion < 5) {
      await _createOptionCandleDeltasTable(db);
    }
    if (oldVersion < 4) {
      await _createRecordedChainTable(db);
    await _createOptionCandleDeltasTable(db);
    }
    if (oldVersion < 3) {
      // WP-2 Migration v3: Drop and recreate synthetic bar/signal/strategy tables empty
      // Pass 1 Hardening: Non-destructive migration — preserved existing `one_min_bars` data
      // Pass 1 Hardening: Non-destructive migration — preserved existing `bars_1m` data
      // Pass 1 Hardening: Non-destructive migration — preserved existing `signals_log` data
      // Pass 1 Hardening: Non-destructive migration — preserved existing `saved_strategies` data
// Tag any existing legacy positions & trade_orders as legacy_unverified
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN legacy_unverified INTEGER DEFAULT 1');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN stop_loss_price REAL DEFAULT 0');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN target_price REAL DEFAULT 0');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN trading_symbol TEXT DEFAULT ""');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN opened_at_ms INTEGER DEFAULT 0');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE positions ADD COLUMN closed_at_ms INTEGER');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN filled_qty INTEGER NOT NULL DEFAULT 0');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN client_correlation_id TEXT DEFAULT ""');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN security_id TEXT DEFAULT ""');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN trading_symbol TEXT DEFAULT ""');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN limit_price REAL DEFAULT 0');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }
      try {
        await db.execute(
            'ALTER TABLE trade_orders ADD COLUMN legacy_unverified INTEGER DEFAULT 1');
      } catch (_err, _st) { AppErrorLogger.record('forever_db', _err, _st); }

      await _createCoreTables(db);
    }
  }

  Future<void> _createCoreTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS one_min_bars (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        contract_id TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        strike_offset INTEGER NOT NULL,
        underlying_spot REAL NOT NULL,
        open REAL NOT NULL,
        high REAL NOT NULL,
        low REAL NOT NULL,
        close REAL NOT NULL,
        interval_volume INTEGER NOT NULL,
        absolute_oi INTEGER NOT NULL,
        oi_change_1m INTEGER,
        oi_change_5m INTEGER,
        oi_change_15m INTEGER,
        oi_change_60m INTEGER,
        iv REAL,
        delta REAL NOT NULL,
        gamma REAL NOT NULL,
        theta REAL NOT NULL,
        vega REAL NOT NULL,
        spread_pct REAL,
        order_book_imbalance REAL,
        next_3m_return REAL DEFAULT 0,
        UNIQUE(contract_id, timestamp_ms)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS chain_snapshots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        contract_id TEXT NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL,
        ltp REAL NOT NULL,
        bid REAL,
        ask REAL,
        volume INTEGER NOT NULL,
        oi_lots INTEGER NOT NULL,
        source TEXT NOT NULL,
        UNIQUE(contract_id, timestamp_ms)
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_chain_snap_lookup ON chain_snapshots(contract_id, timestamp_ms DESC)');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS trade_orders (
        order_id TEXT PRIMARY KEY,
        client_correlation_id TEXT DEFAULT '',
        timestamp_ms INTEGER NOT NULL,
        security_id TEXT DEFAULT '',
        trading_symbol TEXT DEFAULT '',
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        side TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        filled_qty INTEGER NOT NULL DEFAULT 0,
        price REAL NOT NULL,
        limit_price REAL DEFAULT 0,
        status TEXT NOT NULL,
        mode TEXT NOT NULL,
        reason TEXT NOT NULL,
        legacy_unverified INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS positions (
        position_id TEXT PRIMARY KEY,
        security_id TEXT NOT NULL,
        trading_symbol TEXT DEFAULT '',
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        avg_entry_price REAL NOT NULL,
        current_ltp REAL NOT NULL,
        stop_loss_price REAL NOT NULL,
        target_price REAL NOT NULL,
        opened_at_ms INTEGER NOT NULL,
        closed_at_ms INTEGER,
        status TEXT NOT NULL,
        mode TEXT NOT NULL,
        realized_pnl REAL NOT NULL DEFAULT 0,
        legacy_unverified INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS signals_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp_ms INTEGER NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        action TEXT NOT NULL,
        confidence_pct REAL NOT NULL,
        entry_premium REAL NOT NULL,
        stop_loss_premium REAL NOT NULL,
        target_premium REAL NOT NULL,
        risk_note TEXT NOT NULL,
        model_version TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS risk_config (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        max_risk_per_trade_pct REAL NOT NULL,
        max_capital_outlay_pct REAL NOT NULL,
        max_daily_loss_inr REAL NOT NULL,
        max_concurrent_positions INTEGER NOT NULL,
        kill_switch_active INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS saved_strategies (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        config_json TEXT NOT NULL,
        updated_at_ms INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp_ms INTEGER NOT NULL,
        category TEXT NOT NULL,
        message TEXT NOT NULL
      )
    ''');

    // WP-9: Enforce append-only immutability on audit_log via SQLite triggers
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_audit_log_no_update
      BEFORE UPDATE ON audit_log
      BEGIN
        SELECT RAISE(ABORT, 'audit_log is append-only');
      END;
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_audit_log_no_delete
      BEFORE DELETE ON audit_log
      BEGIN
        SELECT RAISE(ABORT, 'audit_log is append-only');
      END;
    ''');
  }

  Future<int> getDatabaseFileSizeBytes() async {
    final dbPath = await getDatabasesPath();
    final f = File(join(dbPath, _dbFileName));
    if (await f.exists()) {
      return f.length();
    }
    return 0;
  }

  Future<void> insertOneMinBar(OneMinEnrichedBar bar) async {
    final db = await database;
    await db.insert(
      'one_min_bars',
      bar.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<OneMinEnrichedBar>> getRecentBars({
    required String indexName,
    String? contractId,
    String? optionType,
    int limit = 200,
  }) async {
    final db = await database;
    final whereParts = <String>['index_name = ?'];
    final whereArgs = <Object>[indexName];
    if (contractId != null && contractId.isNotEmpty) {
      whereParts.add('contract_id = ?');
      whereArgs.add(contractId);
    }
    if (optionType != null && optionType.isNotEmpty) {
      whereParts.add('option_type = ?');
      whereArgs.add(optionType);
    }
    final rows = await db.query(
      'one_min_bars',
      where: whereParts.join(' AND '),
      whereArgs: whereArgs,
      orderBy: 'timestamp_ms DESC',
      limit: limit,
    );
    return rows.map((r) => OneMinEnrichedBar.fromMap(r)).toList();
  }

  /// WP-3: Persist raw 1-minute contract snapshot for real 5m/15m/60m OI differencing
  Future<void> insertChainSnapshot({
    required String contractId,
    required String indexName,
    required String expiry,
    required int strike,
    required String optionType,
    required int timestampMs,
    required double ltp,
    double? bid,
    double? ask,
    required int volume,
    required int oiLots,
    required String source,
  }) async {
    final db = await database;
    final minuteBucket = (timestampMs ~/ 60000) * 60000;
    await db.insert(
      'chain_snapshots',
      {
        'contract_id': contractId,
        'index_name': indexName,
        'expiry': expiry,
        'strike': strike,
        'option_type': optionType,
        'timestamp_ms': minuteBucket,
        'ltp': ltp,
        'bid': bid,
        'ask': ask,
        'volume': volume,
        'oi_lots': oiLots,
        'source': source,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// WP-3: Computes real OI difference over [minutesAgo]. Returns null if no real snapshot exists that far back.
  Future<int?> computeRealOiChange({
    required String contractId,
    required int currentOiLots,
    required int nowMs,
    required int minutesAgo,
  }) async {
    final db = await database;
    final targetMs = nowMs - (minutesAgo * 60000);
    final toleranceMs = 120000; // ±2 minutes window
    final rows = await db.query(
      'chain_snapshots',
      columns: ['oi_lots', 'timestamp_ms'],
      where: 'contract_id = ? AND timestamp_ms BETWEEN ? AND ?',
      whereArgs: [contractId, targetMs - toleranceMs, targetMs + toleranceMs],
      orderBy: 'ABS(timestamp_ms - ?) ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final pastOi = ((rows.first['oi_lots'] ?? 0) as num).toInt();
    return currentOiLots - pastOi;
  }

  Future<void> saveOrder(TradeOrder order) async {
    final db = await database;
    await db.insert(
      'trade_orders',
      order.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<TradeOrder>> getRecentOrders({int limit = 100}) async {
    final db = await database;
    final rows = await db.query(
      'trade_orders',
      orderBy: 'timestamp_ms DESC',
      limit: limit,
    );
    return rows.map((r) => TradeOrder.fromMap(r)).toList();
  }

  Future<void> upsertPosition(PositionRecord pos) async {
    final db = await database;
    await db.insert(
      'positions',
      pos.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<PositionRecord>> getAllPositions() async {
    final db = await database;
    final rows = await db.query('positions', orderBy: 'opened_at_ms DESC');
    return rows.map((r) => PositionRecord.fromMap(r)).toList();
  }

  /// WP-6: Realized net P&L of positions closed today (IST, UTC+5:30)
  Future<double> computeTodayNetRealizedPnlIst({int? nowMsOverride}) async {
    final db = await database;
    final nowUtc = DateTime.fromMillisecondsSinceEpoch(
      nowMsOverride ?? DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final istNow = nowUtc.add(const Duration(hours: 5, minutes: 30));
    final istMidnightUtc =
        DateTime.utc(istNow.year, istNow.month, istNow.day)
            .subtract(const Duration(hours: 5, minutes: 30));
    final startMs = istMidnightUtc.millisecondsSinceEpoch;

    final rows = await db.query(
      'positions',
      columns: ['realized_pnl'],
      where: "status = 'CLOSED' AND closed_at_ms >= ? AND legacy_unverified = 0",
      whereArgs: [startMs],
    );
    double sum = 0.0;
    for (final r in rows) {
      sum += ((r['realized_pnl'] ?? 0) as num).toDouble();
    }
    return sum;
  }

  Future<void> saveSignal(AiSignal sig) async {
    final db = await database;
    await db.insert('signals_log', {
      'timestamp_ms': sig.timestampMs,
      'index_name': sig.index.label,
      'expiry': sig.expiry,
      'strike': sig.strike,
      'action': sig.action.label,
      'confidence_pct': sig.confidencePct,
      'entry_premium': sig.entryPremium,
      'stop_loss_premium': sig.stopLossPremium,
      'target_premium': sig.targetPremium,
      'risk_note': sig.riskNote,
      'model_version': sig.modelVersion,
    });
  }

  Future<List<Map<String, dynamic>>> getRecentSignals(
      {int limit = 30}) async {
    final db = await database;
    final rows = await db.query(
      'signals_log',
      orderBy: 'timestamp_ms DESC',
      limit: limit,
    );
    return rows.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<void> savePersistedRiskConfig(RiskConfig cfg) async {
    final db = await database;
    final map = cfg.toMap();
    map['id'] = 1;
    await db.insert(
      'risk_config',
      map,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<RiskConfig> loadPersistedRiskConfig() async {
    final db = await database;
    final rows = await db.query('risk_config', where: 'id = 1', limit: 1);
    if (rows.isEmpty) return const RiskConfig();
    return RiskConfig.fromMap(rows.first);
  }

  Future<void> logAuditEvent({
    required String category,
    required String message,
  }) async {
    final db = await database;
    await db.insert('audit_log', {
      'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
      'category': category,
      'message': message,
    });
  }

  Future<List<Map<String, dynamic>>> getAuditLogs(
      {int limit = 100}) async {
    final db = await database;
    final rows = await db.query(
      'audit_log',
      orderBy: 'timestamp_ms DESC',
      limit: limit,
    );
    return rows.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<List<Map<String, dynamic>>> getSavedStrategies() async {
    final db = await database;
    final rows = await db.query('saved_strategies', orderBy: 'updated_at_ms DESC');
    return rows.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<void> _createRecordedChainTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS recorded_chain_snapshots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp_ms INTEGER NOT NULL,
        ist_date TEXT NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        contract_id TEXT NOT NULL,
        lot_size INTEGER NOT NULL,
        bid REAL,
        ask REAL,
        last_price REAL NOT NULL,
        oi_lots INTEGER NOT NULL,
        volume INTEGER NOT NULL,
        iv REAL,
        spot REAL NOT NULL,
        futures REAL,
        quote_timestamp_ms INTEGER NOT NULL,
        source TEXT NOT NULL,
        UNIQUE(timestamp_ms, index_name, expiry, strike, option_type)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_rec_chain_date_idx ON recorded_chain_snapshots(ist_date, index_name, expiry, timestamp_ms)',
    );
  }

  Future<int> insertRecordedChainSnapshots(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      final batch = db.batch();
      for (final row in rows) {
        batch.insert(
          'recorded_chain_snapshots',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
      return rows.length;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<List<String>> getRecordedChainDates({String? indexName}) async {
    try {
      final db = await database;
      final rows = indexName == null
          ? await db.rawQuery('SELECT DISTINCT ist_date FROM recorded_chain_snapshots ORDER BY ist_date DESC')
          : await db.rawQuery('SELECT DISTINCT ist_date FROM recorded_chain_snapshots WHERE index_name = ? ORDER BY ist_date DESC', [indexName]);
      return rows.map((r) => (r['ist_date'] ?? '').toString()).where((s) => s.isNotEmpty).toList();
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<int> getRecordedChainSnapshotCount() async {
    try {
      final db = await database;
      final res = await db.rawQuery('SELECT COUNT(*) AS cnt FROM recorded_chain_snapshots');
      if (res.isEmpty) return 0;
      return (res.first['cnt'] as num?)?.toInt() ?? 0;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> loadRecordedChainRows({
    required String indexName,
    required String istDate,
    String? expiry,
  }) async {
    try {
      final db = await database;
      if (expiry != null && expiry.isNotEmpty) {
        return await db.query(
          'recorded_chain_snapshots',
          where: 'index_name = ? AND ist_date = ? AND expiry = ?',
          whereArgs: [indexName, istDate, expiry],
          orderBy: 'timestamp_ms ASC, strike ASC',
        );
      }
      return await db.query(
        'recorded_chain_snapshots',
        where: 'index_name = ? AND ist_date = ?',
        whereArgs: [indexName, istDate],
        orderBy: 'timestamp_ms ASC, expiry ASC, strike ASC',
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<void> _createOptionCandleDeltasTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS option_candle_deltas (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        minute_bucket_ms INTEGER NOT NULL,
        ist_date TEXT NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        contract_id TEXT NOT NULL,
        lot_size INTEGER NOT NULL,
        open_prem REAL NOT NULL,
        high_prem REAL NOT NULL,
        low_prem REAL NOT NULL,
        close_prem REAL NOT NULL,
        premium_delta REAL NOT NULL,
        premium_delta_pct REAL NOT NULL,
        greek_delta REAL,
        gamma REAL,
        theta REAL,
        vega REAL,
        iv REAL,
        oi_lots INTEGER NOT NULL,
        oi_delta INTEGER NOT NULL,
        volume INTEGER NOT NULL,
        volume_delta INTEGER NOT NULL,
        bid_ask_imbalance REAL,
        spot_close REAL NOT NULL,
        futures_close REAL,
        source TEXT NOT NULL,
        UNIQUE(minute_bucket_ms, index_name, expiry, strike, option_type)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_opt_candle_delta_lookup ON option_candle_deltas(ist_date, index_name, expiry, strike, minute_bucket_ms)',
    );
  }

  Future<int> insertOptionCandleDeltas(List<DbRow> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      final batch = db.batch();
      for (final row in rows) {
        batch.insert(
          'option_candle_deltas',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
      return rows.length;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<int> getOptionCandleDeltaCount({String? indexName}) async {
    try {
      final db = await database;
      final res = indexName == null
          ? await db.rawQuery('SELECT COUNT(*) AS cnt FROM option_candle_deltas')
          : await db.rawQuery('SELECT COUNT(*) AS cnt FROM option_candle_deltas WHERE index_name = ?', [indexName]);
      if (res.isEmpty) return 0;
      return (res.first['cnt'] as num?)?.toInt() ?? 0;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<List<DbRow>> loadOptionCandleDeltas({
    required String indexName,
    String? istDate,
    String? expiry,
    int limit = 2000,
  }) async {
    try {
      final db = await database;
      final whereParts = <String>['index_name = ?'];
      final args = <Object?>[indexName];
      if (istDate != null && istDate.isNotEmpty) {
        whereParts.add('ist_date = ?');
        args.add(istDate);
      }
      if (expiry != null && expiry.isNotEmpty) {
        whereParts.add('expiry = ?');
        args.add(expiry);
      }
      return await db.query(
        'option_candle_deltas',
        where: whereParts.join(' AND '),
        whereArgs: args,
        orderBy: 'minute_bucket_ms DESC, strike ASC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<void> _createEvaluationHistoryTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS evaluation_history (
        eval_id TEXT PRIMARY KEY,
        timestamp_ms INTEGER NOT NULL,
        ist_date TEXT NOT NULL,
        index_name TEXT NOT NULL,
        expiry TEXT NOT NULL,
        strike INTEGER NOT NULL,
        option_type TEXT NOT NULL,
        symbol_token TEXT NOT NULL,
        mode TEXT NOT NULL,
        side TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        entry_price REAL NOT NULL,
        vwap_at_entry REAL,
        ema6_at_entry REAL,
        ema9_at_entry REAL,
        delta_at_entry REAL,
        kronos_bias TEXT,
        kronos_confidence REAL,
        sl_price REAL,
        tp_price REAL,
        trailing_step REAL,
        exit_price REAL,
        pnl_inr REAL,
        outcome_status TEXT NOT NULL,
        closed_at_ms INTEGER,
        notes TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_eval_hist_lookup ON evaluation_history(ist_date, index_name, timestamp_ms)',
    );
  }

  Future<void> _createMlCalibrationStateTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ml_calibration_state (
        state_key TEXT PRIMARY KEY,
        payload_json TEXT NOT NULL,
        updated_at_ms INTEGER NOT NULL
      )
    ''');
  }

  Future<void> upsertEvaluationHistory(DbRow row) async {
    try {
      final db = await database;
      await db.insert(
        'evaluation_history',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<void> updateEvaluationOutcome({
    required String evalId,
    required double exitPrice,
    required double pnlInr,
    required String outcomeStatus,
    required int closedAtMs,
    String? notes,
  }) async {
    try {
      final db = await database;
      await db.update(
        'evaluation_history',
        {
          'exit_price': exitPrice,
          'pnl_inr': pnlInr,
          'outcome_status': outcomeStatus,
          'closed_at_ms': closedAtMs,
          if (notes != null) 'notes': notes,
        },
        where: 'eval_id = ?',
        whereArgs: [evalId],
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<List<DbRow>> loadEvaluationHistory({
    String? indexName,
    bool closedOnly = false,
    int limit = 5000,
  }) async {
    try {
      final db = await database;
      final whereParts = <String>[];
      final args = <Object?>[];
      if (indexName != null && indexName.isNotEmpty) {
        whereParts.add('index_name = ?');
        args.add(indexName);
      }
      if (closedOnly) {
        whereParts.add('outcome_status != ?');
        args.add('OPEN');
      }
      return await db.query(
        'evaluation_history',
        where: whereParts.isEmpty ? null : whereParts.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'timestamp_ms ASC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<int> getEvaluationHistoryCount({bool closedOnly = false}) async {
    try {
      final db = await database;
      final res = closedOnly
          ? await db.rawQuery('SELECT COUNT(*) AS cnt FROM evaluation_history WHERE outcome_status != ?', ['OPEN'])
          : await db.rawQuery('SELECT COUNT(*) AS cnt FROM evaluation_history');
      if (res.isEmpty) return 0;
      return (res.first['cnt'] as num?)?.toInt() ?? 0;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<void> saveMlCalibrationState({
    required String stateKey,
    required String payloadJson,
    required int updatedAtMs,
  }) async {
    try {
      final db = await database;
      await db.insert(
        'ml_calibration_state',
        {
          'state_key': stateKey,
          'payload_json': payloadJson,
          'updated_at_ms': updatedAtMs,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<String?> loadMlCalibrationState(String stateKey) async {
    try {
      final db = await database;
      final rows = await db.query(
        'ml_calibration_state',
        where: 'state_key = ?',
        whereArgs: [stateKey],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return rows.first['payload_json']?.toString();
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return null;
    }
  }

  static const List<String> vaultAppendOnlyTables = [
    'one_min_bars',
    'chain_snapshots',
    'recorded_chain_snapshots',
    'option_candle_deltas',
    'signals_log',
    'audit_log',
  ];

  static const List<String> vaultKeyedStateTables = [
    'evaluation_history',
    'ml_calibration_state',
    'trade_orders',
    'positions',
    'risk_config',
    'saved_strategies',
    'iv_daily_history',
    'kronos_predictions',
    'pre_spike_features',
    'institutional_footprints',
    'monthly_expiry_oi_ledger',
    'participant_oi_history',
    'pattern_forward_scorecard',
    'pre_spike_radar_log',
    'unusual_option_flow',
  ];

  Future<Map<String, List<DbRow>>> exportAllTablesForVault() async {
    final result = <String, List<DbRow>>{};
    try {
      final db = await database;
      final allTables = [...vaultAppendOnlyTables, ...vaultKeyedStateTables];
      for (final table in allTables) {
        final exists = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [table],
        );
        if (exists.isEmpty) continue;
        final rows = await db.query(table);
        result[table] = rows.map((r) => Map<String, dynamic>.from(r)).toList();
      }
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
    return result;
  }

  Future<Map<String, int>> mergeTablesFromVault(
    Map<String, dynamic> tablesMap,
  ) async {
    final mergedCounts = <String, int>{};
    try {
      final db = await database;
      final allowed = <String>{
        ...vaultAppendOnlyTables,
        ...vaultKeyedStateTables,
      };
      final replaceSet = vaultKeyedStateTables.toSet();

      await db.transaction((txn) async {
        for (final entry in tablesMap.entries) {
          final table = entry.key;
          if (!allowed.contains(table)) continue;
          final rawRows = entry.value;
          if (rawRows is! List || rawRows.isEmpty) continue;

          final info = await txn.rawQuery('PRAGMA table_info($table)');
          final validCols = info
              .map((r) => r['name']?.toString() ?? '')
              .where((c) => c.isNotEmpty)
              .toSet();
          if (validCols.isEmpty) continue;

          final algo = replaceSet.contains(table)
              ? ConflictAlgorithm.replace
              : ConflictAlgorithm.ignore;

          int applied = 0;
          for (final item in rawRows) {
            if (item is! Map) continue;
            final clean = <String, Object?>{};
            item.forEach((k, v) {
              final key = k.toString();
              if (!validCols.contains(key)) return;
              if (v == null || v is num || v is String || v is Uint8List) {
                clean[key] = v;
              } else {
                clean[key] = v.toString();
              }
            });
            if (clean.isEmpty) continue;
            final rowId = await txn.insert(
              table,
              clean,
              conflictAlgorithm: algo,
            );
            if (rowId > 0) applied++;
          }
          mergedCounts[table] = applied;
        }
      });
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
    return mergedCounts;
  }

  Future<Map<String, int>> getVaultQuickCounts() async {
    final counts = <String, int>{
      'one_min_bars': 0,
      'option_candle_deltas': 0,
      'recorded_chain_snapshots': 0,
      'evaluation_history': 0,
      'trade_orders': 0,
    };
    try {
      final db = await database;
      for (final tbl in counts.keys.toList()) {
        final exists = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [tbl],
        );
        if (exists.isEmpty) continue;
        final r = await db.rawQuery('SELECT COUNT(*) AS cnt FROM $tbl');
        counts[tbl] = (r.first['cnt'] as num?)?.toInt() ?? 0;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
    return counts;
  }

  Future<void> _createIvDailyHistoryTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS iv_daily_history ('
      'index_name TEXT NOT NULL, '
      'ist_date TEXT NOT NULL, '
      'atm_iv_pct REAL NOT NULL, '
      'high_iv_pct REAL NOT NULL, '
      'low_iv_pct REAL NOT NULL, '
      'india_vix REAL DEFAULT 0, '
      'updated_at_ms INTEGER NOT NULL, '
      'PRIMARY KEY (index_name, ist_date)'
      ')',
    );
  }

  /// Stores/updates daily ATM IV snapshot per index for 30-90 day IVP & IVR calculations.
  Future<void> upsertDailyIvSnapshot({
    required String indexName,
    required String istDate,
    required double atmIvPct,
    double indiaVix = 0.0,
    int? updatedAtMs,
  }) async {
    if (indexName.isEmpty || istDate.isEmpty || atmIvPct <= 0 || atmIvPct > 250) return;
    try {
      final db = await database;
      final existing = await db.query(
        'iv_daily_history',
        where: 'index_name = ? AND ist_date = ?',
        whereArgs: [indexName, istDate],
        limit: 1,
      );
      double hi = atmIvPct;
      double lo = atmIvPct;
      if (existing.isNotEmpty) {
        final prevHi = (existing.first['high_iv_pct'] as num?)?.toDouble() ?? atmIvPct;
        final prevLo = (existing.first['low_iv_pct'] as num?)?.toDouble() ?? atmIvPct;
        if (prevHi > hi) hi = prevHi;
        if (prevLo > 0 && prevLo < lo) lo = prevLo;
      }
      await db.insert(
        'iv_daily_history',
        {
          'index_name': indexName,
          'ist_date': istDate,
          'atm_iv_pct': atmIvPct,
          'high_iv_pct': hi,
          'low_iv_pct': lo,
          'india_vix': indiaVix,
          'updated_at_ms': updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  /// Loads up to [limitDays] recent daily ATM IV values (oldest -> newest) for IVP/IVR.
  Future<List<double>> loadRecentDailyIvHistory({
    required String indexName,
    int limitDays = 90,
  }) async {
    try {
      final db = await database;
      final rows = await db.query(
        'iv_daily_history',
        columns: ['atm_iv_pct'],
        where: 'index_name = ?',
        whereArgs: [indexName],
        orderBy: 'ist_date DESC',
        limit: limitDays,
      );
      return rows.reversed
          .map((r) => (r['atm_iv_pct'] as num?)?.toDouble() ?? 0.0)
          .where((v) => v > 0)
          .toList();
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Inserts backfilled 1-minute historical bars WITHOUT overwriting live-recorded bars that carry real OI.
  Future<int> insertHistoricalBarsIfMissing(List<OneMinEnrichedBar> bars) async {
    if (bars.isEmpty) return 0;
    try {
      final db = await database;
      final batch = db.batch();
      for (final b in bars) {
        batch.insert(
          'one_min_bars',
          b.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
      return bars.length;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  /// Inserts backfilled 1-minute option candle deltas WITHOUT overwriting live WebSocket rows.
  Future<int> insertOptionCandleDeltasIfMissing(List<DbRow> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      final batch = db.batch();
      for (final row in rows) {
        batch.insert(
          'option_candle_deltas',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
      return rows.length;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<void> _createStep8IntelligenceTables(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS kronos_predictions ('
      'pred_id TEXT PRIMARY KEY, '
      'index_name TEXT NOT NULL, '
      'timeframe TEXT NOT NULL, '
      'candle_ts_ms INTEGER NOT NULL, '
      'ref_close REAL NOT NULL, '
      'pred_direction TEXT NOT NULL, '
      'pred_close REAL NOT NULL, '
      'raw_confidence REAL NOT NULL, '
      'calibrated_confidence REAL NOT NULL, '
      'regime_tag TEXT NOT NULL, '
      'native_onnx INTEGER DEFAULT 0, '
      'actual_close REAL, '
      'actual_direction TEXT, '
      'hit INTEGER, '
      'abs_error_pts REAL, '
      'brier_score REAL, '
      'scored_at_ms INTEGER'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_kronos_pred_lookup ON kronos_predictions(index_name, timeframe, candle_ts_ms)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pre_spike_features ('
      'feature_id TEXT PRIMARY KEY, '
      'minute_bucket_ms INTEGER NOT NULL, '
      'ist_date TEXT NOT NULL, '
      'index_name TEXT NOT NULL, '
      'expiry TEXT NOT NULL, '
      'strike INTEGER NOT NULL, '
      'option_type TEXT NOT NULL, '
      'contract_id TEXT NOT NULL, '
      'close_prem REAL NOT NULL, '
      'ema6_ema9_gap_pct REAL NOT NULL, '
      'vwap_dist_pct REAL NOT NULL, '
      'closes_above_vwap INTEGER NOT NULL, '
      'vol_ratio REAL NOT NULL, '
      'delta_iv REAL NOT NULL, '
      'bid_ask_imbalance REAL NOT NULL, '
      'greek_delta REAL NOT NULL, '
      'gamma REAL NOT NULL, '
      'range_ratio REAL NOT NULL, '
      'ignition_score REAL NOT NULL, '
      'pre_spike_label INTEGER DEFAULT 0, '
      'future_spike_pts REAL DEFAULT 0, '
      'future_spike_pct REAL DEFAULT 0'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_prespike_lookup ON pre_spike_features(contract_id, minute_bucket_ms)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS institutional_footprints ('
      'footprint_id TEXT PRIMARY KEY, '
      'minute_bucket_ms INTEGER NOT NULL, '
      'ist_date TEXT NOT NULL, '
      'index_name TEXT NOT NULL, '
      'expiry TEXT NOT NULL, '
      'strike INTEGER NOT NULL, '
      'option_type TEXT NOT NULL, '
      'contract_id TEXT NOT NULL, '
      'label TEXT NOT NULL, '
      'price_level REAL NOT NULL, '
      'oi_delta INTEGER NOT NULL, '
      'vol_ratio REAL NOT NULL, '
      'bid_ask_imbalance REAL NOT NULL, '
      'strength_score REAL NOT NULL, '
      'summary TEXT NOT NULL'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_inst_fp_lookup ON institutional_footprints(index_name, minute_bucket_ms)',
    );
  }

  Future<void> upsertKronosPrediction(DbRow row) async {
    try {
      final db = await database;
      await db.insert(
        'kronos_predictions',
        row,
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<List<DbRow>> loadPendingKronosPredictions({
    required String indexName,
    required String timeframe,
    int limit = 60,
  }) async {
    try {
      final db = await database;
      return await db.query(
        'kronos_predictions',
        where: 'index_name = ? AND timeframe = ? AND scored_at_ms IS NULL',
        whereArgs: [indexName, timeframe],
        orderBy: 'candle_ts_ms ASC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<void> markKronosPredictionScored({
    required String predId,
    required double actualClose,
    required String actualDirection,
    required bool hit,
    required double absErrorPts,
    required double brierScore,
    required int scoredAtMs,
  }) async {
    try {
      final db = await database;
      await db.update(
        'kronos_predictions',
        {
          'actual_close': actualClose,
          'actual_direction': actualDirection,
          'hit': hit ? 1 : 0,
          'abs_error_pts': absErrorPts,
          'brier_score': brierScore,
          'scored_at_ms': scoredAtMs,
        },
        where: 'pred_id = ?',
        whereArgs: [predId],
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<List<DbRow>> loadRecentScoredKronosPredictions({int limit = 400}) async {
    try {
      final db = await database;
      return await db.query(
        'kronos_predictions',
        where: 'scored_at_ms IS NOT NULL',
        orderBy: 'candle_ts_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<void> upsertPreSpikeFeature(DbRow row) async {
    try {
      final db = await database;
      await db.insert(
        'pre_spike_features',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<void> markPreSpikeLabelsForWindow({
    required String contractId,
    required List<int> minuteBucketsMs,
    required double futureSpikePts,
    required double futureSpikePct,
  }) async {
    if (contractId.isEmpty || minuteBucketsMs.isEmpty) return;
    try {
      final db = await database;
      final batch = db.batch();
      for (final ts in minuteBucketsMs) {
        batch.update(
          'pre_spike_features',
          {
            'pre_spike_label': 1,
            'future_spike_pts': futureSpikePts,
            'future_spike_pct': futureSpikePct,
          },
          where: 'contract_id = ? AND minute_bucket_ms = ?',
          whereArgs: [contractId, ts],
        );
      }
      await batch.commit(noResult: true);
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<Map<String, int>> loadLabeledPreSpikeStats() async {
    try {
      final db = await database;
      final tot = await db.rawQuery('SELECT COUNT(*) AS c FROM pre_spike_features');
      final pos = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM pre_spike_features WHERE pre_spike_label = 1');
      final fp = await db.rawQuery('SELECT COUNT(*) AS c FROM institutional_footprints');
      return {
        'total_features': (tot.first['c'] as num?)?.toInt() ?? 0,
        'labeled_pre_spikes': (pos.first['c'] as num?)?.toInt() ?? 0,
        'institutional_footprints': (fp.first['c'] as num?)?.toInt() ?? 0,
      };
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {
        'total_features': 0,
        'labeled_pre_spikes': 0,
        'institutional_footprints': 0,
      };
    }
  }

  Future<void> upsertInstitutionalFootprint(DbRow row) async {
    try {
      final db = await database;
      await db.insert(
        'institutional_footprints',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  Future<List<DbRow>> loadRecentInstitutionalFootprints({
    String? indexName,
    int limit = 30,
  }) async {
    try {
      final db = await database;
      return await db.query(
        'institutional_footprints',
        where: indexName != null && indexName.isNotEmpty ? 'index_name = ?' : null,
        whereArgs: indexName != null && indexName.isNotEmpty ? [indexName] : null,
        orderBy: 'minute_bucket_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<void> _createStep9MonthlyInstitutionalTables(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS monthly_expiry_oi_ledger ('
      'row_key TEXT PRIMARY KEY, '
      'ist_date TEXT NOT NULL, '
      'index_name TEXT NOT NULL, '
      'monthly_expiry TEXT NOT NULL, '
      'strike INTEGER NOT NULL, '
      'option_type TEXT NOT NULL, '
      'open_oi_lots INTEGER NOT NULL, '
      'latest_oi_lots INTEGER NOT NULL, '
      'open_ltp REAL NOT NULL, '
      'latest_ltp REAL NOT NULL, '
      'spot_price REAL NOT NULL, '
      'futures_price REAL DEFAULT 0, '
      'updated_at_ms INTEGER NOT NULL'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_monthly_oi_lookup ON monthly_expiry_oi_ledger(index_name, monthly_expiry, ist_date)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS participant_oi_history ('
      'row_key TEXT PRIMARY KEY, '
      'ist_date TEXT NOT NULL, '
      'trading_date_label TEXT NOT NULL, '
      'participant TEXT NOT NULL, '
      'fut_index_long INTEGER NOT NULL, '
      'fut_index_short INTEGER NOT NULL, '
      'opt_call_long INTEGER NOT NULL, '
      'opt_call_short INTEGER NOT NULL, '
      'opt_put_long INTEGER NOT NULL, '
      'opt_put_short INTEGER NOT NULL, '
      'updated_at_ms INTEGER NOT NULL'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_participant_hist_lookup ON participant_oi_history(participant, ist_date)',
    );
  }

  /// Upserts intraday/daily monthly expiry strike OI checkpoint preserving open_oi_lots & open_ltp for the day.
  Future<void> upsertMonthlyExpiryOiSnapshots(List<DbRow> rows) async {
    if (rows.isEmpty) return;
    try {
      final db = await database;
      await db.transaction((txn) async {
        for (final row in rows) {
          final key = (row['row_key'] ?? '').toString();
          if (key.isEmpty) continue;
          final existing = await txn.query(
            'monthly_expiry_oi_ledger',
            columns: ['open_oi_lots', 'open_ltp'],
            where: 'row_key = ?',
            whereArgs: [key],
            limit: 1,
          );
          final toSave = Map<String, Object?>.from(row);
          if (existing.isNotEmpty) {
            final prevOpenOi = (existing.first['open_oi_lots'] as num?)?.toInt() ?? 0;
            final prevOpenLtp = (existing.first['open_ltp'] as num?)?.toDouble() ?? 0.0;
            if (prevOpenOi > 0) toSave['open_oi_lots'] = prevOpenOi;
            if (prevOpenLtp > 0) toSave['open_ltp'] = prevOpenLtp;
          }
          await txn.insert(
            'monthly_expiry_oi_ledger',
            toSave,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  /// Loads recent daily snapshots for [indexName] + [monthlyExpiry] (oldest -> newest).
  Future<List<DbRow>> loadMonthlyExpiryOiHistory({
    required String indexName,
    required String monthlyExpiry,
    int limitRows = 600,
  }) async {
    try {
      final db = await database;
      return await db.query(
        'monthly_expiry_oi_ledger',
        where: 'index_name = ? AND monthly_expiry = ?',
        whereArgs: [indexName, monthlyExpiry],
        orderBy: 'ist_date ASC, strike ASC',
        limit: limitRows,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Persists official NSE Participant-Wise OI rows (FII/DII/Pro/Client) for a trading date.
  Future<void> upsertParticipantOiDayRows(List<DbRow> rows) async {
    if (rows.isEmpty) return;
    try {
      final db = await database;
      final batch = db.batch();
      for (final r in rows) {
        batch.insert(
          'participant_oi_history',
          r,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  /// Loads stored NSE Participant-Wise OI history (oldest -> newest) for monthly cycle tracking.
  Future<List<DbRow>> loadParticipantOiHistory({int maxDays = 25}) async {
    try {
      final db = await database;
      final dates = await db.rawQuery(
        'SELECT DISTINCT ist_date FROM participant_oi_history ORDER BY ist_date DESC LIMIT ?',
        [maxDays],
      );
      if (dates.isEmpty) return const [];
      final oldestDate = (dates.last['ist_date'] ?? '').toString();
      return await db.query(
        'participant_oi_history',
        where: 'ist_date >= ?',
        whereArgs: [oldestDate],
        orderBy: 'ist_date ASC',
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<Set<String>> listStoredParticipantOiDates() async {
    try {
      final db = await database;
      final rows = await db.rawQuery(
        'SELECT DISTINCT ist_date FROM participant_oi_history',
      );
      return rows
          .map((r) => (r['ist_date'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toSet();
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {};
    }
  }

  /// Loads the latest saved 1m & 5m Kronos prediction per index for instant zero-wait app reopen.
  Future<List<DbRow>> loadLatestKronosPredictionsAllIndices() async {
    try {
      final db = await database;
      return await db.rawQuery(
        'SELECT kp.* FROM kronos_predictions kp '
        'INNER JOIN ('
        '  SELECT index_name, timeframe, MAX(candle_ts_ms) AS max_ts '
        '  FROM kronos_predictions GROUP BY index_name, timeframe'
        ') latest '
        'ON kp.index_name = latest.index_name '
        'AND kp.timeframe = latest.timeframe '
        'AND kp.candle_ts_ms = latest.max_ts',
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Loads full Kronos prediction history with optional index, timeframe, directional & hit filters.
  Future<List<DbRow>> loadKronosPredictionHistory({
    String? indexName,
    String? timeframe,
    bool directionalOnly = false,
    bool? hitOnly,
    int limit = 200,
  }) async {
    try {
      final db = await database;
      final whereParts = <String>[];
      final args = <Object>[];
      if (indexName != null && indexName.isNotEmpty) {
        whereParts.add('index_name = ?');
        args.add(indexName);
      }
      if (timeframe != null && timeframe.isNotEmpty) {
        whereParts.add('timeframe = ?');
        args.add(timeframe);
      }
      if (directionalOnly) {
        whereParts.add("pred_direction IN ('BULLISH_BIAS', 'BEARISH_BIAS')");
      }
      if (hitOnly != null) {
        whereParts.add('scored_at_ms IS NOT NULL AND hit = ?');
        args.add(hitOnly ? 1 : 0);
      }
      return await db.query(
        'kronos_predictions',
        where: whereParts.isEmpty ? null : whereParts.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'candle_ts_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Returns all-time Kronos prediction counts (total / scored / pending / directional / neutral).
  Future<Map<String, int>> getKronosLedgerCounts({String? indexName}) async {
    try {
      final db = await database;
      final whereSql = (indexName != null && indexName.isNotEmpty)
          ? 'WHERE index_name = ?'
          : '';
      final args = (indexName != null && indexName.isNotEmpty)
          ? <Object>[indexName]
          : <Object>[];
      final res = await db.rawQuery(
        'SELECT '
        'COUNT(*) AS total, '
        'SUM(CASE WHEN scored_at_ms IS NOT NULL THEN 1 ELSE 0 END) AS scored, '
        'SUM(CASE WHEN scored_at_ms IS NULL THEN 1 ELSE 0 END) AS pending, '
        "SUM(CASE WHEN pred_direction IN ('BULLISH_BIAS','BEARISH_BIAS') THEN 1 ELSE 0 END) AS directional "
        'FROM kronos_predictions $whereSql',
        args,
      );
      if (res.isEmpty) {
        return const {'total': 0, 'scored': 0, 'pending': 0, 'directional': 0};
      }
      final r = res.first;
      return {
        'total': (r['total'] as num?)?.toInt() ?? 0,
        'scored': (r['scored'] as num?)?.toInt() ?? 0,
        'pending': (r['pending'] as num?)?.toInt() ?? 0,
        'directional': (r['directional'] as num?)?.toInt() ?? 0,
      };
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {'total': 0, 'scored': 0, 'pending': 0, 'directional': 0};
    }
  }

  /// Returns the latest stored 1-minute SPOT bar timestamp for [indexName] (0 if none).
  Future<int> getLatestSpotBarTimestampMs(String indexName) async {
    try {
      final db = await database;
      final res = await db.rawQuery(
        "SELECT MAX(timestamp_ms) AS max_ts FROM one_min_bars WHERE index_name = ? AND option_type = 'SPOT'",
        [indexName],
      );
      if (res.isEmpty) return 0;
      return (res.first['max_ts'] as num?)?.toInt() ?? 0;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  /// Returns stored [minTsMs, maxTsMs, count] watermark per contractId from `one_min_bars`
  /// in a single indexed SQL query so backfill & spot catch-up NEVER re-fetch stored candles.
  Future<Map<String, ({int minTsMs, int maxTsMs, int count})>> getBatchContractWatermarks(
    List<String> contractIds,
  ) async {
    final clean = contractIds.where((c) => c.trim().isNotEmpty).toSet().toList();
    if (clean.isEmpty) return const {};
    try {
      final db = await database;
      final out = <String, ({int minTsMs, int maxTsMs, int count})>{};
      // Chunk IN (...) clause safely at 200 items per query
      for (int i = 0; i < clean.length; i += 200) {
        final chunk = clean.sublist(i, i + 200 > clean.length ? clean.length : i + 200);
        final placeholders = List.filled(chunk.length, '?').join(',');
        final rows = await db.rawQuery(
          'SELECT contract_id, MIN(timestamp_ms) AS min_ts, MAX(timestamp_ms) AS max_ts, COUNT(*) AS cnt '
          'FROM one_min_bars WHERE contract_id IN ($placeholders) GROUP BY contract_id',
          chunk,
        );
        for (final r in rows) {
          final cid = (r['contract_id'] ?? '').toString();
          if (cid.isEmpty) continue;
          out[cid] = (
            minTsMs: (r['min_ts'] as num?)?.toInt() ?? 0,
            maxTsMs: (r['max_ts'] as num?)?.toInt() ?? 0,
            count: (r['cnt'] as num?)?.toInt() ?? 0,
          );
        }
      }
      return out;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {};
    }
  }

  /// Loads stored 1-minute SPOT closes in [fromMs, toMs] for [indexName] to align incremental
  /// option candles without re-fetching already stored spot bars from Angel One.
  Future<Map<int, double>> loadSpotClosesInRange({
    required String indexName,
    required int fromMs,
    required int toMs,
  }) async {
    try {
      final db = await database;
      final rows = await db.query(
        'one_min_bars',
        columns: ['timestamp_ms', 'close'],
        where: "index_name = ? AND option_type = 'SPOT' AND timestamp_ms >= ? AND timestamp_ms <= ?",
        whereArgs: [indexName, fromMs, toMs],
      );
      final out = <int, double>{};
      for (final r in rows) {
        final ts = (r['timestamp_ms'] as num?)?.toInt() ?? 0;
        final c = (r['close'] as num?)?.toDouble() ?? 0.0;
        if (ts > 0 && c > 0) {
          out[(ts ~/ 60000) * 60000] = c;
        }
      }
      return out;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {};
    }
  }

  Future<void> _createStep17PatternScorecardTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pattern_forward_scorecard ('
      'event_key TEXT PRIMARY KEY, '
      'source_type TEXT NOT NULL, '
      'pattern_name TEXT NOT NULL, '
      'expected_dir INTEGER NOT NULL, '
      'index_name TEXT NOT NULL, '
      'contract_id TEXT NOT NULL, '
      'strike INTEGER DEFAULT 0, '
      'option_type TEXT DEFAULT "SPOT", '
      'timeframe TEXT NOT NULL, '
      'event_ts_ms INTEGER NOT NULL, '
      'entry_price REAL NOT NULL, '
      'body_share REAL DEFAULT 0, '
      'upper_wick_share REAL DEFAULT 0, '
      'lower_wick_share REAL DEFAULT 0, '
      'context_score REAL DEFAULT 0, '
      'context_note TEXT DEFAULT "", '
      'fwd_5m_price REAL, '
      'fwd_5m_ret_pct REAL, '
      'fwd_5m_net_pct REAL, '
      'fwd_5m_baseline_pct REAL, '
      'fwd_5m_hit INTEGER, '
      'fwd_15m_price REAL, '
      'fwd_15m_ret_pct REAL, '
      'fwd_15m_net_pct REAL, '
      'fwd_15m_baseline_pct REAL, '
      'fwd_15m_hit INTEGER, '
      'scored_at_ms INTEGER'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pfs_lookup ON pattern_forward_scorecard(index_name, source_type, event_ts_ms)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pfs_pending ON pattern_forward_scorecard(fwd_5m_hit, fwd_15m_hit, event_ts_ms)',
    );
  }

  /// Inserts newly detected anomaly / pre-spike / institutional events once (immutable entry price).
  Future<int> insertPatternForwardEventsIfMissing(List<DbRow> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      int inserted = 0;
      await db.transaction((txn) async {
        for (final r in rows) {
          final id = await txn.insert(
            'pattern_forward_scorecard',
            r,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          if (id > 0) inserted++;
        }
      });
      return inserted;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  /// Loads pending scorecard rows whose 5m or 15m forward return has not been scored yet.
  Future<List<DbRow>> loadPendingPatternForwardEvents({
    String? indexName,
    int limit = 160,
  }) async {
    try {
      final db = await database;
      final where = (indexName != null && indexName.isNotEmpty)
          ? 'index_name = ? AND (fwd_5m_hit IS NULL OR fwd_15m_hit IS NULL)'
          : '(fwd_5m_hit IS NULL OR fwd_15m_hit IS NULL)';
      final args = (indexName != null && indexName.isNotEmpty)
          ? <Object>[indexName]
          : null;
      return await db.query(
        'pattern_forward_scorecard',
        where: where,
        whereArgs: args,
        orderBy: 'event_ts_ms ASC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Updates 5m and/or 15m forward return evaluation on a logged scorecard event.
  Future<void> updatePatternForwardScore({
    required String eventKey,
    double? fwd5mPrice,
    double? fwd5mRetPct,
    double? fwd5mNetPct,
    double? fwd5mBaselinePct,
    int? fwd5mHit,
    double? fwd15mPrice,
    double? fwd15mRetPct,
    double? fwd15mNetPct,
    double? fwd15mBaselinePct,
    int? fwd15mHit,
    required int scoredAtMs,
  }) async {
    try {
      final db = await database;
      final vals = <String, Object?>{'scored_at_ms': scoredAtMs};
      if (fwd5mPrice != null) vals['fwd_5m_price'] = fwd5mPrice;
      if (fwd5mRetPct != null) vals['fwd_5m_ret_pct'] = fwd5mRetPct;
      if (fwd5mNetPct != null) vals['fwd_5m_net_pct'] = fwd5mNetPct;
      if (fwd5mBaselinePct != null) vals['fwd_5m_baseline_pct'] = fwd5mBaselinePct;
      if (fwd5mHit != null) vals['fwd_5m_hit'] = fwd5mHit;
      if (fwd15mPrice != null) vals['fwd_15m_price'] = fwd15mPrice;
      if (fwd15mRetPct != null) vals['fwd_15m_ret_pct'] = fwd15mRetPct;
      if (fwd15mNetPct != null) vals['fwd_15m_net_pct'] = fwd15mNetPct;
      if (fwd15mBaselinePct != null) vals['fwd_15m_baseline_pct'] = fwd15mBaselinePct;
      if (fwd15mHit != null) vals['fwd_15m_hit'] = fwd15mHit;
      await db.update(
        'pattern_forward_scorecard',
        vals,
        where: 'event_key = ?',
        whereArgs: [eventKey],
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
    }
  }

  /// Loads logged pattern scorecard events for aggregation & UI inspection (newest first).
  Future<List<DbRow>> loadPatternForwardEvents({
    String? indexName,
    String? sourceType,
    int limit = 500,
  }) async {
    try {
      final db = await database;
      final parts = <String>[];
      final args = <Object>[];
      if (indexName != null && indexName.isNotEmpty) {
        parts.add('index_name = ?');
        args.add(indexName);
      }
      if (sourceType != null && sourceType.isNotEmpty) {
        parts.add('source_type = ?');
        args.add(sourceType);
      }
      return await db.query(
        'pattern_forward_scorecard',
        where: parts.isEmpty ? null : parts.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'event_ts_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Finds the first closed 1m bar close for [contractId] at or after [targetTsMs] (within +3m window).
  Future<double?> findForwardBarClose({
    required String contractId,
    required int targetTsMs,
    int maxWindowMs = 180000,
  }) async {
    if (contractId.isEmpty || targetTsMs <= 0) return null;
    try {
      final db = await database;
      final rows = await db.query(
        'one_min_bars',
        columns: ['close'],
        where: 'contract_id = ? AND timestamp_ms >= ? AND timestamp_ms <= ?',
        whereArgs: [contractId, targetTsMs, targetTsMs + maxWindowMs],
        orderBy: 'timestamp_ms ASC',
        limit: 1,
      );
      if (rows.isEmpty) return null;
      final c = (rows.first['close'] as num?)?.toDouble();
      return (c != null && c > 0) ? c : null;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return null;
    }
  }

  Future<void> _createStep18PreSpikeRadarTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pre_spike_radar_log ('
      'event_key TEXT PRIMARY KEY, '
      'event_type TEXT NOT NULL, '
      'index_name TEXT NOT NULL, '
      'expiry TEXT NOT NULL, '
      'strike INTEGER NOT NULL, '
      'option_type TEXT NOT NULL, '
      'contract_id TEXT NOT NULL, '
      'minute_bucket_ms INTEGER NOT NULL, '
      'price_level REAL NOT NULL, '
      'ignition_score REAL DEFAULT 0, '
      'vol_ratio REAL DEFAULT 0, '
      'delta_iv REAL DEFAULT 0, '
      'oi_delta INTEGER DEFAULT 0, '
      'tag_label TEXT NOT NULL, '
      'geometry_note TEXT DEFAULT "", '
      'created_at_ms INTEGER NOT NULL'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_psrl_lookup ON pre_spike_radar_log(index_name, event_type, minute_bucket_ms DESC)',
    );
  }

  Future<int> insertPreSpikeRadarLogsIfMissing(List<DbRow> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      int inserted = 0;
      await db.transaction((txn) async {
        for (final r in rows) {
          final id = await txn.insert(
            'pre_spike_radar_log',
            r,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          if (id > 0) inserted++;
        }
      });
      return inserted;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<List<DbRow>> loadPreSpikeRadarHistory({
    String? indexName,
    String? eventType,
    int limit = 200,
  }) async {
    try {
      final db = await database;
      final parts = <String>[];
      final args = <Object>[];
      if (indexName != null && indexName.isNotEmpty) {
        parts.add('index_name = ?');
        args.add(indexName);
      }
      if (eventType != null && eventType.isNotEmpty) {
        parts.add('event_type = ?');
        args.add(eventType);
      }
      return await db.query(
        'pre_spike_radar_log',
        where: parts.isEmpty ? null : parts.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'minute_bucket_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  Future<Map<String, int>> getPreSpikeRadarCounts({String? indexName}) async {
    try {
      final db = await database;
      final whereSql =
          (indexName != null && indexName.isNotEmpty) ? 'WHERE index_name = ?' : '';
      final args =
          (indexName != null && indexName.isNotEmpty) ? <Object>[indexName] : <Object>[];
      final rows = await db.rawQuery(
        'SELECT '
        'COUNT(*) AS total, '
        "SUM(CASE WHEN event_type = 'PRE_SPIKE' THEN 1 ELSE 0 END) AS spikes, "
        "SUM(CASE WHEN event_type != 'PRE_SPIKE' THEN 1 ELSE 0 END) AS footprints "
        'FROM pre_spike_radar_log $whereSql',
        args,
      );
      if (rows.isEmpty) return const {'total': 0, 'spikes': 0, 'footprints': 0};
      final r = rows.first;
      return {
        'total': (r['total'] as num?)?.toInt() ?? 0,
        'spikes': (r['spikes'] as num?)?.toInt() ?? 0,
        'footprints': (r['footprints'] as num?)?.toInt() ?? 0,
      };
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const {'total': 0, 'spikes': 0, 'footprints': 0};
    }
  }

  /// Auto-purges raw option data from EXPIRED expiries (`expiry < todayIstDate`) while
  /// 100% preserving SPOT history, ML weights, Kronos ledger, Pre-Spike logs & Scorecard.
  Future<({int barsDeleted, int deltasDeleted, int monthlyDeleted})>
      purgeExpiredOptionsData(String todayIstDate) async {
    if (todayIstDate.trim().length < 10) {
      return (barsDeleted: 0, deltasDeleted: 0, monthlyDeleted: 0);
    }
    final cutoff = todayIstDate.trim().substring(0, 10);
    try {
      final db = await database;
      final barsDel = await db.delete(
        'one_min_bars',
        where: "option_type != 'SPOT' AND expiry != '' AND expiry < ?",
        whereArgs: [cutoff],
      );
      int deltasDel = 0;
      try {
        deltasDel = await db.delete(
          'option_candle_deltas',
          where: "expiry != '' AND expiry < ?",
          whereArgs: [cutoff],
        );
      } catch (_err, _st) {
        AppErrorLogger.record('forever_db', _err, _st);
      }
      int monthlyDel = 0;
      try {
        monthlyDel = await db.delete(
          'monthly_expiry_oi_ledger',
          where: "monthly_expiry != '' AND monthly_expiry < ?",
          whereArgs: [cutoff],
        );
      } catch (_err, _st) {
        AppErrorLogger.record('forever_db', _err, _st);
      }
      if (barsDel + deltasDel + monthlyDel > 0) {
        await db.rawQuery('PRAGMA optimize');
      }
      return (
        barsDeleted: barsDel,
        deltasDeleted: deltasDel,
        monthlyDeleted: monthlyDel,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return (barsDeleted: 0, deltasDeleted: 0, monthlyDeleted: 0);
    }
  }

  /// Post-ML Auto-Cleanup: after Sadhu ML finishes training and persists FP64 weights,
  /// deletes older trained raw option bars strictly before today's IST session start
  /// while keeping ALL SPOT bars and today's live option session bars intact for charts.
  Future<({int barsDeleted, int deltasDeleted})> pruneTrainedOptionHistoryKeepToday({
    required String indexName,
    required String todayIstDate,
  }) async {
    // Pass 1 Hardening: Retention floor & strict IST date guard to prevent accidental data loss
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(todayIstDate)) {
      return (barsDeleted: 0, deltasDeleted: 0);
    }
    final dbCheck = await database;
    final cntRows = await dbCheck.rawQuery(
      "SELECT COUNT(*) AS c FROM one_min_bars WHERE index_name = ? AND option_type IN ('CE', 'PE')",
      [indexName],
    );
    final totalOptBars = ((cntRows.isNotEmpty ? cntRows.first['c'] : 0) as num?)?.toInt() ?? 0;
    if (totalOptBars < 500) {
      return (barsDeleted: 0, deltasDeleted: 0);
    }
    if (indexName.isEmpty || todayIstDate.trim().length < 10) {
      return (barsDeleted: 0, deltasDeleted: 0);
    }
    final cleanDate = todayIstDate.trim().substring(0, 10);
    final parsed = DateTime.tryParse('${cleanDate}T03:30:00Z'); // 09:00 IST today
    if (parsed == null) return (barsDeleted: 0, deltasDeleted: 0);
    final cutoffMs = parsed.millisecondsSinceEpoch;
    try {
      final db = await database;
      final barsDel = await db.delete(
        'one_min_bars',
        where: "index_name = ? AND option_type != 'SPOT' AND timestamp_ms < ?",
        whereArgs: [indexName, cutoffMs],
      );
      int deltasDel = 0;
      try {
        deltasDel = await db.delete(
          'option_candle_deltas',
          where: "index_name = ? AND ist_date != '' AND ist_date < ?",
          whereArgs: [indexName, cleanDate],
        );
      } catch (_err, _st) {
        AppErrorLogger.record('forever_db', _err, _st);
      }
      if (barsDel + deltasDel > 0) {
        await db.rawQuery('PRAGMA optimize');
      }
      return (barsDeleted: barsDel, deltasDeleted: deltasDel);
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return (barsDeleted: 0, deltasDeleted: 0);
    }
  }

  Future<void> _createStep19UnusualFlowTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS unusual_option_flow ('
      'flow_key TEXT PRIMARY KEY, '
      'index_name TEXT NOT NULL, '
      'expiry TEXT NOT NULL, '
      'strike INTEGER NOT NULL, '
      'option_type TEXT NOT NULL, '
      'contract_id TEXT NOT NULL, '
      'timestamp_ms INTEGER NOT NULL, '
      'ltp REAL NOT NULL, '
      'bid REAL, '
      'ask REAL, '
      'vol_delta INTEGER NOT NULL, '
      'lots_traded REAL NOT NULL, '
      'premium_value_inr REAL NOT NULL, '
      'vol_burst_ratio REAL NOT NULL, '
      'oi_delta INTEGER NOT NULL, '
      'aggressor_side TEXT NOT NULL, '
      'position_intent TEXT NOT NULL, '
      'directional_bias TEXT NOT NULL, '
      'is_sweep_burst INTEGER DEFAULT 0, '
      'spot_price REAL DEFAULT 0, '
      'iv_pct REAL DEFAULT 0, '
      'delta_val REAL DEFAULT 0'
      ')',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_uof_lookup ON unusual_option_flow(index_name, timestamp_ms DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_uof_filter ON unusual_option_flow(index_name, directional_bias, is_sweep_burst, timestamp_ms DESC)',
    );
  }

  Future<int> insertUnusualFlowIfMissing(List<DbRow> rows) async {
    if (rows.isEmpty) return 0;
    try {
      final db = await database;
      int inserted = 0;
      await db.transaction((txn) async {
        for (final r in rows) {
          final id = await txn.insert(
            'unusual_option_flow',
            r,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          if (id > 0) inserted++;
        }
      });
      return inserted;
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }

  Future<List<DbRow>> loadUnusualFlowHistory({
    String? indexName,
    String? biasFilter,
    String? intentFilter,
    bool sweepsOnly = false,
    double minPremiumInr = 0.0,
    int limit = 200,
  }) async {
    try {
      final db = await database;
      final parts = <String>[];
      final args = <Object>[];
      if (indexName != null && indexName.isNotEmpty) {
        parts.add('index_name = ?');
        args.add(indexName);
      }
      if (biasFilter != null && biasFilter.isNotEmpty) {
        parts.add('directional_bias = ?');
        args.add(biasFilter);
      }
      if (intentFilter != null && intentFilter.isNotEmpty) {
        parts.add('position_intent = ?');
        args.add(intentFilter);
      }
      if (sweepsOnly) {
        parts.add('is_sweep_burst = 1');
      }
      if (minPremiumInr > 0) {
        parts.add('premium_value_inr >= ?');
        args.add(minPremiumInr);
      }
      return await db.query(
        'unusual_option_flow',
        where: parts.isEmpty ? null : parts.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'timestamp_ms DESC',
        limit: limit,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return const [];
    }
  }

  /// Safely overwrites corrupted live/V=0 SPOT bars with genuine exchange 1-minute SPOT candles
  /// from Angel One `getCandleData` (removes duplicate/corrupted SPOT rows per minute, then inserts cleanly).
  Future<int> upsertExchangeSpotBars(List<OneMinEnrichedBar> bars) async {
    final cleanSpot = bars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList();
    if (cleanSpot.isEmpty) return 0;
    try {
      final db = await database;
      await db.transaction((txn) async {
        for (final b in cleanSpot) {
          final bMs = (b.timestampMs ~/ 60000) * 60000;
          await txn.delete(
            'one_min_bars',
            where: "index_name = ? AND option_type = 'SPOT' AND timestamp_ms >= ? AND timestamp_ms < ?",
            whereArgs: [b.indexName, bMs, bMs + 60000],
          );
        }
      });
      return await insertHistoricalBarsIfMissing(cleanSpot);
    } catch (_err, _st) {
      AppErrorLogger.record('forever_db', _err, _st);
      return 0;
    }
  }
}
