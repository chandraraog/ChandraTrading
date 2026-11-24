from types import SimpleNamespace as NS
from unittest.mock import Mock

import pytest

from backend.app.bot_manager import BotManager, StrategyState, core


@pytest.fixture
def setup(monkeypatch):
    manager = BotManager.__new__(BotManager)
    manager.state = NS(mode="paper", entries_enabled=True)
    state = StrategyState("magical", NS(entries_enabled=True, magic_number=26081202, virtual_position=0))
    manager._strategy_symbol = lambda name: "XAUUSD.v"
    manager._strategy_lot = lambda name: .01
    manager._sync_live_snapshot = Mock()
    manager._live_positions = Mock(return_value=[])
    manager._paper_open = Mock()
    manager._paper_close = Mock()
    manager._paper_price = Mock(return_value=99)
    tick = NS(bid=99, ask=99.1)
    monkeypatch.setattr(core, "mt5", NS(symbol_info_tick=lambda symbol: tick))
    return manager, state, tick


def bar(manager, state, close, side=None, high=110, low=100):
    manager._process_strategy_bar("magical", state,
        dict(close=close, high=high, low=low),
        NS(new_buy_signal=side == "BUY", new_sell_signal=side == "SELL"))


@pytest.mark.parametrize("reference", ["BUY", "SELL"])
def test_close_then_later_retest_fixed_stop(setup, reference):
    m, s, tick = setup
    sell = reference == "BUY"
    bar(m, s, 105, reference)
    bar(m, s, 105, high=110 if sell else 120, low=90 if sell else 100)
    assert not s.trap_armed
    bar(m, s, 100 if sell else 110)  # Equality is not confirmation.
    assert not s.trap_armed
    bar(m, s, 99 if sell else 111)
    assert s.trap_armed
    tick.bid, tick.ask = ((99, 99.1) if sell else (111, 111.1))
    m._process_trap_tick(s)
    m._paper_open.assert_not_called()
    tick.bid, tick.ask = ((100, 100.1) if sell else (109.9, 110))
    m._process_trap_tick(s)
    m._paper_open.assert_called_once_with(s, "SELL" if sell else "BUY",
        100.0 if sell else 110.0, sl_override=110.0 if sell else 100.0)
    assert s.trap_consumed and not s.trap_armed
    m._process_trap_tick(s)
    assert m._paper_open.call_count == 1


@pytest.mark.parametrize("position,sl,bid,ask", [(1,100,100,100.1),(-1,110,109.9,110)])
def test_sl_touch_without_candle_close(setup, position, sl, bid, ask):
    m,s,tick = setup
    s.paper_position, s.paper_sl = position, sl
    tick.bid, tick.ask = bid,ask
    m._process_trap_tick(s, exits_only=True)
    m._paper_close.assert_called_once_with(s, sl, "FIXED SL HIT")


@pytest.mark.parametrize("position,new_side", [(-1,"BUY"),(1,"SELL")])
def test_signal_exit_no_retest(setup, position, new_side):
    m,s,tick = setup
    s.paper_position=position
    bar(m,s,105,new_side)
    assert s.trap_exit_pending
    m._process_trap_tick(s)
    m._paper_close.assert_called_once_with(s,99,"OPPOSITE SIGNAL CONFIRMED")
    assert not s.trap_exit_pending


def test_live_entry_passes_fixed_sl_and_magic(setup, monkeypatch):
    m,s,tick = setup
    m.state.mode="live"
    bar(m,s,105,"BUY")
    bar(m,s,99)
    m._process_trap_tick(s)
    tick.bid,tick.ask=100,100.1
    opened=Mock(return_value=True)
    monkeypatch.setattr(core,"open_position",opened)
    m._process_trap_tick(s)
    opened.assert_called_once_with("XAUUSD.v","SELL",.01,True,sl=110.0,
        magic_number=26081202,diagnostic={})
    m._sync_live_snapshot.assert_called_once_with(s)


def test_rejected_exit_retries_without_new_signal(setup):
    m,s,tick=setup
    m.state.mode="live"
    s.paper_position=-1
    bar(m,s,105,"BUY")
    m.close_strategy=Mock(return_value={"ok":False,"message":"rejected"})
    m._process_trap_tick(s)
    assert s.trap_exit_pending
    m.close_strategy.return_value={"ok":True}
    m._process_trap_tick(s)
    assert m.close_strategy.call_count==2
    assert not s.trap_exit_pending


def test_no_stale_entry_when_paused_or_target_completed(setup):
    m,s,tick=setup
    bar(m,s,105,"BUY")
    bar(m,s,99)
    m._process_trap_tick(s)
    m.state.entries_enabled=False
    tick.bid,tick.ask=100,100.1
    m._process_trap_tick(s)
    m._paper_open.assert_not_called()
    assert s.trap_last_quote is None
    m.state.entries_enabled=True
    s.session_target_reached=True
    m._process_trap_tick(s)
    m._paper_open.assert_not_called()


@pytest.mark.parametrize("side", ["BUY", "SELL"])
def test_opposite_close_first_invalidates_until_new_signal(setup, side):
    m,s,tick=setup
    bar(m,s,105,side)
    bar(m,s,111 if side == "BUY" else 99,high=112,low=98)
    assert s.trap_invalid
    assert "invalid" in s.trap_message
    bar(m,s,99 if side == "BUY" else 111)
    assert not s.trap_armed
    m._process_trap_tick(s)
    m._paper_open.assert_not_called()
    bar(m,s,105,side)
    assert not s.trap_invalid


@pytest.mark.parametrize("side", ["BUY", "SELL"])
def test_wicks_both_sides_allow_trap_confirmation(setup, side):
    m,s,_=setup
    bar(m,s,105,side)
    bar(m,s,99 if side == "BUY" else 111,high=112,low=98)
    assert not s.trap_invalid and s.trap_armed


@pytest.mark.parametrize("side", ["BUY", "SELL"])
def test_intrabar_break_wick_and_equal_close_do_not_invalidate(setup, side):
    m,s,tick=setup
    bar(m,s,105,side)
    tick.bid=111 if side == "BUY" else 99
    tick.ask=tick.bid+.1
    m._process_trap_tick(s)
    assert not s.trap_invalid
    bar(m,s,105,high=112,low=98)
    assert not s.trap_invalid and not s.trap_armed
    bar(m,s,110 if side == "BUY" else 100,high=112,low=98)
    assert not s.trap_invalid and not s.trap_armed
    bar(m,s,99 if side == "BUY" else 111,high=112,low=98)
    assert s.trap_armed
