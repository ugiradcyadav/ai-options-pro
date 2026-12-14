import 'core/background_feed_service.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/ui_haptics.dart';
import 'data/market_data_engine.dart';
import 'data/forever_db.dart';
import 'engine/statutory_cost_service.dart';
import 'engine/strategy_settings.dart';
import 'state/app_state.dart';
import 'ui/screens/app_lock_gate.dart';
import 'ui/screens/disclaimer_screen.dart';
import 'ui/screens/home_screen.dart';
import 'ui/screens/option_chain_screen.dart';
import 'ui/screens/positions_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/signals_screen.dart';
import 'ui/theme/quant_theme.dart';
import 'ui/widgets/paper_only_banner.dart';

final AppState globalAppState = AppState();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: QuantTheme.commandNavy,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: QuantTheme.commandNavy,
    systemNavigationBarIconBrightness: Brightness.light,
  ));

  runApp(const AiOptionsProApp());
  unawaited(_bootstrapOnDevice());
}

Future<void> _bootstrapOnDevice() async {
  try {
    await ForeverDatabase.instance.database;
    await AppLockGate.loadPreference();
    await StatutoryCostService.instance.load();
    await StrategySettingsEngine.instance.load();
    await globalAppState.initialize();
  } catch (e) {
    debugPrint('Background bootstrap note: $e');
  }
}

class AiOptionsProApp extends StatelessWidget {
  const AiOptionsProApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sadhu AI – Quant Options Terminal (Paper Only)',
      debugShowCheckedModeBanner: false,
      theme: QuantTheme.buildTheme(),
      builder: (context, child) {
        return Column(
          children: [
            PaperOnlyGlobalBanner(feedDeadListenable: globalAppState.feedDeadAlertNotifier, onRetryFeed: () => unawaited(globalAppState.retryBrokerSessionNow())),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
      home: AppLockGate(child: _DisclaimerEntryGate(appState: globalAppState)),
    );
  }
}

class _DisclaimerEntryGate extends StatefulWidget {
  final AppState appState;

  const _DisclaimerEntryGate({required this.appState});

  @override
  State<_DisclaimerEntryGate> createState() => _DisclaimerEntryGateState();
}

class _DisclaimerEntryGateState extends State<_DisclaimerEntryGate> {
  bool? _accepted;

  @override
  void initState() {
    super.initState();
    _loadAcceptance();
  }

  Future<void> _loadAcceptance() async {
    final ok = await DisclaimerGateScreen.isAccepted();
    if (!mounted) return;
    setState(() => _accepted = ok);
  }

  @override
  Widget build(BuildContext context) {
    if (_accepted == null) {
      return const Scaffold(
        backgroundColor: QuantTheme.bgMain,
        body: Center(
          child: CircularProgressIndicator(color: QuantTheme.headerNavy),
        ),
      );
    }
    if (_accepted == false) {
      return DisclaimerGateScreen(
        onAccepted: () {
          if (mounted) setState(() => _accepted = true);
        },
      );
    }
    return MainTerminalShell(appState: widget.appState);
  }
}

/// T3: Rebuilds ONLY this tab, ONLY when its subscribed slice(s) actually changed AND the tab is visible.
class _SliceTabScope extends StatefulWidget {
  final Listenable listenable;
  final bool isActive;
  final WidgetBuilder builder;

  const _SliceTabScope({
    required this.listenable,
    required this.isActive,
    required this.builder,
  });

  @override
  State<_SliceTabScope> createState() => _SliceTabScopeState();
}

class _SliceTabScopeState extends State<_SliceTabScope> {
  bool _dirtyWhileHidden = false;

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_onSliceUpdated);
  }

  @override
  void didUpdateWidget(covariant _SliceTabScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_onSliceUpdated);
      widget.listenable.addListener(_onSliceUpdated);
    }
    if (widget.isActive && _dirtyWhileHidden) {
      _dirtyWhileHidden = false;
    }
  }

  void _onSliceUpdated() {
    if (!mounted) return;
    if (widget.isActive) {
      setState(() {});
    } else {
      _dirtyWhileHidden = true;
    }
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onSliceUpdated);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class MainTerminalShell extends StatefulWidget {
  final AppState appState;

  const MainTerminalShell({super.key, required this.appState});

  @override
  State<MainTerminalShell> createState() => _MainTerminalShellState();
}

class _MainTerminalShellState extends State<MainTerminalShell>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  late final AnimationController _tabTransitionController;
  late final Animation<Offset> _tabTransition;
  late final Animation<double> _tabFade;

  late final Listenable _homeSlices;
  late final Listenable _marketSlices;
  late final Listenable _signalSlices;
  late final Listenable _orderSlices;
  late final Listenable _settingsSlices;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabTransitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1,
    );
    final tabCurve = CurvedAnimation(
      parent: _tabTransitionController,
      curve: Curves.easeOutCubic,
    );
    _tabTransition = Tween<Offset>(
      begin: const Offset(0.018, 0),
      end: Offset.zero,
    ).animate(tabCurve);
    _tabFade = CurvedAnimation(
      parent: _tabTransitionController,
      curve: Curves.easeOut,
    );
    final s = widget.appState;
    _homeSlices = Listenable.merge([
      s.quotesVersion,
      s.signalsVersion,
      s.intelVersion,
      s.positionsVersion,
    ]);
    _marketSlices = Listenable.merge([
      s.quotesVersion,
      s.chainVersion,
      s.intelVersion,
    ]);
    _signalSlices = Listenable.merge([
      s.signalsVersion,
      s.quotesVersion,
    ]);
    _orderSlices = Listenable.merge([
      s.positionsVersion,
      s.quotesVersion,
    ]);
    _settingsSlices = s.settingsVersion;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Keep live WebSocket, 1m candle recording & Trailing SL alive when minimized
    if (state == AppLifecycleState.paused) {
      unawaited(BackgroundFeedService.start());
    } else if (state == AppLifecycleState.resumed) {
      MarketDataEngine.instance.ensureLiveOnResume();
    } else if (state == AppLifecycleState.detached) {
      unawaited(BackgroundFeedService.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabTransitionController.dispose();
    widget.appState.pauseRuntime();
    MarketDataEngine.instance.disposeEngine();
    super.dispose();
  }

  void _switchToTab(int idx) {
    UiHaptics.tap();
    final next = idx.clamp(0, 4);
    if (next == _currentIndex) return;
    setState(() => _currentIndex = next);
    _tabTransitionController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QuantTheme.bgMain,
      body: SafeArea(
        child: FadeTransition(
          opacity: _tabFade,
          child: SlideTransition(
            position: _tabTransition,
            child: IndexedStack(
              index: _currentIndex,
              children: [
                _SliceTabScope(
                  listenable: _homeSlices,
                  isActive: _currentIndex == 0,
                  builder: (_) => HomeScreen(
                    appState: widget.appState,
                    onNavigateTab: _switchToTab,
                  ),
                ),
                _SliceTabScope(
                  listenable: _marketSlices,
                  isActive: _currentIndex == 1,
                  builder: (_) => OptionChainScreen(appState: widget.appState),
                ),
                _SliceTabScope(
                  listenable: _signalSlices,
                  isActive: _currentIndex == 2,
                  builder: (_) => SignalsScreen(appState: widget.appState),
                ),
                _SliceTabScope(
                  listenable: _orderSlices,
                  isActive: _currentIndex == 3,
                  builder: (_) => PositionsScreen(appState: widget.appState),
                ),
                _SliceTabScope(
                  listenable: _settingsSlices,
                  isActive: _currentIndex == 4,
                  builder: (_) => SettingsScreen(appState: widget.appState),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: QuantTheme.commandNavy,
          border: Border(top: BorderSide(color: QuantTheme.border, width: 1.0)),
        ),
        child: BottomNavigationBar(
          currentIndex: _currentIndex,
          onTap: _switchToTab,
          type: BottomNavigationBarType.fixed,
          backgroundColor: QuantTheme.commandNavy,
          selectedItemColor: QuantTheme.accentCyan,
          unselectedItemColor: QuantTheme.textSecondary,
          selectedLabelStyle:
              QuantTheme.heading(size: 10, color: QuantTheme.accentCyan),
          unselectedLabelStyle: QuantTheme.label(size: 10),
          selectedIconTheme: const IconThemeData(size: 23),
          unselectedIconTheme: const IconThemeData(size: 20),
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.dashboard_outlined, size: 20),
              activeIcon: Icon(Icons.dashboard, size: 20),
              label: 'Home',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.candlestick_chart_outlined, size: 20),
              activeIcon: Icon(Icons.candlestick_chart, size: 20),
              label: 'Market',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.query_stats_rounded, size: 20),
              activeIcon: Icon(Icons.insights_rounded, size: 20),
              label: 'Signals',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.receipt_long_outlined, size: 20),
              activeIcon: Icon(Icons.receipt_long_rounded, size: 20),
              label: 'Orders',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.grid_view_rounded, size: 20),
              activeIcon: Icon(Icons.apps_rounded, size: 20),
              label: 'More',
            ),
          ],
        ),
      ),
    );
  }
}
