"""Daily STC A startup. Run from Task Scheduler; --check makes no changes."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from datetime import datetime
from zoneinfo import ZoneInfo
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
BASE = "http://127.0.0.1:8000/api/trading"
MARKER = ROOT / "data" / "daily_stc_start.json"

def api(path, payload=None):
    req = Request(BASE + path, data=None if payload is None else json.dumps(payload).encode(),
                  headers={"Content-Type":"application/json"})
    with urlopen(req, timeout=30) as response:
        return json.load(response)

def configuration(state):
    cfg = state.get("strategy_settings", {}).get("timing")
    if not cfg:
        raise RuntimeError("Save STC A settings in the dashboard first; no saved STC A configuration exists")
    keys = ("timing_hour", "timing_minute", "timing_end_time", "timing_entry_mode", "telegram_target_alerts")
    result = {key:state[key] for key in keys if key in state}
    result.update(strategies=["timing"], strategy_settings={"timing":cfg}, mode="live",
                  symbol=cfg["symbol"], timeframe=cfg["timeframe"], lot=cfg["lot"],
                  strategy_target_points={"timing":state.get("strategy_target_points",{}).get("timing")})
    return result

def exposure(account, server):
    import MetaTrader5 as mt5
    if not mt5.initialize():raise RuntimeError("MT5 initialization failed")
    try:
        info=mt5.account_info()
        if not info or str(info.login)!=account or info.server!=server:
            raise RuntimeError("MT5 account/server does not match daily automation settings")
        positions=mt5.positions_get();orders=mt5.orders_get()
        if positions is None or orders is None:raise RuntimeError("MT5 exposure query unavailable")
        return bool(positions or orders)
    finally:mt5.shutdown()

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--check",action="store_true")
    parser.add_argument("--account")
    parser.add_argument("--server")
    args=parser.parse_args()
    settings=json.loads((ROOT/"data"/"daily_stc_settings.json").read_text())
    args.account=args.account or str(settings["account"])
    args.server=args.server or settings["server"]
    today=datetime.now(ZoneInfo("Asia/Kolkata")).date().isoformat()
    if MARKER.exists() and json.loads(MARKER.read_text())["date"]==today:
        print("Already handled today; no session reset")
        return
    try:state=api("/status")
    except Exception:
        if args.check:raise RuntimeError("Server not available; check did not start it")
        log=ROOT/"logs";log.mkdir(exist_ok=True)
        env=dict(os.environ, CHANDRA_DAILY_START="1")
        with (log/"daily-server.log").open("ab") as output:
            subprocess.Popen([sys.executable,str(ROOT/"run_server.py")],cwd=ROOT,env=env,
                stdout=output,stderr=subprocess.STDOUT,creationflags=subprocess.CREATE_NO_WINDOW)
        for _ in range(60):
            time.sleep(1)
            try:state=api("/status");break
            except Exception:pass
        else:raise RuntimeError("Server did not become ready")
    config=configuration(state)
    if state.get("restart_recovery_error"):raise RuntimeError(state["restart_recovery_error"])
    if state.get("running") and set(state.get("strategies",[]))!={"timing"}:
        raise RuntimeError("Other strategies are running; daily STC reset skipped")
    has_exposure=exposure(args.account,args.server)
    if args.check:
        print("Configuration valid. Existing exposure:",has_exposure,"No changes made.")
        return
    if has_exposure:
        if not state.get("running") and state.get("restart_recovery_pending") and state.get("mode")=="live":
            api("/start",{})
        elif not state.get("running"):
            raise RuntimeError("Existing broker exposure without recoverable running session; manual review required")
        message="Existing exposure: session retained, no fresh daily reset"
    else:
        if state.get("running"):
            api("/stop-trading",{})
        api("/stop",{})
        if exposure(args.account,args.server):
            raise RuntimeError("Position appeared while stopping; no reset performed. Review and resume existing session")
        api("/configure",config)
        # Mark before start: a timeout must not cause a second reset on rerun.
        MARKER.parent.mkdir(exist_ok=True)
        MARKER.write_text(json.dumps({"date":today,"status":"start requested"}))
        api("/start",{})
        current=api("/status")
        if not current.get("running") or current.get("mode")!="live":
            raise RuntimeError("STC startup not confirmed; inspect dashboard")
        message="Fresh daily STC A session started in LIVE"
    MARKER.parent.mkdir(exist_ok=True)
    MARKER.write_text(json.dumps({"date":today,"status":message}))
    print(message)
    notify(message)

def notify(message):
    sys.path.insert(0,str(ROOT))
    from backend.app.services.telegram_alerts import send_target_alert
    send_target_alert("🕡 Daily STC A startup\n" + message).join(timeout=12)

if __name__=="__main__":
    try:main()
    except Exception as exc:
        print("DAILY START FAILED:",str(exc),flush=True)
        if "--check" not in sys.argv:
            try:notify("Startup failed; check logs/daily-stc.log and the dashboard.")
            except Exception:pass
        sys.exit(1)
