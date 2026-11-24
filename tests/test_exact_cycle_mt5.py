from types import SimpleNamespace as NS
import pandas as pd
import pytest
from tools import exact_cycle_analyzer_mt5 as a


def test_broker_suffix_and_ambiguity(monkeypatch):
    monkeypatch.setattr(a.mt5,'symbols_get',lambda:[NS(name='XAUUSD.v')])
    monkeypatch.setattr(a.mt5,'symbol_select',lambda *args:True)
    assert a.resolve_symbol('XAUUSD')=='XAUUSD.v'
    monkeypatch.setattr(a.mt5,'symbols_get',lambda:[NS(name='XAUUSD.v'),NS(name='XAUUSD.sd')])
    with pytest.raises(ValueError):a.resolve_symbol('XAUUSD')


def test_projection_uses_forex_weekdays():
    df=pd.DataFrame({'datetime':[pd.Timestamp('2026-10-23 23:55')]})
    assert a.future_time_from_bar_index(df,1,'5')==pd.Timestamp('2026-10-26 00:00')
    assert a.build_projections(0,42,63,2)=={'AB':[42,84],'BC':[63,84],'AC':[63,126]}


def test_history_closed_bars_and_utc(monkeypatch):
    start=int(pd.Timestamp('2026-10-01',tz='UTC').timestamp())
    data=[dict(time=start,open=1,high=2,low=.5,close=1.5,tick_volume=10)]
    monkeypatch.setattr(a.mt5,'copy_rates_range',lambda *args:data)
    df=a.fetch_history('XAUUSD.v','2026-10-01','2026-10-01','5')
    assert df.datetime.iloc[0]==pd.Timestamp('2026-10-01')
    assert df.volume.iloc[0]==10
