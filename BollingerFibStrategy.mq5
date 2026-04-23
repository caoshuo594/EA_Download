//+------------------------------------------------------------------+
//|                                        BollingerFibStrategy.mq5  |
//|                              布林带 + 斐波那契回撤 多空策略 EA     |
//|  策略逻辑：                                                        |
//|  1. 检测布林带上下轨角度 ≥ 30°                                     |
//|  2. 绘制大矩形（上下轨之间）及中间水平线                            |
//|  3. 判断连续阳线/阴线形态（2-3根）                                  |
//|  4. 基于斐波那契回撤绘制小矩形                                      |
//|  5. 开仓条件：61.8/38.2 回撤位组合 + 历史高低点判断                 |
//|  6. 止损：最近回撤线；止盈：423.6 或 261.8 回撤线                   |
//+------------------------------------------------------------------+
#property copyright "BollingerFib Strategy EA"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

//--- 输入参数
input group "===== 布林带参数 ====="
input int    BB_Period      = 20;          // 布林带周期
input double BB_Deviation   = 2.0;        // 布林带偏差
input int    BB_Shift       = 0;          // 布林带位移

input group "===== 角度检测参数 ====="
input double MinAngleDeg    = 30.0;       // 最小轨道角度（度）
input int    AngleBars      = 5;          // 计算角度使用的K线数

input group "===== K线形态参数 ====="
input int    LookbackBars   = 10;         // 向前检查K线数量

input group "===== 斐波那契参数 ====="
// 标准斐波那契回撤位
// 0%, 23.6%, 38.2%, 50%, 61.8%, 78.6%, 100%, 161.8%, 261.8%, 423.6%

input group "===== 交易参数 ====="
input double LotSize        = 0.1;        // 手数
input int    Slippage       = 10;         // 滑点（点）
input bool   UseTP261       = false;      // 使用261.8止盈（否则用423.6）
input int    InpMagicNumber = 202401;     // EA魔术数字
input bool   EnableBuy      = true;       // 启用做多
input bool   EnableSell     = true;       // 启用做空

input group "===== 绘图参数 ====="
input bool   DrawObjects    = true;       // 是否绘制图形对象
input color  RectColor      = clrDodgerBlue;   // 大矩形颜色
input color  SmallRectColor = clrOrangeRed;    // 小矩形颜色
input color  MidLineColor   = clrYellow;       // 中间水平线颜色
input color  FibLineColor   = clrLime;         // 斐波那契线颜色

//--- 全局变量
CTrade         trade;
CPositionInfo  posInfo;
int            bbHandle;
double         bbUpper[], bbLower[], bbMiddle[];

// 斐波那契回撤比例
double FibLevels[] = {0.0, 0.236, 0.382, 0.5, 0.618, 0.786, 1.0, 1.618, 2.618, 4.236};

// 对象名称前缀
string ObjPrefix = "BFib_";
int    ObjCounter = 0;

// 上次信号时间
datetime LastSignalTime = 0;

//+------------------------------------------------------------------+
//| 结构体：矩形区域                                                    |
//+------------------------------------------------------------------+
struct RectZone
{
   double   top;
   double   bottom;
   datetime timeStart;
   datetime timeEnd;
   bool     isValid;
};

//+------------------------------------------------------------------+
//| 结构体：交易信号                                                    |
//+------------------------------------------------------------------+
struct TradeSignal
{
   bool     isValid;
   int      direction;     // 1=买, -1=卖
   double   entryPrice;
   double   stopLoss;
   double   takeProfit;
   string   reason;
};

//+------------------------------------------------------------------+
//| Expert initialization function                                     |
//+------------------------------------------------------------------+
int OnInit()
{
   // 初始化布林带指标
   bbHandle = iBands(_Symbol, PERIOD_CURRENT, BB_Period, BB_Shift, BB_Deviation, PRICE_CLOSE);
   if(bbHandle == INVALID_HANDLE)
   {
      Print("错误：无法创建布林带指标句柄");
      return INIT_FAILED;
   }
   
   // 设置交易对象
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints((ulong)Slippage);
   trade.SetTypeFilling(ORDER_FILLING_IOC);
   
   ArraySetAsSeries(bbUpper,  true);
   ArraySetAsSeries(bbLower,  true);
   ArraySetAsSeries(bbMiddle, true);
   
   Print("BollingerFibStrategy EA 初始化成功");
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                   |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(bbHandle != INVALID_HANDLE)
      IndicatorRelease(bbHandle);
   
   // 清除所有绘图对象
   if(DrawObjects)
      ObjectsDeleteAll(0, ObjPrefix);
   
   Print("BollingerFibStrategy EA 已卸载");
}

//+------------------------------------------------------------------+
//| Expert tick function                                               |
//+------------------------------------------------------------------+
void OnTick()
{
   // 仅在新K线形成时处理
   static datetime lastBar = 0;
   datetime curBar = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(curBar == lastBar) return;
   lastBar = curBar;
   
   // 更新布林带数据
   int copied = CopyBuffer(bbHandle, 0, 0, LookbackBars + 10, bbMiddle);
   copied     = CopyBuffer(bbHandle, 1, 0, LookbackBars + 10, bbUpper);
   copied     = CopyBuffer(bbHandle, 2, 0, LookbackBars + 10, bbLower);
   
   if(copied < LookbackBars + 5)
   {
      Print("警告：布林带数据不足");
      return;
   }
   
   // ============================================================
   // 步骤1：检测布林带角度
   // ============================================================
   double upperAngle = CalcAngle(bbUpper, AngleBars);
   double lowerAngle = CalcAngle(bbLower, AngleBars);
   
   // 做空条件：上轨向下（负角度），下轨向下（负角度），绝对值 ≥ 30°
   bool sellAngleOK = (upperAngle <= -MinAngleDeg && lowerAngle <= -MinAngleDeg);
   // 做多条件：上轨向上（正角度），下轨向上（正角度），绝对值 ≥ 30°
   bool buyAngleOK  = (upperAngle >= MinAngleDeg  && lowerAngle >= MinAngleDeg);
   
   if(!sellAngleOK && !buyAngleOK) return;
   
   // ============================================================
   // 步骤2：构建大矩形（布林带上下轨之间）
   // ============================================================
   RectZone bigRect;
   bigRect.isValid   = true;
   bigRect.top       = bbUpper[1];   // 上轨
   bigRect.bottom    = bbLower[1];   // 下轨
   bigRect.timeStart = iTime(_Symbol, PERIOD_CURRENT, AngleBars);
   bigRect.timeEnd   = iTime(_Symbol, PERIOD_CURRENT, 0);
   
   double bigMidLine = (bigRect.top + bigRect.bottom) / 2.0;  // 大矩形中间水平线
   
   // ============================================================
   // 步骤3：检测连续阳线 / 阴线（用于做多/做空判断）
   // ============================================================
   int bullCount = CountConsecutiveBullish(1, 3);   // 最近连续阳线数量
   int bearCount = CountConsecutiveBearish(1, 3);   // 最近连续阴线数量
   
   // ============================================================
   // 做空流程
   // ============================================================
   if(sellAngleOK && EnableSell && bullCount >= 2 && bullCount <= 3)
   {
      // 步骤4（做空）：从大矩形中间水平线拉斐波那契，与大矩形下边缘重合
      // Fib: 0% = bigMidLine, 100% = bigRect.bottom（向下）
      // 38.2% 回撤线 = bigMidLine - 0.382 * (bigMidLine - bigRect.bottom)
      double fibRange_sell = bigMidLine - bigRect.bottom;
      double fib382_sell   = bigMidLine - 0.382 * fibRange_sell;
      
      // 小矩形：38.2% 线（上边） 到 大矩形下边缘（下边）
      RectZone smallRect_sell;
      smallRect_sell.isValid   = true;
      smallRect_sell.top       = fib382_sell;
      smallRect_sell.bottom    = bigRect.bottom;
      smallRect_sell.timeStart = bigRect.timeStart;
      smallRect_sell.timeEnd   = bigRect.timeEnd;
      
      double smallMidLine_sell = (smallRect_sell.top + smallRect_sell.bottom) / 2.0;
      
      // 步骤5（做空）：从小矩形中间水平线拉斐波那契，与大矩形上边缘重合
      // Fib: 0% = smallMidLine_sell, 100% = bigRect.top（向上）
      double fibRange2_sell = bigRect.top - smallMidLine_sell;
      double fib382_sell2   = smallMidLine_sell + 0.382 * fibRange2_sell;
      double fib618_sell2   = smallMidLine_sell + 0.618 * fibRange2_sell;
      double fib2618_sell   = smallMidLine_sell - 2.618 * fibRange2_sell;  // 止盈261.8（延伸）
      double fib4236_sell   = smallMidLine_sell - 4.236 * fibRange2_sell;  // 止盈423.6（延伸）
      
      // 绘制做空区域
      if(DrawObjects)
      {
         DrawSellZones(bigRect, smallRect_sell, bigMidLine, smallMidLine_sell,
                       fib382_sell, fib382_sell2, fib618_sell2, fib2618_sell, fib4236_sell);
      }
      
      // 步骤6（做空）：判断开仓条件
      TradeSignal sellSignal = CheckSellEntry(fib382_sell2, fib618_sell2,
                                               fib2618_sell, fib4236_sell,
                                               bigRect, smallRect_sell);
      
      if(sellSignal.isValid && !HasOpenPosition(-1))
      {
         OpenTrade(sellSignal);
      }
   }
   
   // ============================================================
   // 做多流程
   // ============================================================
   if(buyAngleOK && EnableBuy && bearCount >= 2 && bearCount <= 3)
   {
      // 步骤4（做多）：从大矩形中间水平线拉斐波那契，与大矩形上边缘重合
      // Fib: 0% = bigMidLine, 100% = bigRect.top（向上）
      // 38.2% 回撤线 = bigMidLine + 0.382 * (bigRect.top - bigMidLine)
      double fibRange_buy = bigRect.top - bigMidLine;
      double fib382_buy   = bigMidLine + 0.382 * fibRange_buy;
      
      // 小矩形：大矩形上边缘（上边） 到 38.2% 线（下边）
      RectZone smallRect_buy;
      smallRect_buy.isValid   = true;
      smallRect_buy.top       = bigRect.top;
      smallRect_buy.bottom    = fib382_buy;
      smallRect_buy.timeStart = bigRect.timeStart;
      smallRect_buy.timeEnd   = bigRect.timeEnd;
      
      double smallMidLine_buy = (smallRect_buy.top + smallRect_buy.bottom) / 2.0;
      
      // 步骤5（做多）：从小矩形中间水平线拉斐波那契，与大矩形下边缘重合
      // Fib: 0% = smallMidLine_buy, 100% = bigRect.bottom（向下）
      double fibRange2_buy = smallMidLine_buy - bigRect.bottom;
      double fib382_buy2   = smallMidLine_buy - 0.382 * fibRange2_buy;
      double fib618_buy2   = smallMidLine_buy - 0.618 * fibRange2_buy;
      double fib2618_buy   = smallMidLine_buy + 2.618 * fibRange2_buy;  // 止盈261.8（延伸）
      double fib4236_buy   = smallMidLine_buy + 4.236 * fibRange2_buy;  // 止盈423.6（延伸）
      
      // 绘制做多区域
      if(DrawObjects)
      {
         DrawBuyZones(bigRect, smallRect_buy, bigMidLine, smallMidLine_buy,
                      fib382_buy, fib382_buy2, fib618_buy2, fib2618_buy, fib4236_buy);
      }
      
      // 步骤6（做多）：判断开仓条件
      TradeSignal buySignal = CheckBuyEntry(fib382_buy2, fib618_buy2,
                                             fib2618_buy, fib4236_buy,
                                             bigRect, smallRect_buy);
      
      if(buySignal.isValid && !HasOpenPosition(1))
      {
         OpenTrade(buySignal);
      }
   }
}

//+------------------------------------------------------------------+
//| 计算布林带轨道角度（度）                                            |
//| 正值 = 向上，负值 = 向下                                            |
//+------------------------------------------------------------------+
double CalcAngle(double &band[], int bars)
{
   if(ArraySize(band) < bars + 1) return 0.0;
   
   // 使用最近 bars 根K线的价格变化计算角度
   double priceChange = band[1] - band[bars];
   
   // 将价格差转换为点数
   double pointChange = priceChange / _Point;
   
   // 角度（近似值，基于时间轴比例）
   // 1根K线 = 1个时间单位，使用 atan 转换为角度
   double angle = MathArctan(pointChange / (double)(bars - 1)) * 180.0 / M_PI;
   
   return angle;
}

//+------------------------------------------------------------------+
//| 计算最近连续阳线数量（从 startBar 开始向前检查，最多 maxCount 根）   |
//+------------------------------------------------------------------+
int CountConsecutiveBullish(int startBar, int maxCount)
{
   int count = 0;
   for(int i = startBar; i < startBar + maxCount; i++)
   {
      double open  = iOpen(_Symbol,  PERIOD_CURRENT, i);
      double close = iClose(_Symbol, PERIOD_CURRENT, i);
      if(close > open)
         count++;
      else
         break;
   }
   return count;
}

//+------------------------------------------------------------------+
//| 计算最近连续阴线数量                                               |
//+------------------------------------------------------------------+
int CountConsecutiveBearish(int startBar, int maxCount)
{
   int count = 0;
   for(int i = startBar; i < startBar + maxCount; i++)
   {
      double open  = iOpen(_Symbol,  PERIOD_CURRENT, i);
      double close = iClose(_Symbol, PERIOD_CURRENT, i);
      if(close < open)
         count++;
      else
         break;
   }
   return count;
}

//+------------------------------------------------------------------+
//| 寻找历史高低点                                                     |
//+------------------------------------------------------------------+
void FindRecentHighLow(int lookback, double &highPrice, int &highBar, double &lowPrice, int &lowBar)
{
   highPrice = -DBL_MAX;
   lowPrice  =  DBL_MAX;
   highBar   = -1;
   lowBar    = -1;
   
   for(int i = 1; i <= lookback; i++)
   {
      double h = iHigh(_Symbol,  PERIOD_CURRENT, i);
      double l = iLow(_Symbol,   PERIOD_CURRENT, i);
      
      if(h > highPrice) { highPrice = h; highBar = i; }
      if(l < lowPrice)  { lowPrice  = l; lowBar  = i; }
   }
}

//+------------------------------------------------------------------+
//| 检查做空开仓条件                                                   |
//+------------------------------------------------------------------+
TradeSignal CheckSellEntry(double fib382, double fib618,
                            double tp2618, double tp4236,
                            RectZone &bigRect, RectZone &smallRect)
{
   TradeSignal sig;
   sig.isValid   = false;
   sig.direction = -1;
   
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = _Point;
   
   // 止盈选择
   double tp = UseTP261 ? tp2618 : tp4236;
   
   // ---- 开仓1：最近两根K线都在关键位（61.8 或 38.2）处 ----
   // 情况A：61.8 和 61.8
   // 情况B：38.2 和 38.2
   // 情况C：38.2 和 61.8
   
   double tol = (bigRect.top - bigRect.bottom) * 0.02;  // 2% 容差
   
   double c1 = iClose(_Symbol, PERIOD_CURRENT, 1);  // 上一根收盘
   double c2 = iClose(_Symbol, PERIOD_CURRENT, 2);  // 上上一根收盘
   
   bool c1_at_618 = (MathAbs(c1 - fib618) <= tol);
   bool c1_at_382 = (MathAbs(c1 - fib382) <= tol);
   bool c2_at_618 = (MathAbs(c2 - fib618) <= tol);
   bool c2_at_382 = (MathAbs(c2 - fib382) <= tol);
   
   // 同时要求K线在关键位处收阴
   bool c1_bear = (iClose(_Symbol, PERIOD_CURRENT, 1) < iOpen(_Symbol, PERIOD_CURRENT, 1));
   bool c2_bear = (iClose(_Symbol, PERIOD_CURRENT, 2) < iOpen(_Symbol, PERIOD_CURRENT, 2));
   
   bool entry1A = (c1_at_618 && c2_at_618 && c1_bear && c2_bear);  // 61.8 & 61.8
   bool entry1B = (c1_at_382 && c2_at_382 && c1_bear && c2_bear);  // 38.2 & 38.2
   bool entry1C = (c1_at_382 && c2_at_618 && c1_bear && c2_bear);  // 38.2 & 61.8（注意先后顺序）
   
   if(entry1A || entry1B || entry1C)
   {
      double sl_price = entry1A ? (fib618 + tol * 2) :
                        entry1B ? (fib382 + tol * 2) :
                                  (fib618 + tol * 2);
      
      sig.isValid    = true;
      sig.entryPrice = bid;
      sig.stopLoss   = sl_price;
      sig.takeProfit = tp;
      sig.reason     = entry1A ? "做空开仓1A: 61.8+61.8" :
                       entry1B ? "做空开仓1B: 38.2+38.2" :
                                 "做空开仓1C: 38.2+61.8";
      return sig;
   }
   
   // ---- 开仓2：历史高低点在关键位处 ----
   double highPrice, lowPrice;
   int    highBar,   lowBar;
   FindRecentHighLow(LookbackBars, highPrice, highBar, lowPrice, lowBar);
   
   bool highAt618 = (MathAbs(highPrice - fib618) <= tol * 3);
   bool highAt382 = (MathAbs(highPrice - fib382) <= tol * 3);
   bool lowAt618  = (MathAbs(lowPrice  - fib618) <= tol * 3);
   bool lowAt382  = (MathAbs(lowPrice  - fib382) <= tol * 3);
   
   if(highAt618 || highAt382 || lowAt618 || lowAt382)
   {
      double keyLevel = highAt618 ? fib618 :
                        highAt382 ? fib382 :
                        lowAt618  ? fib618 : fib382;
      
      // 当前价格接近关键位且有做空迹象
      if(bid >= keyLevel - tol && bid <= keyLevel + tol * 2)
      {
         sig.isValid    = true;
         sig.entryPrice = bid;
         sig.stopLoss   = keyLevel + tol * 3;  // 止损：关键位上方
         sig.takeProfit = tp;
         sig.reason     = "做空开仓2: 历史高低点关键位";
         return sig;
      }
   }
   
   return sig;
}

//+------------------------------------------------------------------+
//| 检查做多开仓条件                                                   |
//+------------------------------------------------------------------+
TradeSignal CheckBuyEntry(double fib382, double fib618,
                           double tp2618, double tp4236,
                           RectZone &bigRect, RectZone &smallRect)
{
   TradeSignal sig;
   sig.isValid   = false;
   sig.direction = 1;
   
   double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = _Point;
   
   double tp  = UseTP261 ? tp2618 : tp4236;
   double tol = (bigRect.top - bigRect.bottom) * 0.02;
   
   double c1 = iClose(_Symbol, PERIOD_CURRENT, 1);
   double c2 = iClose(_Symbol, PERIOD_CURRENT, 2);
   
   bool c1_at_618 = (MathAbs(c1 - fib618) <= tol);
   bool c1_at_382 = (MathAbs(c1 - fib382) <= tol);
   bool c2_at_618 = (MathAbs(c2 - fib618) <= tol);
   bool c2_at_382 = (MathAbs(c2 - fib382) <= tol);
   
   bool c1_bull = (iClose(_Symbol, PERIOD_CURRENT, 1) > iOpen(_Symbol, PERIOD_CURRENT, 1));
   bool c2_bull = (iClose(_Symbol, PERIOD_CURRENT, 2) > iOpen(_Symbol, PERIOD_CURRENT, 2));
   
   bool entry1A = (c1_at_618 && c2_at_618 && c1_bull && c2_bull);
   bool entry1B = (c1_at_382 && c2_at_382 && c1_bull && c2_bull);
   bool entry1C = (c1_at_382 && c2_at_618 && c1_bull && c2_bull);
   
   if(entry1A || entry1B || entry1C)
   {
      double sl_price = entry1A ? (fib618 - tol * 2) :
                        entry1B ? (fib382 - tol * 2) :
                                  (fib382 - tol * 2);
      
      sig.isValid    = true;
      sig.entryPrice = ask;
      sig.stopLoss   = sl_price;
      sig.takeProfit = tp;
      sig.reason     = entry1A ? "做多开仓1A: 61.8+61.8" :
                       entry1B ? "做多开仓1B: 38.2+38.2" :
                                 "做多开仓1C: 38.2+61.8";
      return sig;
   }
   
   // ---- 开仓2：历史高低点在关键位处 ----
   double highPrice, lowPrice;
   int    highBar,   lowBar;
   FindRecentHighLow(LookbackBars, highPrice, highBar, lowPrice, lowBar);
   
   bool highAt618 = (MathAbs(highPrice - fib618) <= tol * 3);
   bool highAt382 = (MathAbs(highPrice - fib382) <= tol * 3);
   bool lowAt618  = (MathAbs(lowPrice  - fib618) <= tol * 3);
   bool lowAt382  = (MathAbs(lowPrice  - fib382) <= tol * 3);
   
   if(highAt618 || highAt382 || lowAt618 || lowAt382)
   {
      double keyLevel = lowAt382  ? fib382 :
                        lowAt618  ? fib618 :
                        highAt382 ? fib382 : fib618;
      
      if(ask >= keyLevel - tol * 2 && ask <= keyLevel + tol)
      {
         sig.isValid    = true;
         sig.entryPrice = ask;
         sig.stopLoss   = keyLevel - tol * 3;
         sig.takeProfit = tp;
         sig.reason     = "做多开仓2: 历史高低点关键位";
         return sig;
      }
   }
   
   return sig;
}

//+------------------------------------------------------------------+
//| 执行开仓操作                                                       |
//+------------------------------------------------------------------+
void OpenTrade(TradeSignal &sig)
{
   if(!sig.isValid) return;
   
   // 检查止损止盈的合法性
   double minStop = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   
   bool result = false;
   
   if(sig.direction == 1)  // 做多
   {
      if(sig.stopLoss  >= ask - minStop) sig.stopLoss  = ask - minStop * 2;
      if(sig.takeProfit<= ask + minStop) sig.takeProfit = ask + minStop * 2;
      
      result = trade.Buy(LotSize, _Symbol, ask, sig.stopLoss, sig.takeProfit, sig.reason);
   }
   else if(sig.direction == -1)  // 做空
   {
      if(sig.stopLoss  <= bid + minStop) sig.stopLoss  = bid + minStop * 2;
      if(sig.takeProfit>= bid - minStop) sig.takeProfit = bid - minStop * 2;
      
      result = trade.Sell(LotSize, _Symbol, bid, sig.stopLoss, sig.takeProfit, sig.reason);
   }
   
   if(result)
   {
      PrintFormat("开仓成功 | %s | 方向:%s | 价格:%.5f | 止损:%.5f | 止盈:%.5f",
                  sig.reason,
                  sig.direction == 1 ? "买入" : "卖出",
                  sig.entryPrice, sig.stopLoss, sig.takeProfit);
   }
   else
   {
      PrintFormat("开仓失败 | %s | 错误码:%d", sig.reason, GetLastError());
   }
}

//+------------------------------------------------------------------+
//| 检查是否已有同方向持仓                                              |
//+------------------------------------------------------------------+
bool HasOpenPosition(int direction)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
         {
            if(direction == 1  && posInfo.PositionType() == POSITION_TYPE_BUY)  return true;
            if(direction == -1 && posInfo.PositionType() == POSITION_TYPE_SELL) return true;
         }
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| 绘制做空区域的所有图形对象                                          |
//+------------------------------------------------------------------+
void DrawSellZones(RectZone &bigRect, RectZone &smallRect,
                   double bigMid, double smallMid,
                   double fib382_1, double fib382_2, double fib618_2,
                   double tp2618, double tp4236)
{
   string suffix = IntegerToString(ObjCounter++);
   
   // 大矩形
   DrawRect(ObjPrefix + "BigRect_S_" + suffix,
            bigRect.timeStart, bigRect.top,
            bigRect.timeEnd,   bigRect.bottom,
            RectColor, 1);
   
   // 大矩形中间水平线
   DrawHLine(ObjPrefix + "BigMid_S_" + suffix, bigMid, MidLineColor, 1, STYLE_DASH);
   
   // 小矩形（38.2%线 到 大矩形下边缘）
   DrawRect(ObjPrefix + "SmallRect_S_" + suffix,
            smallRect.timeStart, smallRect.top,
            smallRect.timeEnd,   smallRect.bottom,
            SmallRectColor, 1);
   
   // 小矩形中间水平线
   DrawHLine(ObjPrefix + "SmallMid_S_" + suffix, smallMid, MidLineColor, 2, STYLE_DASH);
   
   // 斐波那契关键位
   DrawHLine(ObjPrefix + "Fib382_1_S_" + suffix, fib382_1, FibLineColor, 1, STYLE_DOT);
   DrawHLine(ObjPrefix + "Fib382_2_S_" + suffix, fib382_2, FibLineColor, 2, STYLE_SOLID);
   DrawHLine(ObjPrefix + "Fib618_2_S_" + suffix, fib618_2, clrMagenta,   2, STYLE_SOLID);
   DrawHLine(ObjPrefix + "TP2618_S_"   + suffix, tp2618,   clrRed,       1, STYLE_DOT);
   DrawHLine(ObjPrefix + "TP4236_S_"   + suffix, tp4236,   clrDarkRed,   1, STYLE_DOT);
   
   // 添加标签
   DrawLabel(ObjPrefix + "Lbl382_S_"  + suffix, fib382_2, "38.2%", FibLineColor);
   DrawLabel(ObjPrefix + "Lbl618_S_"  + suffix, fib618_2, "61.8%", clrMagenta);
   DrawLabel(ObjPrefix + "LblTP261_S_"+ suffix, tp2618,   "TP 261.8%", clrRed);
   DrawLabel(ObjPrefix + "LblTP423_S_"+ suffix, tp4236,   "TP 423.6%", clrDarkRed);
}

//+------------------------------------------------------------------+
//| 绘制做多区域的所有图形对象                                          |
//+------------------------------------------------------------------+
void DrawBuyZones(RectZone &bigRect, RectZone &smallRect,
                  double bigMid, double smallMid,
                  double fib382_1, double fib382_2, double fib618_2,
                  double tp2618, double tp4236)
{
   string suffix = IntegerToString(ObjCounter++);
   
   // 大矩形
   DrawRect(ObjPrefix + "BigRect_B_" + suffix,
            bigRect.timeStart, bigRect.top,
            bigRect.timeEnd,   bigRect.bottom,
            RectColor, 1);
   
   // 大矩形中间水平线
   DrawHLine(ObjPrefix + "BigMid_B_" + suffix, bigMid, MidLineColor, 1, STYLE_DASH);
   
   // 小矩形（大矩形上边缘 到 38.2%线）
   DrawRect(ObjPrefix + "SmallRect_B_" + suffix,
            smallRect.timeStart, smallRect.top,
            smallRect.timeEnd,   smallRect.bottom,
            SmallRectColor, 1);
   
   // 小矩形中间水平线
   DrawHLine(ObjPrefix + "SmallMid_B_" + suffix, smallMid, MidLineColor, 2, STYLE_DASH);
   
   // 斐波那契关键位
   DrawHLine(ObjPrefix + "Fib382_1_B_" + suffix, fib382_1, FibLineColor, 1, STYLE_DOT);
   DrawHLine(ObjPrefix + "Fib382_2_B_" + suffix, fib382_2, FibLineColor, 2, STYLE_SOLID);
   DrawHLine(ObjPrefix + "Fib618_2_B_" + suffix, fib618_2, clrMagenta,   2, STYLE_SOLID);
   DrawHLine(ObjPrefix + "TP2618_B_"   + suffix, tp2618,   clrLime,      1, STYLE_DOT);
   DrawHLine(ObjPrefix + "TP4236_B_"   + suffix, tp4236,   clrGreen,     1, STYLE_DOT);
   
   // 标签
   DrawLabel(ObjPrefix + "Lbl382_B_"  + suffix, fib382_2, "38.2%", FibLineColor);
   DrawLabel(ObjPrefix + "Lbl618_B_"  + suffix, fib618_2, "61.8%", clrMagenta);
   DrawLabel(ObjPrefix + "LblTP261_B_"+ suffix, tp2618,   "TP 261.8%", clrLime);
   DrawLabel(ObjPrefix + "LblTP423_B_"+ suffix, tp4236,   "TP 423.6%", clrGreen);
}

//+------------------------------------------------------------------+
//| 绘制矩形辅助函数                                                   |
//+------------------------------------------------------------------+
void DrawRect(string name, datetime t1, double p1, datetime t2, double p2,
              color clr, int width)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);
   
   ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, p1, t2, p2);
   ObjectSetInteger(0, name, OBJPROP_COLOR,   clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH,   width);
   ObjectSetInteger(0, name, OBJPROP_FILL,    false);
   ObjectSetInteger(0, name, OBJPROP_BACK,    true);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| 绘制水平线辅助函数                                                 |
//+------------------------------------------------------------------+
void DrawHLine(string name, double price, color clr, int width, ENUM_LINE_STYLE style)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);
   
   ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH,      width);
   ObjectSetInteger(0, name, OBJPROP_STYLE,      style);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| 绘制文本标签辅助函数                                               |
//+------------------------------------------------------------------+
void DrawLabel(string name, double price, string text, color clr)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);
   
   datetime t = iTime(_Symbol, PERIOD_CURRENT, 0);
   ObjectCreate(0, name, OBJ_TEXT, 0, t, price);
   ObjectSetString(0,  name, OBJPROP_TEXT,      text);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   8);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| 在图表注释栏显示EA状态                                             |
//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   // 可扩展：响应图表事件
}
//+------------------------------------------------------------------+