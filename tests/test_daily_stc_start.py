import pytest
from tools.daily_stc_start import configuration


def test_missing_stc_is_not_guessed():
    with pytest.raises(RuntimeError,match="Save STC A"):
        configuration({"strategy_settings":{"pob":{}}})


def test_saved_stc_settings_and_target_preserved():
    state={"strategy_settings":{"timing":{"symbol":"XAGUSD","timeframe":"M5","lot":.02}},
           "timing_hour":7,"timing_minute":21,"timing_end_time":"18:00","timing_entry_mode":"direct",
           "strategy_target_points":{"timing":10},"telegram_target_alerts":True}
    result=configuration(state)
    assert result['mode']=='live' and result['strategies']==['timing']
    assert result['symbol']=='XAGUSD' and result['lot']==.02
    assert result['timing_hour']==7 and result['strategy_target_points']=={'timing':10}
