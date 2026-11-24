from types import SimpleNamespace as NS
import pytest
from backend.app.bot_manager import BotManager,StrategyState
from backend.app.services.pob_execution import POBExecution

@pytest.mark.parametrize('name',['timing','timing2'])
@pytest.mark.parametrize('width,limit,blocked',[(9.99,10,False),(10,10,True),(10.01,10,True),(12,0,False),(5,5,True)])
def test_stc_limit(name,width,limit,blocked):
    m=BotManager.__new__(BotManager)
    m.state=NS(strategy_settings={name:{'max_candle_range':limit}})
    ss=StrategyState(name,NS());ss.timing_high=100+width;ss.timing_low=100
    ss.paper_position=1
    assert m._timing_range_blocked(ss)==blocked
    assert ss.paper_position==1
    if blocked: assert 'Candle skipped' in ss.timing_entry_message

@pytest.mark.parametrize('width,limit,blocked',[(9.99,10,False),(10,10,True),(11,10,True),(11,0,False)])
def test_pob_entry_guard(width,limit,blocked):
    e=POBExecution.__new__(POBExecution)
    e.data={'config':{'strategy_settings':{'pob':{'max_candle_range':limit}}},'target_completed':False}
    e.strategy=NS(levels={'high':100+width,'low':100})
    assert e.range_blocked()==blocked
    if blocked:e.enter(None,None,None) # Stops before inspecting or submitting an order.
