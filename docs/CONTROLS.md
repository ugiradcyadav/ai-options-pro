# Sadhu AI — Real Controls & Navigation Map

> **PAPER ONLY • NOT INVESTMENT ADVICE**
> Live broker order execution is hard-disabled. No "Approve Live Order" control exists in this build.

## Global Controls (Every Screen)
- **Permanent Top Banner:** Displays `PAPER ONLY • NOT INVESTMENT ADVICE • LIVE ORDERS DISABLED` across every tab, pushed screen, and modal flow.
- **First-Run Disclaimer Gate (`disclaimer_screen.dart`):** Requires explicit acknowledgment before entering the terminal on initial launch.

## Bottom Navigation Tabs (`lib/main.dart`)
1. **Home (`home_screen.dart`):**
   - Pull-to-refresh all intelligence layers (Macro, NSE Participant OI, Constituent Flow, Official News Wire).
   - Index selector grid (`NIFTY 50`, `BANK NIFTY`, `FINNIFTY`, `SENSEX`) with live spot & intraday sparklines.
   - Minor Intraday & 0-DTE Desk (Futures Basis, ATM Straddle, 5-level Order Book Depth Ladder, Heavyweight Drivers, 15m ORB).
   - Measured Regime & Dealer Positioning summary.
   - Quick Trade Intelligence card (taps through to `signal_details_screen.dart`).
   - ATM ±2 Watchlist shortcut to the **Market** tab.
   - Official Announcements Wire (`ALL / HIGH IMPACT / RBI / NSE / BSE`) with copy-link action.

2. **Market (`option_chain_screen.dart` + embedded `pulse_flow_screen.dart`):**
   - Index and expiry switcher.
   - Sub-views inside the Market workspace including **Pulse & Flow** (`pulse_flow_screen.dart`), **Chain & OI**, and **IV & Greeks**.

3. **Signals (`signals_screen.dart` -> `signal_details_screen.dart`):**
   - Displays current paper trade signal analysis and rationale.
   - Tapping a signal opens `signal_details_screen.dart` for full strike, stop-loss, target, and risk breakdown (paper simulation only).

4. **Orders (`positions_screen.dart`):**
   - Paper positions, simulated fills, P&L tracking, and manual paper exit controls.
   - **No live broker order placement.**

5. **More (`settings_screen.dart`):**
   - **Settings / Broker Setup (`api_setup_screen.dart`):** Configure Angel One SmartAPI credentials and session connectivity.
   - **Backtest (`backtest_screen.dart`):** Run on-device backtest, ML training, and Monte Carlo simulations on recorded data.
   - **AI Models (`ai_model_lab_screen.dart`):** Inspect Sadhu AI model diagnostics and calibration metrics.
   - **Storage:** Inspect local SQLite database tables and recorded snapshots.
