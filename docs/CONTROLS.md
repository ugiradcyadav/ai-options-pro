# Sadhu AI — Real Controls & Navigation Map

> **PAPER ONLY • NOT INVESTMENT ADVICE**
> Live broker order execution is hard-disabled. No "Approve Live Order" control exists in this build.

## Global Controls & Security Gates (Every Screen)
- **Permanent Top Banner:** Displays `PAPER ONLY • NOT INVESTMENT ADVICE • LIVE ORDERS DISABLED` across every screen, plus a red `FEED DEAD` alert bar with `RETRY` if broker session renewal fails.
- **Biometric / Device-PIN App Lock (`app_lock_gate.dart`):** Locks on cold launch and whenever the app is backgrounded/resumed.
- **First-Run Disclaimer Gate (`disclaimer_screen.dart`):** Requires explicit acknowledgment before entering the terminal.

## Bottom Navigation Tabs (`lib/main.dart`)
1. **Home (`home_screen.dart`):** Live Feed Health chip (`LIVE` / `DELAYED` / `STALE DATA` / `FAILED` — tap for error diagnostics), Global Macro strip, Index grid with sparklines, Minor Intraday & 0-DTE Desk, Measured Regime, Quick Trade Intelligence, NSE Participant OI, Journal Heatmap, ATM ±2 Watchlist, Official Announcements Wire.
2. **Market (`option_chain_screen.dart` + `pulse_flow_screen.dart`):** Index/expiry switcher, Pulse & Flow, Option Chain & OI, IV & Greeks.
3. **Signals (`signals_screen.dart` -> `signal_details_screen.dart`):** Paper trade signal analysis with Fresh-Quote Guard (`STALE DATA` block >5s).
4. **Orders (`positions_screen.dart`):** Paper positions, simulated fills, P&L tracking, manual paper exit. Zero live orders.
5. **More (`settings_screen.dart`):**
   - **Broker Setup (`api_setup_screen.dart`):** Angel One SmartAPI encrypted storage setup, `Remember PIN` (default OFF), Auto-TOTP opt-in, and confirmed **Wipe Credentials** button.
   - **Option Chain Recorder (T9):** Configure 1–5 min snapshot interval for NIFTY 50 & SENSEX ATM ±8 × 3 expiries (SQLite + daily JSONL), capture manual snapshots, and verify replay frames.
   - **Statutory Costs Config (T12):** View `effectiveDate` & `lastVerifiedDate` and edit brokerage/STT/exchange/SEBI/stamp/GST rates via local JSON override without rebuilding.
   - **Backtest (`backtest_screen.dart`)**, **AI Models (`ai_model_lab_screen.dart`)**, and **Database Storage**.
