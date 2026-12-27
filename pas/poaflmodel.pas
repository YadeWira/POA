{ The model for FLAC frames (see poaflac): context mixing over binary
  decisions, coded with the arithmetic coder of poacm.

  It is a TFlHook. While a frame is read (Coder.Encoding = False) each
  field and residual is encoded here; while it is written back each is
  decoded here and handed to the writer.

  A field is coded bit by bit from the top, in the context of its element,
  its channel, the same field in the frame before and the field before it.

  A residual is coded as the bit length of its magnitude, through a mixer
  of 8 contexts (the partition's Rice parameter, the lengths of the
  residuals before it, a running average of their magnitudes, the
  predictor, the other channel's residual at the same sample), then the
  two bits below the top one with a small adaptive model, the rest at even
  odds, and its sign.

  Format 5 (New): the residuals through poacore.c's poa_fl5_res instead,
  a model with fewer decisions, described there. }
unit poaflmodel;

{$I poa.inc}
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses SysUtils, poacm, poasysmem, poaflac, poaflpred;

const
  FM_INPUTS = 8;
  FM_MAXBLOCK = 65536;
  FM_HIST_BITS = 22;            { the residuals kept for the match model }
  FM_HASH_BITS = 20;
  FM_MATCH_MIN = 6;             { residuals a match starts from }
  FM5_IN = 5;                   { format 5: contexts of a residual's decisions }
  FM5_TAB = 1 shl 18;
  FM5_FIELD_BITS = 16;          { and the fields' tables: a few of them a frame }

type
  { poacore.c's FlCore, the same layout }
  TFlCore = record
    Ps: PFpState;
    R0: PLongInt;
    Ema, Ema2: PInt64;
    Hn1, Hn2, Hn3, LastSign: PLongInt;
    Other: PByte;
    MantP, SignP, MBitP, MSignP: PWord;
    Hist: PLongInt;
    HashPos: PLongWord;
    HPos, MatchPtr: LongWord;
    MatchLen, Shift: LongInt;
    Ch, Assign, SubKind, PredOrder, RiceK, EscBits, Pos: LongInt;
    PCh, PNChan, PBs: LongInt;
    Bad: LongInt;
  end;

  { poacore.c's Fl5Core, the same layout }
  TFl5Core = record
    Rate: PLongInt;
    Stretch, Squash: PSmallInt;
    T: array[0..FM5_IN - 1] of PLongWord;
    W: PLongInt;
    Mant: PWord;
  end;

  TFlModel = class(TFlHook)
  public
    Ac: ^TArith;
    Stat: Boolean;
    CostRes, CostRaw: Double;
    MatchFlags, MatchHits: Int64;
    Cost: array[TFlElem] of Double;
    { format 4: the residuals less what this says they should be (the
      stream's own, set before each frame); nil (format 3): as they are }
    Pred: TFlPred;
    constructor Create(TabBits: Integer; ANew: Boolean = False);
    destructor Destroy; override;
    procedure Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var V: Int64); override;
    procedure Res(C: TFlCoder; var V: Int64); override;
  private
    T: array[0..FM_INPUTS - 1] of TCtxTable;
    TabMask: SizeInt;
    Cx: array[0..FM_INPUTS - 1] of LongWord;
    SlotBase: array[0..FM_INPUTS - 1] of SizeInt;
    Mx, Mx2: TMixer;
    Ap1, Ap2: TApm;
    Sel2: Integer;
    Core: TM8Core;
    Fl: TFlCore;
    New: Boolean;
    F5: TFl5Core;
    T5: array of LongWord;       { FM5_IN tables of FM5_TAB }
    W5: array of LongInt;        { [128][FM5_IN + 1] }
    M5: array of Word;           { [64][16] }
    StatRes: Boolean;
    StatEl: TFlElem;
    { fields: the last value per element, context (0..31) and channel }
    Last: array[TFlElem, 0..31, 0..7] of LongInt;
    LastEl: TFlElem;
    LastV: LongInt;
    { residuals, per channel: the bit lengths of the last three, running
      averages of the magnitude (x16), the last sign }
    Hn1, Hn2, Hn3: array[0..7] of Integer;
    Ema, Ema2: array[0..7] of Int64;
    LastSign: array[0..7] of Integer;
    { channel 0's bit length at each sample of the frame }
    Other: array[0..FM_MAXBLOCK - 1] of Byte;
    { the bits below the top one, and the sign }
    MantP: array[0..47, 0..1, 0..3] of Word;
    SignP: array[0..2, 0..15, 0..1] of Word;
    { the match model: every residual coded, where the last FM_MATCH_MIN
      were seen before, and the match being followed }
    { of the system: 20 MB, of which a short file touches little }
    Hist: PLongInt;               { [1 shl FM_HIST_BITS] }
    HashPos: PLongWord;           { [1 shl FM_HASH_BITS] }
    HPos: LongWord;
    MatchPtr: LongWord;
    MatchLen: Integer;
    MatchBitP: array[0..15, 0..1, 0..1] of Word;
    MatchSignP: array[0..15, 0..1] of Word;
    procedure Remember(V: Int64);
    procedure SetSlots;
    function CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
    function Direct(Bit: Integer; var Pr: Word): Integer;
  end;

implementation

procedure poa_fl5_res(var f: TFl5Core; var a: TArCore; var g: TFlCore; var l: TFlLong; var v: Int64); cdecl; external;
procedure poa_fl_res(var c: TM8Core; var a: TArCore; var g: TFlCore; var v: Int64); cdecl; external;

function IMin(A, B: Int64): Int64; inline;
begin if A < B then Result := A else Result := B; end;

function BitLen(X: QWord): Integer; inline;
begin
  Result := 0;
  while X <> 0 do begin Inc(Result); X := X shr 1; end;
end;

constructor TFlModel.Create(TabBits: Integer; ANew: Boolean);
var i, j, k: Integer;
begin
  inherited Create;
  New := ANew;
  if New and (TabBits > FM5_FIELD_BITS) then TabBits := FM5_FIELD_BITS;
  for i := 0 to FM_INPUTS - 1 do T[i].Init(TabBits);
  TabMask := (SizeInt(1) shl TabBits) - 1;
  Mx.Init(FM_INPUTS + 1, 4096);
  Mx2.Init(FM_INPUTS + 1, 4096);
  Ap1.Init(4096);
  Ap2.Init(65536);
  for i := 0 to FM_INPUTS - 1 do Core.Tab[i] := @T[i].S[0];
  Core.Mask := TabMask;
  Core.Rate := @RateTab[0];
  Core.Stretch := @StretchTab[0];
  Core.Squash := @SquashTab[-2047];
  Core.W1 := @Mx.W[0]; Core.W2 := @Mx2.W[0];
  Core.Ap1 := @Ap1.T[0]; Core.Ap2 := @Ap2.T[0];
  FillChar(Last, SizeOf(Last), 0);
  LastEl := feSync;
  LastV := 0;
  FillChar(Hn1, SizeOf(Hn1), 0); FillChar(Hn2, SizeOf(Hn2), 0); FillChar(Hn3, SizeOf(Hn3), 0);
  FillChar(Ema, SizeOf(Ema), 0); FillChar(Ema2, SizeOf(Ema2), 0);
  FillChar(LastSign, SizeOf(LastSign), 0);
  FillChar(Other, SizeOf(Other), 0);
  for i := 0 to 47 do for j := 0 to 1 do for k := 0 to 3 do MantP[i][j][k] := 32768;
  for i := 0 to 2 do for j := 0 to 15 do for k := 0 to 1 do SignP[i][j][k] := 32768;
  Hist := PLongInt(SysZeros(4 shl FM_HIST_BITS));
  HashPos := PLongWord(SysZeros(4 shl FM_HASH_BITS));
  HPos := 0; MatchPtr := 0; MatchLen := 0;
  for i := 0 to 15 do for j := 0 to 1 do
  begin
    MatchBitP[i][j][0] := 32768; MatchBitP[i][j][1] := 32768; MatchSignP[i][j] := 32768;
  end;
  Fl := Default(TFlCore);
  Fl.Ema := @Ema[0]; Fl.Ema2 := @Ema2[0];
  Fl.Hn1 := @Hn1[0]; Fl.Hn2 := @Hn2[0]; Fl.Hn3 := @Hn3[0]; Fl.LastSign := @LastSign[0];
  Fl.Other := @Other[0];
  Fl.MantP := @MantP[0][0][0]; Fl.SignP := @SignP[0][0][0];
  Fl.MBitP := @MatchBitP[0][0][0]; Fl.MSignP := @MatchSignP[0][0];
  Fl.Hist := Hist; Fl.HashPos := HashPos;
  Fl.Shift := 32 - TabBits;
  if New then
  begin
    SetLength(T5, FM5_IN * FM5_TAB);
    for i := 0 to High(T5) do T5[i] := 32768;
    SetLength(W5, 128 * (FM5_IN + 1));
    for i := 0 to High(W5) do
      if i mod (FM5_IN + 1) < FM5_IN then W5[i] := 13107;
    SetLength(M5, 64 * 16);
    for i := 0 to High(M5) do M5[i] := 32768;
    F5.Rate := @RateTab[0]; F5.Stretch := @StretchTab[0]; F5.Squash := @SquashTab[-2047];
    for i := 0 to FM5_IN - 1 do F5.T[i] := @T5[i * FM5_TAB];
    F5.W := @W5[0]; F5.Mant := @M5[0];
  end;
end;

destructor TFlModel.Destroy;
begin
  SysRelease(PByte(Hist), 4 shl FM_HIST_BITS);
  SysRelease(PByte(HashPos), 4 shl FM_HASH_BITS);
  inherited Destroy;
end;

procedure TFlModel.SetSlots;
var i: Integer;
begin
  for i := 0 to FM_INPUTS - 1 do
  begin
    SlotBase[i] := T[i].Slot(Hash3(Cx[i], LongWord(i), 17)) and not SizeInt(15);
    Core.Base[i] := SlotBase[i];
  end;
end;

function TFlModel.Direct(Bit: Integer; var Pr: Word): Integer;
var p: Integer;
begin
  p := Pr;
  if p < 64 then p := 64;
  if p > 65472 then p := 65472;
  Bit := Ac^.Code(Bit, p);
  if Stat then
    if Bit <> 0 then CostRaw := CostRaw - Ln(p / 65536) / Ln(2)
    else CostRaw := CostRaw - Ln(1 - p / 65536) / Ln(2);
  if Bit <> 0 then Pr := Pr + ((65535 - Pr) shr 5) else Pr := Pr - (Pr shr 5);
  Result := Bit;
end;

function TFlModel.CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
var
  i, p, q, n, s1, s2, pm, p1, p2, pr1, pr2, e1, e2: Integer;
  st: array[0..FM_INPUTS] of Integer;
  sp: array[0..FM_INPUTS - 1] of PLongWord;
  dot, dot2: Int64;
  w, w2: PInteger;
  v: LongWord;
  c: Double;
begin
  if not Stat then
  begin
    p := poa_m8_predict(Core, Sub, MixSel, Sel2, ApCtx);
    Bit := Ac^.Code(Bit, p shl 4);
    poa_m8_update(Core, Bit);
    Exit(Bit);
  end;
  w := @Mx.W[(MixSel and 4095) * Mx.NIn];
  w2 := @Mx2.W[(Sel2 and 4095) * Mx2.NIn];
  dot := 0; dot2 := 0;
  for i := 0 to FM_INPUTS - 1 do
  begin
    sp[i] := @T[i].S[(SlotBase[i] + Sub) and TabMask];
    q := StretchTab[(sp[i]^ and $FFFF) shr 4];
    st[i] := q;
    dot := dot + Int64(q) * w[i];
    dot2 := dot2 + Int64(q) * w2[i];
  end;
  st[FM_INPUTS] := 256;
  dot := dot + Int64(256) * w[FM_INPUTS];
  dot2 := dot2 + Int64(256) * w2[FM_INPUTS];
  s1 := SarInt64(dot, 16); if s1 > 2047 then s1 := 2047; if s1 < -2047 then s1 := -2047;
  s2 := SarInt64(dot2, 16); if s2 > 2047 then s2 := 2047; if s2 < -2047 then s2 := -2047;
  pr1 := SquashTab[s1]; pr2 := SquashTab[s2];
  pm := SquashTab[(s1 + s2) div 2];
  p1 := Ap1.Refine(pm, ApCtx and 4095);
  p2 := Ap2.Refine(pm, (ApCtx * 16 + Sub) and 65535);
  p := (2 * pm + p1 + p2) shr 2;
  if p < 1 then p := 1;
  if p > 4095 then p := 4095;
  Bit := Ac^.Code(Bit, p shl 4);
  if Stat then
  begin
    if Bit <> 0 then c := -Ln(p / 4096) / Ln(2) else c := -Ln(1 - p / 4096) / Ln(2);
    if StatRes then CostRes := CostRes + c else Cost[StatEl] := Cost[StatEl] + c;
  end;
  if Bit <> 0 then
    for i := 0 to FM_INPUTS - 1 do
    begin
      v := sp[i]^;
      p := v and $FFFF;
      n := v shr 16;
      p := p + (((65535 - p) * RateTab[n]) shr 16);
      if p > 65503 then p := 65503;
      if n < 127 then Inc(n);
      sp[i]^ := LongWord(p) or (LongWord(n) shl 16);
    end
  else
    for i := 0 to FM_INPUTS - 1 do
    begin
      v := sp[i]^;
      p := v and $FFFF;
      n := v shr 16;
      p := p - ((p * RateTab[n]) shr 16);
      if p < 32 then p := 32;
      if n < 127 then Inc(n);
      sp[i]^ := LongWord(p) or (LongWord(n) shl 16);
    end;
  e1 := ((Bit shl 12) - pr1) * MIX_RATE;
  e2 := ((Bit shl 12) - pr2) * MIX_RATE;
  for i := 0 to FM_INPUTS do
  begin
    q := st[i];
    w[i] := w[i] + SarLongint(q * e1, 14);
    w2[i] := w2[i] + SarLongint(q * e2, 14);
  end;
  Ap1.Update(Bit);
  Ap2.Update(Bit);
  Result := Bit;
end;

procedure TFlModel.Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var V: Int64);
var
  enc: Boolean;
  i, j, b, node, sub, fc, ch, lastF, prevCtx, mix: Integer;
  base: LongWord;
begin
  enc := not C.Encoding;
  StatEl := El;
  StatRes := False;
  fc := Ctx and 31; ch := C.Chan and 7;
  if fc > 0 then prevCtx := Last[El][fc - 1][ch] else prevCtx := -1;
  lastF := Last[El][fc][ch];
  base := LongWord(Ord(El)) * 64 + LongWord(fc) * 2 + LongWord(ch) * 4096;
  Cx[0] := Hash3(base, LongWord(C.SubKind), 0);
  Cx[1] := Hash3(base + 1, LongWord(lastF), 0);
  Cx[2] := Hash3(base + 2, LongWord(lastF), LongWord(C.SubKind));
  Cx[3] := Hash3(base + 3, LongWord(prevCtx + 2), LongWord(lastF));
  Cx[4] := Hash3(base + 4, LongWord(prevCtx + 2), 0);
  Cx[5] := Hash3(base + 5, LongWord(Ord(LastEl)) * 4096 + LongWord(LastV and 4095), 0);
  Cx[6] := Hash3(base + 6, LongWord(Last[El][fc][0]), LongWord(ch));
  Cx[7] := Hash3(base + 7, LongWord(C.Assign) * 64 + LongWord(C.PredOrder), LongWord(lastF));
  Sel2 := (Ord(El) * 32 + fc) and 4095;
  mix := (Ord(El) * 32 + fc) * 4 + (ch and 3);
  SetSlots;
  node := 1;
  if not enc then V := 0;
  for i := Bits - 1 downto 0 do
  begin
    if node >= 16 then
    begin
      for j := 0 to FM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(node), 99);
      SetSlots;
      node := 1;
    end;
    sub := node;
    if enc then b := (V shr i) and 1 else b := 0;
    b := CodeBit(b, sub, mix, Ord(El) * 64 + IMin(Bits - 1 - i, 31) * 2 + Ord(ch = 0));
    node := node * 2 + b;
    if not enc then V := V * 2 + b;
  end;
  Last[El][fc][ch] := LongInt(V);
  LastEl := El;
  LastV := LongInt(V);
  if Pred <> nil then Pred.Field(C, El, Ctx, V);
end;

{ Keeps a coded residual and follows or looks for a match. }
procedure TFlModel.Remember(V: Int64);
var
  h: LongWord;
  i: Integer;
  hit: Boolean;
begin
  {$push}{$R-}{$Q-}
  hit := (MatchLen > 0) and (Hist[MatchPtr and ((1 shl FM_HIST_BITS) - 1)] = LongInt(V));
  Hist[HPos and ((1 shl FM_HIST_BITS) - 1)] := LongInt(V);
  Inc(HPos);
  if hit then
  begin
    Inc(MatchPtr);
    if MatchLen < 65535 then Inc(MatchLen);
  end
  else MatchLen := 0;
  if HPos >= FM_MATCH_MIN then
  begin
    h := 0;
    for i := 1 to FM_MATCH_MIN do
      h := (h + LongWord(Hist[(HPos - LongWord(i)) and ((1 shl FM_HIST_BITS) - 1)])) * 2654435761 + 1;
    h := h shr (32 - FM_HASH_BITS);
    if (MatchLen = 0) and (HashPos[h] > 0) and (HPos - HashPos[h] < (1 shl FM_HIST_BITS) - 1) then
    begin
      MatchPtr := HashPos[h];
      MatchLen := 1;
    end;
    HashPos[h] := HPos;
  end;
  {$pop}
end;

procedure TFlModel.Res(C: TFlCoder; var V: Int64);
var
  enc, mp, onTrack: Boolean;
  m, pm: QWord;
  nb, kq, ch, h1, h2, h3, aq, aq2, oth, i, j, b, node, sub, mix, sg, pref, pos, ml, pnb, pb: Integer;
  base: LongWord;
  pv, ex, r0: Int64;
  ar: TArCore;
begin
  if New or not Stat then
  begin
    if New and (Pred = nil) then raise EFlac.Create('no predictor');
    Fl.Ch := C.Chan and 7; Fl.Assign := C.Assign; Fl.SubKind := C.SubKind;
    Fl.PredOrder := C.PredOrder; Fl.RiceK := C.RiceK; Fl.EscBits := C.EscBits; Fl.Pos := C.ResIdx;
    if Pred <> nil then Pred.Hand(Fl.Ps, Fl.R0, Fl.PCh, Fl.PNChan, Fl.PBs) else Fl.Ps := nil;
    { what one residual can take: at most 100 decisions, 16 bits the dearest }
    Ac^.ToC(ar, 256);
    if New then poa_fl5_res(F5, ar, Fl, Pred.LongFilter^, V)
    else poa_fl_res(Core, ar, Fl, V);
    if ar.Bad <> 0 then raise EPoaFormat.Create('damaged stream (read past its end)');
    if Fl.Bad <> 0 then
    begin
      Fl.Bad := 0;
      raise EFlac.Create('residual out of range');
    end;
    Ac^.X1 := ar.X1; Ac^.X2 := ar.X2; Ac^.X := ar.X; Ac^.BufPos := ar.Pos;
    Exit;
  end;
  enc := not C.Encoding;
  StatRes := True;
  { format 4: what is coded is the residual less the prediction }
  if Pred <> nil then ex := Pred.Expect(C) else ex := 0;
  r0 := V;
  if enc then V := V - ex;
  ch := C.Chan and 7;
  if C.RiceK >= 0 then kq := C.RiceK else kq := 32 + IMin(C.EscBits, 15);
  h1 := Hn1[ch]; h2 := Hn2[ch]; h3 := Hn3[ch];
  aq := BitLen(QWord(Ema[ch]) shr 2);
  aq2 := BitLen(QWord(Ema2[ch]) shr 2);
  pos := C.ResIdx;
  if (ch > 0) and (pos < FM_MAXBLOCK) then oth := Other[pos] else oth := 63;
  { what the match model predicts, if it follows a match }
  mp := MatchLen > 0;
  if mp then
  begin
    pv := Int64(Hist[MatchPtr and ((1 shl FM_HIST_BITS) - 1)]) - ex;
    pm := QWord(Abs(pv));
    pnb := BitLen(pm);
    ml := IMin(BitLen(MatchLen), 15);
  end
  else
  begin
    pv := 0; pm := 0; pnb := 0; ml := 0;
  end;
  base := LongWord(ch) * 64 + LongWord(C.Assign) * 1024;
  Cx[0] := Hash3(base, LongWord(kq), LongWord(h1));
  Cx[1] := Hash3(base + 1, LongWord(kq) * 64 + LongWord(h1), LongWord(h2));
  Cx[2] := Hash3(base + 2, LongWord(kq), LongWord(aq));
  Cx[3] := Hash3(base + 3, LongWord(aq) * 64 + LongWord(h1), 0);
  Cx[4] := Hash3(base + 4, LongWord(kq) * 64 + LongWord(IMin(pos - C.PredOrder, 7)), LongWord(C.SubKind));
  Cx[5] := Hash3(base + 5, LongWord(kq) * 64 + LongWord(aq2), LongWord(aq));
  if mp then Cx[6] := Hash3(base + 6, LongWord(ml) * 64 + LongWord(pnb), LongWord(kq) * 64 + LongWord(IMin(h1, 63)))
  else Cx[6] := Hash3(base + 6, LongWord(h1) * 64 + LongWord(h2), LongWord(h3) + 65536);
  Cx[7] := Hash3(base + 7, LongWord(kq) * 64 + LongWord(oth), LongWord(h1));
  Sel2 := 2048 + ((aq * 64 + IMin(h1, 63)) and 1023) + 1024 * Ord(ml >= 3);
  mix := (kq * 64 + IMin(h1, 63)) and 4095;
  SetSlots;
  if enc then
  begin
    if V < 0 then m := QWord(-V) else m := QWord(V);
    nb := BitLen(m);
  end
  else
  begin
    m := 0;
    nb := 0;
  end;
  { the bit length, 6 bits from the top }
  node := 1;
  for i := 5 downto 0 do
  begin
    if node >= 16 then
    begin
      for j := 0 to FM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(node), 77);
      SetSlots;
      node := 1;
    end;
    sub := node;
    if enc then b := (nb shr i) and 1 else b := 0;
    b := CodeBit(b, sub, mix, 2048 + kq * 32 + (5 - i) * 4 + IMin(h1, 3));
    node := node * 2 + b;
    if not enc then nb := nb * 2 + b;
  end;
  if not enc and (nb > 41 + Ord(Pred <> nil)) then raise EFlac.Create('residual out of range');
  { the bits below the top one: against the match's while they agree }
  if not enc and (nb > 0) then m := 1;
  onTrack := mp and (nb = pnb);
  pref := 1;
  StatRes := False;
  for i := nb - 2 downto 0 do
  begin
    if enc then b := (m shr i) and 1 else b := 0;
    if onTrack then
    begin
      pb := (pm shr i) and 1;
      b := Direct(b, MatchBitP[ml][Ord(i >= nb - 3)][pb]);
      onTrack := b = pb;
    end
    else if i >= nb - 3 then
      b := Direct(b, MantP[nb][nb - 2 - i][pref and 3])
    else
    begin
      b := Ac^.Code(b, 32768);
      if Stat then CostRaw := CostRaw + 1;
    end;
    if i >= nb - 3 then pref := pref * 2 + b;
    if not enc then m := m * 2 + QWord(b);
  end;
  { the sign }
  if m <> 0 then
  begin
    if enc then sg := Ord(V < 0) else sg := 0;
    if mp and (m = pm) then
      sg := Direct(sg, MatchSignP[ml][Ord(pv < 0)])
    else
      sg := Direct(sg, SignP[LastSign[ch]][IMin(nb, 15)][Ord(kq >= 32)]);
    if not enc then
      if sg <> 0 then V := -Int64(m) else V := Int64(m);
    LastSign[ch] := 1 + sg;
  end
  else
  begin
    if not enc then V := 0;
    LastSign[ch] := 0;
  end;
  if mp then
  begin
    Inc(MatchFlags);
    if V = pv then Inc(MatchHits);
  end;
  Hn3[ch] := h2; Hn2[ch] := h1; Hn1[ch] := nb;
  Ema[ch] := Ema[ch] + ((Int64(IMin(m, 1 shl 40)) * 16 - Ema[ch]) div 8);
  Ema2[ch] := Ema2[ch] + ((Int64(IMin(m, 1 shl 40)) * 16 - Ema2[ch]) div 64);
  if (ch = 0) and (pos < FM_MAXBLOCK) then Other[pos] := nb;
  if enc then V := r0 else V := V + ex;
  Remember(V);
  if Pred <> nil then Pred.Residual(C, V);
end;

end.
