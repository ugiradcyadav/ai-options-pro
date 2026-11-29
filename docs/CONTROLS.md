# Sadhu AI — Real Controls & Navigation Map

> **PAPER ONLY • NOT INVESTMENT ADVICE**
> Live broker order execution is hard-disabled. No "Approve Live Order" control exists in this build.

## Global Controls & Security Gates (Every Screen)
- **Permanent Top Banner:** Displays `PAPER ONLY • NOT INVESTMENT ADVICE • LIVE ORDERS DISABLED` across every screen, plus a red `FEED DEAD` alert bar with `RETRY` if broker session renewal fails.
- **Biometric / Device-PIN App Lock (`app_lock_gate.dart`):** Locks on cold launch and whenever the app is backgrounded/resumed.
- **First-Run Disclaimer Gate (`disclaimer_screen.dart`):** Requires explicit acknowledgment before entering the terminal.

## Bottom Navigation Tabs (`lib/main.dart`)
1. **Home (`home_screen.dart`):** Live Feed Health chip (tap for error diagnostics), Global Macro strip, 2x2 Index grid with sparklines, Minor Intraday & 0-DTE Desk, Measured Regime, Quick Trade Intelligence, NSE Participant OI, Journal Heatmap, ATM ±2 Watchlist, Official Announcements Wire.
2. **Market (`option_chain_screen.dart` + `pulse_flow_screen.dart`):** Index/expiry switcher, Pulse & Flow, Option Chain & OI, IV & Greeks.
3. **Signals (`signals_screen.dart` -> `signal_details_screen.dart`):** Paper trade signal analysis and strike breakdown.
4. **Orders (`positions_screen.dart`):** Paper positions, simulated fills, P&L tracking, manual paper exit. Zero live orders.
5. **More (`settings_screen.dart`):**
   - **Broker Setup (`api_setup_screen.dart`):** Angel One SmartAPI encrypted storage setup, `Remember PIN` (defaults to OFF), Auto-TOTP opt-in, and confirmed **Wipe Credentials** button.
   - **Backtest (`backtest_screen.dart`):** On-device backtest, ML training, Monte Carlo simulations.
   - **AI Models (`ai_model_lab_screen.dart`):** Model diagnostics and calibration metrics.
   - **Storage:** Local SQLite tables and recorded snapshots.
