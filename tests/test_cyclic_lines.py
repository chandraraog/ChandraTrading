from datetime import datetime, timedelta, timezone
from types import SimpleNamespace as NS
from unittest.mock import Mock
import pandas as pd
import pytest
from backend.app import bot_manager as bm
from backend.app.strategies.cyclic_lines import cycle_reference, origin_distance
from test_strategy_settings import make, config


ORIGIN = datetime(2026, 11, 6)


def frame(index, close=105):
    rows = [dict(time=ORIGIN+timedelta(minutes=3*i), high=110, low=100, close=105) for i in range(index+1)]
    rows[-1]['close'] = close
    return pd.DataFrame(rows)


def test_exact_count_zero_and_missing_bars():
    assert cycle_reference(frame(143), ORIGIN,144) == (None,143)
    ref, index = cycle_reference(frame(144),ORIGIN,144)
    assert ref['number']==1 and ref['time']==str(ORIGIN+timedelta(minutes=432))
    data=frame(289).drop(index=20)
    ref,index=cycle_reference(data,ORIGIN,144)
    assert index==288 and ref['number']==2
    assert ref['time']==str(ORIGIN+timedelta(minutes=3*289))
    assert cycle_reference(frame(150).iloc[1:],ORIGIN,144)==(None,None)


def test_ab_uses_actual_bars_not_elapsed_time():
    data=frame(145).drop(index=20)
    assert origin_distance(data,ORIGIN,ORIGIN+timedelta(minutes=435))==144
    assert origin_distance(data,ORIGIN,ORIGIN+timedelta(minutes=434)) is None
    assert origin_distance(data,ORIGIN+timedelta(minutes=435),ORIGIN) is None


@pytest.fixture
def setup(tmp_path,monkeypatch):
    m=make(tmp_path,monkeypatch)
    config(m,{'cyclic':{'symbol':'XAUUSD','timeframe':'M3','lot':.03,'cycle_a':'2026-11-06T00:00','cycle_b':'2026-11-06T07:12','cycle_end':'23:00'}})
    s=m.state.strategy_states['cyclic']
    tick=NS(bid=111,ask=111.1)
    clock=[ORIGIN+timedelta(hours=8)]
    mt5=NS(symbol_info_tick=lambda _:tick,copy_rates_from_pos=lambda *a:[{'time':int(clock[0].replace(tzinfo=timezone.utc).timestamp())}],TIMEFRAME_M1=1)
    monkeypatch.setattr(bm.core,'mt5',mt5)
    monkeypatch.setattr(bm.core,'timeframe_to_mt5',lambda tf:1)
    m._record=Mock()
    m._mt5_chart_log_time=lambda:'2026-11-06T08:00:00'
    m._paper_price=lambda side,name:tick.ask if side=='BUY' else tick.bid
    return m,s,tick,clock


@pytest.mark.parametrize('side',[1,-1])
def test_entry_only_after_close_and_fresh_retest(setup,side):
    m,s,tick,_=setup
    m._process_cyclic(s,frame(144))
    assert not s.paper_position
    tick.bid,tick.ask=(111,111.1) if side==1 else (99,99.1)
    data=frame(145,111 if side==1 else 99)
    m._process_cyclic(s,data)
    assert s.cyclic['armed']==side and not s.paper_position
    tick.bid,tick.ask=(109.9,110) if side==1 else (100,100.1)
    m._process_cyclic(s,data)
    assert s.paper_position==side
    assert s.paper_sl==(100 if side==1 else 110)
    assert m._record.call_count==1
    m._process_cyclic(s,data)
    assert m._record.call_count==1


@pytest.mark.parametrize('side',[1,-1])
def test_rollover_keeps_trade_then_updates_sl_without_duplicate(setup,side):
    m,s,tick,clock=setup
    m._paper_open(s,'BUY' if side==1 else 'SELL',105,sl_override=90 if side==1 else 120)
    m._process_cyclic(s,frame(144))
    clock[0]=ORIGIN+timedelta(hours=16)
    data=frame(288)
    data.loc[288,['high','low']]=[112,102]
    m._process_cyclic(s,data)
    assert s.paper_sl==(90 if side==1 else 120)
    assert s.paper_position==side
    data=pd.concat([data,pd.DataFrame([dict(time=ORIGIN+timedelta(minutes=867),high=114,low=100,close=113 if side==1 else 101)])],ignore_index=True)
    tick.bid,tick.ask=(113,113.1) if side==1 else (101,101.1)
    m._process_cyclic(s,data)
    assert s.paper_sl==(90 if side==1 else 120)
    tick.bid,tick.ask=(111.9,112) if side==1 else (102,102.1)
    m._process_cyclic(s,data)
    assert s.paper_sl==(102 if side==1 else 112)
    assert m._record.call_count==1


@pytest.mark.parametrize('position',[1,-1])
def test_opposite_close_then_retest_reverses(setup,position):
    m,s,tick,_=setup
    m._paper_open(s,'BUY' if position==1 else 'SELL',105,sl_override=90 if position==1 else 120)
    m._process_cyclic(s,frame(144))
    tick.bid,tick.ask=(99,99.1) if position==1 else (111,111.1)
    data=frame(145,99 if position==1 else 111)
    m._process_cyclic(s,data)
    assert s.paper_position==0
    tick.bid,tick.ask=(100,100.1) if position==1 else (109.9,110)
    m._process_cyclic(s,data)
    assert s.paper_position==-position
    assert m._record.call_count==3


def test_end_closes_midcycle_and_blocks_entries(setup):
    m,s,tick,clock=setup
    m._paper_open(s,'BUY',105,sl_override=100)
    m._process_cyclic(s,frame(144))
    clock[0]=ORIGIN+timedelta(hours=23)
    m._process_cyclic(s)
    assert not s.paper_position and s.cyclic['ended']
    assert 'Session end' in s.cyclic['message']
    m._process_cyclic(s,frame(450,111))
    assert not s.paper_position


def test_end_close_retry_without_clock(setup,monkeypatch):
    m,s,tick,clock=setup
    m.state.mode='live'
    m._live_positions=Mock(return_value=[])
    m.close_strategy=Mock(return_value={'ok':False,'message':'rejected'})
    s.cyclic.update(end_pending=True)
    m._process_cyclic(s)
    assert s.cyclic['end_pending']
    m.close_strategy.return_value={'ok':True}
    monkeypatch.setattr(bm.core.mt5,'copy_rates_from_pos',lambda *a:None)
    m._process_cyclic(s)
    assert not s.cyclic['end_pending']
    assert m.close_strategy.call_count==2


def test_live_sl_update_keeps_tp_and_retries(setup,monkeypatch):
    m,s,tick,_=setup
    m.state.mode='live'
    m._live_positions=lambda magic:[NS(ticket=123,tp=130)]
    m._sync_live_snapshot=Mock()
    monkeypatch.setattr(bm.core,'ensure_symbol',lambda symbol:NS(digits=2))
    bm.core.mt5.TRADE_ACTION_SLTP=6
    bm.core.mt5.TRADE_RETCODE_DONE=10009
    bm.core.mt5.order_send=Mock(return_value=NS(retcode=10006,comment='rejected'))
    assert not m._cyclic_update_sl(s,102)
    bm.core.mt5.order_send.return_value=NS(retcode=10009)
    assert m._cyclic_update_sl(s,102)
    req=bm.core.mt5.order_send.call_args.args[0]
    assert req['sl']==102 and req['tp']==130 and req['position']==123 and req['magic']==26081207


def test_settings_validation_and_roundtrip(setup):
    m,s,_,_=setup
    assert s.execution.magic_number==26081207
    assert m.state.strategy_target_points['cyclic'] is None
    with pytest.raises(ValueError,match='not a points target'):
        config(m,{'cyclic':{}},strategy_target_points={'cyclic':10})
    with pytest.raises(ValueError,match='date/time'):
        config(m,{'cyclic':{'cycle_a':'bad'}})
    with pytest.raises(ValueError,match='after A'):
        config(m,{'cyclic':{'cycle_a':'2026-11-06T08:00','cycle_b':'2026-11-06T07:00'}})
    m._restart_pending=True
    s.cyclic.update(armed=1,quote=111,number=2)
    m._save_runtime()
    restored=bm.BotManager()
    assert restored.state.strategy_settings['cyclic']['cycle_b']=='2026-11-06T07:12'
    assert restored.state.strategy_states['cyclic'].cyclic['armed']==1
    assert restored.state.strategy_states['cyclic'].cyclic['quote'] is None


def test_daily_cutoff_resets_day_but_not_ab_anchor(setup):
    m,s,tick,clock=setup
    m._process_cyclic(s,frame(144))
    clock[0]=ORIGIN+timedelta(hours=23)
    m._process_cyclic(s)
    assert s.cyclic['ended']
    clock[0]=ORIGIN+timedelta(days=1,minutes=3)
    m._process_cyclic(s,frame(480))
    assert not s.cyclic.get('ended')
    assert s.cyclic['origin']==ORIGIN.isoformat()
    assert s.cyclic['number']==3 and s.cyclic['interval']==144


def test_future_or_missing_b_never_enters(setup):
    m,s,tick,_=setup
    m._process_cyclic(s,frame(143,111))
    assert not s.paper_position and 'exact completed A and B' in s.cyclic['message']


def test_rejected_reversal_blocks_opposite_entry_until_flat(setup):
    m,s,tick,_=setup
    m.state.mode='live'
    s.paper_position=1
    m._process_cyclic(s,frame(144))
    m.close_strategy=Mock(return_value={'ok':False,'message':'rejected'})
    m._live_positions=Mock(return_value=[NS(ticket=1)])
    tick.bid,tick.ask=99,99.1
    m._process_cyclic(s,frame(145,99))
    assert s.cyclic['exit_pending']
    tick.bid,tick.ask=100,100.1
    m._process_cyclic(s,frame(145,99))
    assert s.cyclic['exit_pending'] and s.paper_position==1
    assert m.close_strategy.call_count==2


def test_live_entry_uses_cyclic_magic_and_fixed_sl(setup,monkeypatch):
    m,s,tick,_=setup
    m.state.mode='live'
    m._live_positions=Mock(return_value=[])
    m._sync_live_snapshot=Mock()
    opened=Mock(return_value=True)
    monkeypatch.setattr(bm.core,'open_position',opened)
    data=frame(145,111)
    m._process_cyclic(s,data)
    tick.bid,tick.ask=109.9,110
    m._process_cyclic(s,data)
    opened.assert_called_once_with('XAUUSD','BUY',.03,True,sl=100,
        magic_number=26081207,diagnostic={})
