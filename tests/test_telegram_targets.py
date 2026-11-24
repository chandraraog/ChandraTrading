from types import SimpleNamespace as NS
from unittest.mock import Mock
from backend.app import bot_manager as bm


def test_target_alert_opt_in_and_deduplication(tmp_path,monkeypatch):
    monkeypatch.setattr(bm,'HISTORY_FILE',tmp_path/'history.json')
    monkeypatch.setattr(bm,'POB_FILE',tmp_path/'pob.json')
    send=Mock();monkeypatch.setattr(bm,'send_target_alert',send)
    m=bm.BotManager();m.state.session_started_at='session1'
    ss=m.state.strategy_states['strategic']
    ss.session_target_reached=True;ss.session_target_points=10
    ss.target_close_message='Target reached — close pending'
    m.state.telegram_target_alerts=True
    m._notify_completed_targets();send.assert_not_called()
    ss.session_realized_points=-.01
    ss.target_close_message='Target reached — position closed; entries stopped'
    m._notify_completed_targets();m._notify_completed_targets()
    assert send.call_count==1 and 'Session Target: -0.01 / 10.00 points' in send.call_args.args[0]
    assert 'Session Target: -0.01 / 10.00 points' in send.call_args.args[0]
    assert 'Target achieved' not in send.call_args.args[0]
    assert ' | XAUUSD | M1 | PAPER' in send.call_args.args[0]
    restored=bm.BotManager()
    assert restored.state.target_alert_ids==m.state.target_alert_ids
    m.state.session_started_at='session2';m.state.telegram_target_alerts=False
    m._notify_completed_targets();assert send.call_count==1
    m.state.telegram_target_alerts=True;m._notify_completed_targets();assert send.call_count==1
    m.state.strategies=['pob']
    m._pob.data['target_completed']=True
    m._pob.data['events']=[{'action':'CLOSE','trade_id':'pob1'}]
    m._notify_completed_targets();m._notify_completed_targets()
    assert send.call_count==2 and 'T3' in send.call_args.args[0]


def test_compact_success_message(tmp_path,monkeypatch):
    monkeypatch.setattr(bm,'HISTORY_FILE',tmp_path/'history.json')
    monkeypatch.setattr(bm,'POB_FILE',tmp_path/'pob.json')
    send=Mock();monkeypatch.setattr(bm,'send_target_alert',send)
    m=bm.BotManager();m.state.telegram_target_alerts=True
    ss=m.state.strategy_states['strategic']
    ss.session_target_reached=True;ss.session_target_points=.3
    ss.session_realized_points=.4
    ss.timing_high=4003.91;ss.timing_low=4002.06
    ss.session_realized_pnl=.4
    m.state.account={'currency':'USD'}
    ss.target_close_message='Target reached — position closed; entries stopped'
    m._notify_completed_targets()
    assert send.call_args.args[0].startswith('🎯 Target achieved\n')
    assert 'Session Target: 0.40 / 0.30 points' in send.call_args.args[0]

    assert len(send.call_args.args[0].splitlines()) == 4
    assert 'Session P&L' not in send.call_args.args[0]
    assert 'Levels:' not in send.call_args.args[0]
