{ The model for the fields of Speex packets (see poaspeex): context mixing
  over binary decisions, coded with the arithmetic coder of poacm.

  It is a TSxHook. While a packet is read (Coder.Encoding = False) each
  field is encoded here; while it is written back each field is decoded
  here and handed to the writer.

  A field is coded bit by bit from the top, in the context of its element,
  layer and submode, the same field in the previous subframe and frame,
  and the field before it. }
unit poasxmodel;

{$I poa.inc}
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses SysUtils, poacm, poaspeex;

const
  SM_INPUTS = 8;

type
  TSxModel = class(TSxHook)
  public
    Ac: ^TArith;
    Stat: Boolean;
    StatEl: TSxElem;
    Cost: array[TSxElem] of Double;
    constructor Create(TabBits: Integer);
    procedure Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
      var V: LongInt); override;
  private
    T: array[0..SM_INPUTS - 1] of TCtxTable;
    TabMask: SizeInt;
    Cx: array[0..SM_INPUTS - 1] of LongWord;
    SlotBase: array[0..SM_INPUTS - 1] of SizeInt;
    Mx, Mx2: TMixer;
    Ap1, Ap2: TApm;
    Sel2: Integer;
    Core: TM8Core;
    Sy: TM8Sym;
    { the last value of each field: per element, context (0..31), layer
      and subframe; and the one before it }
    Last: array[TSxElem, 0..31, 0..3, 0..3] of SmallInt;
    Prev: array[TSxElem, 0..31, 0..3, 0..3] of SmallInt;
    LastEl: TSxElem;
    LastV: LongInt;
    procedure SetSlots;
    function CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
  end;

implementation

function IMin(A, B: LongInt): LongInt; inline;
begin if A < B then Result := A else Result := B; end;

constructor TSxModel.Create(TabBits: Integer);
var i: Integer;
begin
  inherited Create;
  for i := 0 to SM_INPUTS - 1 do T[i].Init(TabBits);
  TabMask := (SizeInt(1) shl TabBits) - 1;
  Mx.Init(SM_INPUTS + 1, 4096);
  Mx2.Init(SM_INPUTS + 1, 4096);
  Ap1.Init(4096);
  Ap2.Init(65536);
  for i := 0 to SM_INPUTS - 1 do Core.Tab[i] := @T[i].S[0];
  Core.Mask := TabMask;
  Core.Rate := @RateTab[0];
  Core.Stretch := @StretchTab[0];
  Core.Squash := @SquashTab[-2047];
  Core.W1 := @Mx.W[0]; Core.W2 := @Mx2.W[0];
  Core.Ap1 := @Ap1.T[0]; Core.Ap2 := @Ap2.T[0];
  Sy := Default(TM8Sym);
  Sy.Salt := 13;
  Sy.Shift := 32 - TabBits;
  Sy.ApCap := 15; Sy.ApMul := 8;
  FillChar(Last, SizeOf(Last), 0);
  FillChar(Prev, SizeOf(Prev), 0);
  LastEl := seTail;
  LastV := 0;
end;

procedure TSxModel.SetSlots;
var i: Integer;
begin
  for i := 0 to SM_INPUTS - 1 do
  begin
    SlotBase[i] := T[i].Slot(Hash3(Cx[i], LongWord(i), 13)) and not SizeInt(15);
    Core.Base[i] := SlotBase[i];
  end;
end;

function TSxModel.CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
var
  i, p, q, n, s1, s2, pm, p1, p2, pr1, pr2, e1, e2: Integer;
  st: array[0..SM_INPUTS] of Integer;
  sp: array[0..SM_INPUTS - 1] of PLongWord;
  dot, dot2: Int64;
  w, w2: PInteger;
  v: LongWord;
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
  for i := 0 to SM_INPUTS - 1 do
  begin
    sp[i] := @T[i].S[(SlotBase[i] + Sub) and TabMask];
    q := StretchTab[(sp[i]^ and $FFFF) shr 4];
    st[i] := q;
    dot := dot + Int64(q) * w[i];
    dot2 := dot2 + Int64(q) * w2[i];
  end;
  st[SM_INPUTS] := 256;
  dot := dot + Int64(256) * w[SM_INPUTS];
  dot2 := dot2 + Int64(256) * w2[SM_INPUTS];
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
    if Bit <> 0 then Cost[StatEl] := Cost[StatEl] - Ln(p / 4096) / Ln(2)
    else Cost[StatEl] := Cost[StatEl] - Ln(1 - p / 4096) / Ln(2);
  if Bit <> 0 then
    for i := 0 to SM_INPUTS - 1 do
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
    for i := 0 to SM_INPUTS - 1 do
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
  for i := 0 to SM_INPUTS do
  begin
    q := st[i];
    w[i] := w[i] + SarLongint(q * e1, 14);
    w2[i] := w2[i] + SarLongint(q * e2, 14);
  end;
  Ap1.Update(Bit);
  Ap2.Update(Bit);
  Result := Bit;
end;

procedure TSxModel.Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
  var V: LongInt);
var
  enc: Boolean;
  nb, i, j, b, node, sub, fc, ly, sb, lastF, prevF, lastSub, prevCtx, mix: Integer;
  r: LongWord;
  base: LongWord;
  ar: TArCore;
begin
  enc := not Coder.Encoding;
  StatEl := El;
  nb := 0; r := 1;
  while r < Range do begin Inc(nb); r := r shl 1; end;
  if nb = 0 then Exit;
  fc := Ctx and 31; ly := Coder.Layer and 3; sb := Coder.Sub and 3;
  lastF := Last[El][fc][ly][sb];                  { this field, the frame before }
  prevF := Prev[El][fc][ly][sb];                  { and the one before that }
  if sb > 0 then lastSub := Last[El][fc][ly][sb - 1] else lastSub := Last[El][fc][ly][3];
  if fc > 0 then prevCtx := Last[El][fc - 1][ly][sb] else prevCtx := -1;
  base := LongWord(Ord(El)) * 64 + LongWord(fc) * 2 + LongWord(ly) * 4096;
  Cx[0] := Hash3(base, LongWord(Coder.SubMode), 0);
  Cx[1] := Hash3(base + 1, LongWord(Coder.SubMode), LongWord(lastF + 1));
  Cx[2] := Hash3(base + 2, LongWord(lastSub + 1), LongWord(sb));
  Cx[3] := Hash3(base + 3, LongWord(lastF + 1) * 512 + LongWord(prevF + 1), 0);
  Cx[4] := Hash3(base + 4, LongWord(prevCtx + 2), LongWord(lastF + 1));
  Cx[5] := Hash3(base + 5, LongWord(Ord(LastEl)) * 4096 + LongWord(LastV and 4095), 0);
  Cx[6] := Hash3(base + 6, LongWord(lastSub + 1) * 512 + LongWord(lastF + 1), LongWord(Coder.SubMode));
  Cx[7] := Hash3(base + 7, LongWord(Coder.SubMode) * 16 + LongWord(sb), LongWord(prevCtx + 2));
  Sel2 := (Ord(El) * 16 + Coder.SubMode) and 4095;
  mix := (Ord(El) * 32 + fc) * 4 + ly;
  if not Stat then
  begin
    Sy.Cx := Cx;
    Sy.Nb := nb;
    Sy.Sel2 := Sel2; Sy.Mix := mix;
    Sy.Ap := Ord(El) * 128 + ly * 2 + Ord(sb = 0);
    Sy.Val := V;
    { a bit of the stream takes 12 at the dearest }
    Ac^.ToC(ar, 2 * nb + 16);
    poa_m8_bits(Core, ar, Sy);
    Ac^.FromC(ar);
    if not enc then V := Sy.Val;
    nb := 0;
  end
  else
  begin
    SetSlots;
    if not enc then V := 0;
  end;
  node := 1;
  for i := nb - 1 downto 0 do
  begin
    if node >= 16 then
    begin
      for j := 0 to SM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(node), 99);
      SetSlots;
      sub := 0;
      node := 1;
    end
    else sub := node;
    if enc then b := (V shr i) and 1 else b := 0;
    b := CodeBit(b, sub, mix, Ord(El) * 128 + IMin(nb - 1 - i, 15) * 8 + ly * 2 + Ord(sb = 0));
    node := node * 2 + b;
    if not enc then V := V * 2 + b;
  end;
  { 16 bits of in-band data decode to up to 65535; the encoder never
    gets there (the same SmallInt), so here it is damage }
  if not enc and (V > High(SmallInt)) then
    raise EPoaFormat.Create('damaged stream (Speex field)');
  Prev[El][fc][ly][sb] := lastF;
  Last[El][fc][ly][sb] := V;
  LastEl := El;
  LastV := V;
end;

end.
