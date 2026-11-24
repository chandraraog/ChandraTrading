from types import SimpleNamespace as NS
from backend.app.bot_manager import BotManager, PositionSnapshotUnavailable


def test_position_snapshot_failure_retries_without_losing_position():
    m=BotManager.__new__(BotManager)
    ss=NS(strategy='timing',paper_position=-1,live_ticket='123',execution=NS(entries_enabled=True))
    m.state=NS(running=True,entries_enabled=True,error=None,strategy_states={'timing':ss})
    m._manual_state=lambda:NS()
    def fail(_):raise PositionSnapshotUnavailable('MT5 position snapshot unavailable; cannot reconcile live trades')
    m._reconcile_live_snapshot=fail
    assert not m._reconcile_cycle_positions()
    assert m.state.running and ss.live_ticket=='123' and ss.paper_position==-1
    assert not m.state.entries_enabled and not ss.execution.entries_enabled
    m._reconcile_live_snapshot=lambda _:None
    assert m._reconcile_cycle_positions()
    assert m.state.error is None
    assert not m.state.entries_enabled
