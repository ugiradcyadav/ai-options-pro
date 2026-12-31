import '../data/forever_db.dart';
import 'package:ai_options_pro/core/app_error_logger.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

class BoostedStump {
  final int featureIndex;
  final double threshold;
  final int polarity; // +1 if x >= threshold predicts positive, else -1
  final double weight;

  const BoostedStump({
    required this.featureIndex,
    required this.threshold,
    required this.polarity,
    required this.weight,
  });

  double predictMargin(List<double> x) {
    if (featureIndex < 0 || featureIndex >= x.length) return 0.0;
    final pred = (x[featureIndex] >= threshold ? 1 : -1) * polarity;
    return pred * weight;
  }

  Map<String, dynamic> toJson() => {
        'f': featureIndex,
        't': threshold,
        'p': polarity,
        'w': weight,
      };

  factory BoostedStump.fromJson(Map<String, dynamic> m) => BoostedStump(
        featureIndex: (m['f'] as num).toInt(),
        threshold: (m['t'] as num).toDouble(),
        polarity: (m['p'] as num).toInt(),
        weight: (m['w'] as num).toDouble(),
      );
}

class SadhuMlPrediction {
  final bool isTrained;
  final double calibratedProb; // 0..1 calibrated via Platt scaling
  final double rawMargin;
  final String statusNote;

  const SadhuMlPrediction({
    required this.isTrained,
    required this.calibratedProb,
    required this.rawMargin,
    required this.statusNote,
  });
}

class SadhuMlTrainingReport {
  final bool trained;
  final int trainSamples;
  final int calSamples;
  final int oosSamples;
  bool get isOosStatisticallyReliable => oosSamples >= SadhuMlEngine.minReliableOosSamples;
  final double oosAccuracyPct;
  final double oosBalancedAccPct;
  final double oosPrecisionPct;
  final double oosRecallPct;
  final double positiveRatePct;
  final double oosBrierScore;
  final int stumpCount;
  final String trainedAtIso;
  final String note;

  const SadhuMlTrainingReport({
    required this.trained,
    required this.trainSamples,
    required this.calSamples,
    required this.oosSamples,
    required this.oosAccuracyPct,
    this.oosBalancedAccPct = 0.0,
    this.oosPrecisionPct = 0.0,
    this.oosRecallPct = 0.0,
    this.positiveRatePct = 0.0,
    required this.oosBrierScore,
    required this.stumpCount,
    required this.trainedAtIso,
    required this.note,
  });

  static const untrained = SadhuMlTrainingReport(
    trained: false,
    trainSamples: 0,
    calSamples: 0,
    oosSamples: 0,
    oosAccuracyPct: 0.0,
    oosBalancedAccPct: 0.0,
    oosPrecisionPct: 0.0,
    oosRecallPct: 0.0,
    positiveRatePct: 0.0,
    oosBrierScore: 0.25,
    stumpCount: 0,
    trainedAtIso: '',
    note: 'UNTRAINED — Collecting real per-contract bars (min 40 non-overlapping samples).',
  );
}

/// Sadhu AI Trainable ML Engine:
/// Class-Balanced Boosted Decision Stumps + Purged Embargo Split + Platt Calibration
class SadhuMlEngine {
  static final SadhuMlEngine instance = SadhuMlEngine._();
  SadhuMlEngine._();

  static const int minTotalSamples = 50;
  static const int minOosSamples = 10;
  static const int minReliableOosSamples = 30;
  static const int embargoGap = 5;

  List<BoostedStump> _stumps = [];
  double _plattA = 1.0;
  double _plattB = 0.0;
  SadhuMlTrainingReport lastReport = SadhuMlTrainingReport.untrained;

  bool get isTrained => _stumps.isNotEmpty && lastReport.trained;

  static double _sigmoid(double z) {
    final c = z.clamp(-25.0, 25.0).toDouble();
    return 1.0 / (1.0 + math.exp(-c));
  }

  double _rawScore(List<double> features) {
    double s = 0.0;
    for (final st in _stumps) {
      s += st.predictMargin(features);
    }
    return s;
  }

  /// Stateless inference (safe to call inside backtests without mutating global state)
  SadhuMlPrediction predict(List<double> features) {
    if (!isTrained) {
      return const SadhuMlPrediction(
        isTrained: false,
        calibratedProb: 0.50,
        rawMargin: 0.0,
        statusNote: 'Sadhu ML Untrained — waiting for real dataset.',
      );
    }
    final safeFeatures = features
        .map((v) => v.isFinite ? v : 0.0)
        .toList(growable: false);
    if (safeFeatures.isEmpty) {
      return const SadhuMlPrediction(
        isTrained: false,
        calibratedProb: 0.50,
        rawMargin: 0.0,
        statusNote: 'Invalid empty feature vector.',
      );
    }
    final margin = _rawScore(safeFeatures);
    final prob = _sigmoid(_plattA * margin + _plattB);
    return SadhuMlPrediction(
      isTrained: true,
      calibratedProb: prob,
      rawMargin: margin,
      statusNote:
          'Sadhu ML (${_stumps.length} stumps • BalAcc ${lastReport.oosBalancedAccPct.toStringAsFixed(1)}% • OOS ${lastReport.oosSamples}${lastReport.isOosStatisticallyReliable ? "" : " LOW-N"} • Brier ${lastReport.oosBrierScore.toStringAsFixed(3)})',
    );
  }

  /// Trains class-balanced boosted stumps chronologically with purged embargo + Platt calibration.
  SadhuMlTrainingReport trainOnRealDataset({
    required List<List<double>> features,
    required List<int> labels, // 1 = positive target hit, 0 = otherwise
    int maxRounds = 24,
    double shrinkage = 0.35,
  }) {
    // Pass 2 Hardening: Strict dataset validation (reject NaN/Inf, shape mismatch, invalid labels)
    final rawN = math.min(features.length, labels.length);
    final cleanFeatures = <List<double>>[];
    final cleanLabels = <int>[];
    int? expectedDim;
    for (int i = 0; i < rawN; i++) {
      final row = features[i];
      final lbl = labels[i];
      if (row.isEmpty || (lbl != 0 && lbl != 1)) continue;
      if (expectedDim == null) {
        expectedDim = row.length;
      } else if (row.length != expectedDim) {
        continue;
      }
      if (row.any((v) => !v.isFinite)) continue;
      cleanFeatures.add(row);
      cleanLabels.add(lbl);
    }

    final n = cleanFeatures.length;
    if (n < minTotalSamples) {
      lastReport = SadhuMlTrainingReport(
        trained: false,
        trainSamples: 0,
        calSamples: 0,
        oosSamples: 0,
        oosAccuracyPct: 0.0,
        oosBrierScore: 0.25,
        stumpCount: 0,
        trainedAtIso: '',
        note: 'Need $minTotalSamples clean samples to train Sadhu ML (have $n valid of $rawN).',
      );
      return lastReport;
    }

    // Chronological purged embargo split without silent 2-sample OOS clamping
    final trainEnd = (n * 0.55).floor();
    final calStart = trainEnd + embargoGap;
    final remAfterCalEmbargo = n - calStart - embargoGap;
    final calLen = math.max(5, (remAfterCalEmbargo * 0.35).floor());
    final calEnd = calStart + calLen;
    final oosStart = calEnd + embargoGap;
    final oosCount = n - oosStart;

    if (trainEnd < 24 || calEnd <= calStart + 3 || oosCount < minOosSamples) {
      lastReport = SadhuMlTrainingReport(
        trained: false,
        trainSamples: 0,
        calSamples: 0,
        oosSamples: math.max(0, oosCount),
        oosAccuracyPct: 0.0,
        oosBrierScore: 0.25,
        stumpCount: 0,
        trainedAtIso: '',
        note: 'Insufficient OOS samples (${math.max(0, oosCount)} < $minOosSamples min).',
      );
      return lastReport;
    }

    final xTrain = cleanFeatures.sublist(0, trainEnd);
    final yTrain = cleanLabels.sublist(0, trainEnd);
    final xCal = cleanFeatures.sublist(calStart, calEnd);
    final yCal = cleanLabels.sublist(calStart, calEnd);
    final xOos = cleanFeatures.sublist(oosStart, n);
    final yOos = cleanLabels.sublist(oosStart, n);

    final hasBothClassesTrain = yTrain.contains(1) && yTrain.contains(0);
    if (!hasBothClassesTrain) {
      lastReport = SadhuMlTrainingReport(
        trained: false,
        trainSamples: xTrain.length,
        calSamples: xCal.length,
        oosSamples: xOos.length,
        oosAccuracyPct: 0.0,
        oosBrierScore: 0.25,
        stumpCount: 0,
        trainedAtIso: '',
        note: 'Training window has only 1 class — waiting for balanced market outcomes.',
      );
      return lastReport;
    }

    final numFeat = xTrain.first.length;

    // Inverse-frequency balanced class weights so minority positive spikes get 50% total weight
    int posTrain = 0;
    for (final y in yTrain) {
      if (y == 1) posTrain++;
    }
    final negTrain = yTrain.length - posTrain;
    final sampleW = List<double>.filled(xTrain.length, 1.0 / xTrain.length);
    if (posTrain > 0 && negTrain > 0) {
      final wPos = 0.50 / posTrain;
      final wNeg = 0.50 / negTrain;
      for (int i = 0; i < yTrain.length; i++) {
        sampleW[i] = yTrain[i] == 1 ? wPos : wNeg;
      }
    }

    final learned = <BoostedStump>[];

    for (int round = 0; round < maxRounds; round++) {
      int bestFeat = 0;
      double bestThresh = 0.0;
      int bestPol = 1;
      double bestErr = 1.0;

      for (int f = 0; f < numFeat; f++) {
        final colVals = xTrain.map((r) => r[f]).toList()..sort();
        for (int q = 1; q <= 9; q++) {
          final idx = ((colVals.length - 1) * (q / 10.0)).round();
          final thr = colVals[idx];

          for (final pol in [1, -1]) {
            double err = 0.0;
            for (int i = 0; i < xTrain.length; i++) {
              final pred = ((xTrain[i][f] >= thr ? 1 : -1) * pol) > 0 ? 1 : 0;
              if (pred != yTrain[i]) err += sampleW[i];
            }
            if (err < bestErr) {
              bestErr = err;
              bestFeat = f;
              bestThresh = thr;
              bestPol = pol;
            }
          }
        }
      }

      if (bestErr >= 0.495) break;
      final clippedErr = bestErr.clamp(1e-5, 0.495).toDouble();
      final alpha = shrinkage * 0.5 * math.log((1.0 - clippedErr) / clippedErr);

      final stump = BoostedStump(
        featureIndex: bestFeat,
        threshold: bestThresh,
        polarity: bestPol,
        weight: alpha,
      );
      learned.add(stump);

      double wSum = 0.0;
      for (int i = 0; i < xTrain.length; i++) {
        final ySigned = yTrain[i] == 1 ? 1.0 : -1.0;
        final predSigned =
            ((xTrain[i][bestFeat] >= bestThresh ? 1 : -1) * bestPol).toDouble();
        sampleW[i] *= math.exp(-alpha * ySigned * predSigned);
        wSum += sampleW[i];
      }
      if (wSum > 0) {
        for (int i = 0; i < sampleW.length; i++) {
          sampleW[i] /= wSum;
        }
      }
    }

    if (learned.isEmpty) {
      lastReport = SadhuMlTrainingReport.untrained;
      return lastReport;
    }

    _stumps = learned;

    // Platt scaling calibration on held-out calibration window via L2-regularized GD
    double a = 1.0, b = 0.0;
    final calMargins = xCal.map(_rawScore).toList();
    const lr = 0.08;
    const l2 = 0.02;
    for (int ep = 0; ep < 80; ep++) {
      double gA = 0.0, gB = 0.0;
      for (int i = 0; i < calMargins.length; i++) {
        final p = _sigmoid(a * calMargins[i] + b);
        final diff = p - yCal[i].toDouble();
        gA += diff * calMargins[i];
        gB += diff;
      }
      a -= lr * ((gA / calMargins.length) + l2 * a);
      b -= lr * ((gB / calMargins.length) + l2 * b);
    }
    _plattA = a.clamp(0.1, 5.0).toDouble();
    _plattB = b.clamp(-3.0, 3.0).toDouble();

    // Unclamped OOS Evaluation: Raw Acc + Balanced Acc + Precision + Recall + Brier
    int tp = 0, tn = 0, fp = 0, fn = 0;
    double brierSum = 0.0;
    for (int i = 0; i < xOos.length; i++) {
      final rawM = _rawScore(xOos[i]);
      final p = _sigmoid(_plattA * rawM + _plattB);
      final pred = p >= 0.5 ? 1 : 0;
      final actual = yOos[i];
      if (pred == 1 && actual == 1) {
        tp++;
      } else if (pred == 0 && actual == 0) {
        tn++;
      } else if (pred == 1 && actual == 0) {
        fp++;
      } else {
        fn++;
      }
      final d = p - actual.toDouble();
      brierSum += d * d;
    }

    final accPct = ((tp + tn) / xOos.length) * 100.0;
    final tpr = (tp + fn) > 0 ? (tp / (tp + fn)) : 0.0;
    final tnr = (tn + fp) > 0 ? (tn / (tn + fp)) : 0.0;
    final balAccPct = ((tp + fn) > 0 && (tn + fp) > 0)
        ? (0.5 * (tpr + tnr) * 100.0)
        : accPct;
    final precPct = (tp + fp) > 0 ? ((tp / (tp + fp)) * 100.0) : 0.0;
    final recPct = (tp + fn) > 0 ? (tpr * 100.0) : 0.0;

    int totalPosAll = 0;
    for (int i = 0; i < n; i++) {
      if (labels[i] == 1) totalPosAll++;
    }
    final posRatePct = (totalPosAll / n) * 100.0;
    final brier = brierSum / xOos.length;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    lastReport = SadhuMlTrainingReport(
      trained: true,
      trainSamples: xTrain.length,
      calSamples: xCal.length,
      oosSamples: xOos.length,
      oosAccuracyPct: double.parse(accPct.toStringAsFixed(1)),
      oosBalancedAccPct: double.parse(balAccPct.toStringAsFixed(1)),
      oosPrecisionPct: double.parse(precPct.toStringAsFixed(1)),
      oosRecallPct: double.parse(recPct.toStringAsFixed(1)),
      positiveRatePct: double.parse(posRatePct.toStringAsFixed(1)),
      oosBrierScore: double.parse(brier.toStringAsFixed(4)),
      stumpCount: _stumps.length,
      trainedAtIso: nowIso,
      note:
          'Balanced ${_stumps.length} stumps | BalAcc ${balAccPct.toStringAsFixed(1)}% (Raw ${accPct.toStringAsFixed(1)}%) | Pos ${posRatePct.toStringAsFixed(1)}% | Brier ${brier.toStringAsFixed(3)}',
    );
    return lastReport;
  }

  Future<void> saveModelToDisk() async {
    try {
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: 'sadhu_ml_stumps_v1',
        payloadJson: jsonEncode({
          'trained': lastReport.trained,
          'trainSamples': lastReport.trainSamples,
          'trainedAtIso': lastReport.trainedAtIso,
          'stumpCount': _stumps.length,
          'oosBalancedAccPct': lastReport.oosBalancedAccPct,
          'positiveRatePct': lastReport.positiveRatePct,
          'precision': 'FP64',
        }),
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('sadhu_ml_engine', _err, _st);
    }
    if (!isTrained) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File(join(dir.path, 'sadhu_ml_model_v1.json'));
      await f.writeAsString(jsonEncode({
        'plattA': _plattA,
        'plattB': _plattB,
        'stumps': _stumps.map((s) => s.toJson()).toList(),
        'oosAcc': lastReport.oosAccuracyPct,
        'oosBalAcc': lastReport.oosBalancedAccPct,
        'oosPrec': lastReport.oosPrecisionPct,
        'oosRec': lastReport.oosRecallPct,
        'posRate': lastReport.positiveRatePct,
        'brier': lastReport.oosBrierScore,
        'trainN': lastReport.trainSamples,
        'calN': lastReport.calSamples,
        'oosN': lastReport.oosSamples,
        'trainedAt': lastReport.trainedAtIso,
      }));
    } catch (_err, _st) {
      AppErrorLogger.record('sadhu_ml_engine', _err, _st);
    }
  }

  Future<bool> loadModelFromDisk() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File(join(dir.path, 'sadhu_ml_model_v1.json'));
      if (!await f.exists()) return false;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final rawStumps = m['stumps'] as List? ?? [];
      if (rawStumps.isEmpty) return false;
      _stumps = rawStumps
          .map((e) => BoostedStump.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      _plattA = ((m['plattA'] ?? 1.0) as num).toDouble();
      _plattB = ((m['plattB'] ?? 0.0) as num).toDouble();
      final acc = ((m['oosAcc'] ?? 0.0) as num).toDouble();
      final balAcc = ((m['oosBalAcc'] ?? acc) as num).toDouble();
      final prec = ((m['oosPrec'] ?? 0.0) as num).toDouble();
      final rec = ((m['oosRec'] ?? 0.0) as num).toDouble();
      final posRate = ((m['posRate'] ?? 0.0) as num).toDouble();
      final brier = ((m['brier'] ?? 0.25) as num).toDouble();
      lastReport = SadhuMlTrainingReport(
        trained: true,
        trainSamples: ((m['trainN'] ?? 0) as num).toInt(),
        calSamples: ((m['calN'] ?? 0) as num).toInt(),
        oosSamples: ((m['oosN'] ?? 0) as num).toInt(),
        oosAccuracyPct: acc,
        oosBalancedAccPct: balAcc,
        oosPrecisionPct: prec,
        oosRecallPct: rec,
        positiveRatePct: posRate,
        oosBrierScore: brier,
        stumpCount: _stumps.length,
        trainedAtIso: (m['trainedAt'] ?? '').toString(),
        note:
            'Balanced ${_stumps.length} stumps | BalAcc ${balAcc.toStringAsFixed(1)}% (Raw ${acc.toStringAsFixed(1)}%) | Brier ${brier.toStringAsFixed(3)}',
      );
      return true;
    } catch (_err, _st) {
      AppErrorLogger.record('sadhu_ml_engine', _err, _st);
      return false;
    }
  }
}
