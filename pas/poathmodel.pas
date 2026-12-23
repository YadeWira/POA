{ The model for the symbols of Theora frames (see poatheora): context
  mixing over binary decisions, coded with the arithmetic coder of poacm.

  It is a TThHook. While a frame is read from its packet
  (Coder.Encoding = False) each symbol is encoded here; while a frame is
  written back each symbol is decoded here and handed to the writer.

  A DCT token is coded as a path in a fixed tree (end of block runs, zero
  runs, values, zero runs and a value), in the context of what is known of
  its block (the coefficients before it), of the blocks to its left and
  above (the coefficients the pass has reached), of the same block when it
  was last coded, and of the frame's quantizer. Extra bits, runs, modes and
  motion vectors are coded bit by bit in the context of their element and
  the values before them. }
unit poathmodel;

{$I poa.inc}
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses SysUtils, poacm, poatheora;

const
  TM_INPUTS = 8;

type
  TThModel = class(TThHook)
  public
    Ac: ^TArith;
    Stat: Boolean;                   { development: cost per element, in bits }
    StatEl: TThElem;
    Cost: array[TThElem] of Double;
    constructor Create(TabBits: Integer);
    procedure Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
      var V: LongInt); override;
    { before and after each frame, with the coder that reads or writes it }
    procedure StartFrame(Coder: TThCoder);
    procedure EndFrame(Coder: TThCoder);
  private
    T: array[0..TM_INPUTS - 1] of TCtxTable;
    TabMask: SizeInt;
    Cx: array[0..TM_INPUTS - 1] of LongWord;
    SlotBase: array[0..TM_INPUTS - 1] of SizeInt;
    Mx, Mx2: TMixer;
    Ap1, Ap2: TApm;
    Sel2: Integer;
    Core: TM8Core;
    Sy: TM8Sym;
    { the last values of each element (and context) }
    Prev: array[TThElem, 0..7, 0..1] of LongInt;
    { per fragment: the coefficient magnitudes (capped at 15) when it was
      last coded, and whether it has been }
    PrevMag: array of Byte;
    PrevSeen: array of Boolean;
    NFrags: LongInt;
    LastTok: array[0..2] of LongInt;   { the last token coded in each plane's pass }
    procedure SetSlots;
    function CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
    procedure Token(C: TThCoder; var V: LongInt);
    procedure Generic(C: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord; var V: LongInt);
    procedure Run(C: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord; var V: LongInt);
  end;

implementation

{ the token tree: each token's path of bits; the decision nodes numbered
  as a heap (root 1), and in 0..47 for the tables' slots }
var
  TokPath: array[0..TH_NTOKENS - 1] of record
    N: Integer;
    Bits: array[0..7] of Byte;
  end;
  NodeId: array[0..255] of Byte;
  LeafTok: array[0..511] of ShortInt;   { heap index -> token, or -1 }

procedure InitTokenTree;
var tok, i, node, nid: Integer;
  procedure Add(T: Integer; const Prefix: string; V, NB: Integer);
  var k: Integer;
  begin
    TokPath[T].N := Length(Prefix) + NB;
    for k := 1 to Length(Prefix) do TokPath[T].Bits[k - 1] := Ord(Prefix[k] = '1');
    for k := 0 to NB - 1 do TokPath[T].Bits[Length(Prefix) + k] := (V shr (NB - 1 - k)) and 1;
  end;
begin
  for tok := 0 to 6 do Add(tok, '0', tok, 3);
  Add(7, '10', 0, 1); Add(8, '10', 1, 1);
  for tok := 9 to 22 do Add(tok, '110', tok - 9, 4);
  for tok := 23 to 31 do Add(tok, '111', tok - 23, 4);
  FillChar(NodeId, SizeOf(NodeId), 0);
  FillChar(LeafTok, SizeOf(LeafTok), $FF);
  nid := 0;
  for tok := 0 to TH_NTOKENS - 1 do
  begin
    node := 1;
    for i := 0 to TokPath[tok].N - 1 do
    begin
      if (node > 1) and (NodeId[node] = 0) then begin Inc(nid); NodeId[node] := nid; end;
      node := node * 2 + TokPath[tok].Bits[i];
    end;
    LeafTok[node] := tok;
  end;
end;

function IMin(A, B: LongInt): LongInt; inline;
begin if A < B then Result := A else Result := B; end;

constructor TThModel.Create(TabBits: Integer);
var i: Integer;
begin
  inherited Create;
  for i := 0 to TM_INPUTS - 1 do T[i].Init(TabBits);
  TabMask := (SizeInt(1) shl TabBits) - 1;
  Mx.Init(TM_INPUTS + 1, 4096);
  Mx2.Init(TM_INPUTS + 1, 4096);
  Ap1.Init(4096);
  Ap2.Init(65536);
  for i := 0 to TM_INPUTS - 1 do Core.Tab[i] := @T[i].S[0];
  Core.Mask := TabMask;
  Core.Rate := @RateTab[0];
  Core.Stretch := @StretchTab[0];
  Core.Squash := @SquashTab[-2047];
  Core.W1 := @Mx.W[0]; Core.W2 := @Mx2.W[0];
  Core.Ap1 := @Ap1.T[0]; Core.Ap2 := @Ap2.T[0];
  Sy := Default(TM8Sym);
  Sy.Salt := 11;
  Sy.Shift := 32 - TabBits;
  Sy.NodeId := @NodeId[0];
  Sy.Leaf := @LeafTok[0];
  FillChar(Prev, SizeOf(Prev), 0);
  FillChar(LastTok, SizeOf(LastTok), 0);
  NFrags := 0;
end;

procedure TThModel.SetSlots;
var i: Integer;
begin
  for i := 0 to TM_INPUTS - 1 do
  begin
    SlotBase[i] := T[i].Slot(Hash3(Cx[i], LongWord(i), 11)) and not SizeInt(15);
    Core.Base[i] := SlotBase[i];
  end;
end;

{ Codes one decision in slot Sub (0..15) after SlotBase of every table. }
function TThModel.CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
var
  i, p, q, n, s1, s2, pm, p1, p2, pr1, pr2, e1, e2: Integer;
  st: array[0..TM_INPUTS] of Integer;
  sp: array[0..TM_INPUTS - 1] of PLongWord;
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
  for i := 0 to TM_INPUTS - 1 do
  begin
    sp[i] := @T[i].S[(SlotBase[i] + Sub) and TabMask];
    q := StretchTab[(sp[i]^ and $FFFF) shr 4];
    st[i] := q;
    dot := dot + Int64(q) * w[i];
    dot2 := dot2 + Int64(q) * w2[i];
  end;
  st[TM_INPUTS] := 256;
  dot := dot + Int64(256) * w[TM_INPUTS];
  dot2 := dot2 + Int64(256) * w2[TM_INPUTS];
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
    for i := 0 to TM_INPUTS - 1 do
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
    for i := 0 to TM_INPUTS - 1 do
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
  for i := 0 to TM_INPUTS do
  begin
    q := st[i];
    w[i] := w[i] + SarLongint(q * e1, 14);
    w2[i] := w2[i] + SarLongint(q * e2, 14);
  end;
  Ap1.Update(Bit);
  Ap2.Update(Bit);
  Result := Bit;
end;

procedure TThModel.StartFrame(Coder: TThCoder);
begin
  if NFrags <> Coder.Setup.NFrags then
  begin
    NFrags := Coder.Setup.NFrags;
    SetLength(PrevMag, Int64(NFrags) * 64);
    SetLength(PrevSeen, NFrags);
    FillChar(PrevMag[0], Length(PrevMag), 0);
    FillChar(PrevSeen[0], NFrags, 0);
  end;
  FillChar(LastTok, SizeOf(LastTok), 0);
end;

procedure TThModel.EndFrame(Coder: TThCoder);
var i, j, f, n: LongInt; m: LongInt;
begin
  n := Coder.NCodedPlane[0] + Coder.NCodedPlane[1] + Coder.NCodedPlane[2];
  for i := 0 to n - 1 do
  begin
    f := Coder.CodedList[i];
    PrevSeen[f] := True;
    for j := 0 to 63 do
    begin
      m := Abs(Coder.Coef[f * 64 + j]);
      if m > 15 then m := 15;
      PrevMag[f * 64 + j] := m;
    end;
  end;
end;

{ a magnitude, in a few classes }
function MagClass(M: LongInt): LongInt; inline;
begin
  if M < 3 then Result := M
  else if M < 6 then Result := 3
  else if M < 12 then Result := 4
  else Result := 5;
end;

function ZBand(Z: LongInt): LongInt; inline;
begin
  if Z < 3 then Result := Z else if Z < 6 then Result := 3
  else if Z < 10 then Result := 4 else if Z < 15 then Result := 5
  else if Z < 28 then Result := 6 else Result := 7;
end;

procedure TThModel.Token(C: TThCoder; var V: LongInt);
var
  enc: Boolean;
  f, z, pl, j, nz, lastMag, prevTok, n, x, y, left, up, lc, uc, pc, pcn, qi, ft, zb: LongInt;
  b, node, k, id, grp, curGrp: Integer;
  base: LongWord;
  ar: TArCore;

  { what is known at coefficient z of fragment N: 0-5 its magnitude class,
    6 not known yet, 7 not coded this frame, 8 outside }
  function Known(N: LongInt): LongInt;
  begin
    if N < 0 then Exit(8);
    if not C.Coded[N] then Exit(7);
    if C.Next[N] <= z then Exit(6);
    Result := MagClass(Abs(C.Coef[N * 64 + z]));
  end;

begin
  enc := not C.Encoding;
  f := C.CurFrag; z := C.CurZzi; pl := C.CurPlane;
  ft := C.FrameType;
  qi := C.Qis[C.Qii[f]];
  { the block so far }
  nz := 0; lastMag := 0; prevTok := 32;
  for j := 0 to z - 1 do
  begin
    if C.Coef[f * 64 + j] <> 0 then
    begin
      Inc(nz);
      lastMag := Abs(C.Coef[f * 64 + j]);
    end;
    if C.TokenAt[f * 64 + j] >= 0 then prevTok := C.TokenAt[f * 64 + j];
  end;
  if nz > 7 then nz := 7;
  lastMag := MagClass(lastMag);
  { its neighbours }
  x := C.Setup.FragX[f]; y := C.Setup.FragY[f];
  n := C.Setup.PlaneHFrags[pl];
  if x > 0 then left := f - 1 else left := -1;
  if y > 0 then up := f - n else up := -1;
  lc := Known(left);
  uc := Known(up);
  { the same block, when it was last coded }
  if PrevSeen[f] then pc := MagClass(PrevMag[f * 64 + z]) else pc := 6;
  pcn := 0;
  if PrevSeen[f] then
    for j := z to IMin(63, z + 3) do pcn := pcn + Ord(PrevMag[f * 64 + j] <> 0);
  zb := ZBand(z);
  base := LongWord(Ord(pl > 0)) * 2 + LongWord(ft);
  Cx[0] := Hash3(base, LongWord(z), LongWord(qi shr 2));
  Cx[1] := Hash3(base + 16, LongWord(z) * 64 + LongWord(prevTok), LongWord(nz));
  Cx[2] := Hash3(base + 32, LongWord(zb) * 100 + LongWord(lc) * 10 + LongWord(uc), LongWord(lastMag));
  Cx[3] := Hash3(base + 48, LongWord(z) * 16 + LongWord(pc), LongWord(pcn));
  Cx[4] := Hash3(base + 64, LongWord(z) * 100 + LongWord(lc) * 10 + LongWord(uc), LongWord(pc));
  Cx[5] := Hash3(base + 80, LongWord(LastTok[pl]), LongWord(z) * 8 + LongWord(nz));
  Cx[6] := Hash3(base + 96, LongWord(zb) * 64 + LongWord(prevTok), LongWord(lastMag) * 16 + LongWord(lc) * 2 + LongWord(Ord(uc = 0)));
  Cx[7] := Hash3(base + 112, LongWord(C.Qii[f]) * 64 + LongWord(z), LongWord(pc) * 16 + LongWord(nz) * 2 + LongWord(Ord(pcn > 0)));
  Sel2 := (zb * 9 + lc) * 9 + uc;
  { the path }
  if not Stat then
  begin
    Sy.Cx := Cx;
    Sy.Sel2 := Sel2;
    Sy.Mix := (zb * 4 + Ord(pl > 0) * 2 + ft) * 48;
    Sy.Ap := lc * 8 + IMin(uc, 7);
    if enc then Sy.Bits := @TokPath[V].Bits[0];
    { at most 8 decisions, of 12 bits the dearest }
    Ac^.ToC(ar, 32);
    poa_m8_token(Core, ar, Sy);
    Ac^.FromC(ar);
    if Sy.Val < 0 then raise ETheora.Create('bad token');
    V := Sy.Val;
    LastTok[pl] := V;
    Exit;
  end;
  curGrp := -1;
  node := 1; k := 0;
  repeat
    if node = 1 then id := 0 else id := NodeId[node];
    grp := id shr 4;
    if grp <> curGrp then
    begin
      if curGrp >= 0 then
        for j := 0 to TM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(grp), 77);
      SetSlots;
      curGrp := grp;
    end;
    if enc then b := TokPath[V].Bits[k] else b := 0;
    b := CodeBit(b, id and 15, (zb * 4 + Ord(pl > 0) * 2 + ft) * 48 + id, id * 64 + lc * 8 + IMin(uc, 7));
    node := node * 2 + b;
    Inc(k);
    if node >= 256 then raise ETheora.Create('bad token');
  until LeafTok[node] >= 0;
  if not enc then V := LeafTok[node];
  LastTok[pl] := V;
end;

{ V in 0..Range-1, bit by bit from the top; Cx already set for the
  element. Up to four bits share the slots; past that, each bit rehashes. }
procedure TThModel.Generic(C: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord; var V: LongInt);
var
  enc: Boolean;
  nb, i, j, b, node, sub: Integer;
  r: LongWord;
  mix: Integer;
  ar: TArCore;
begin
  enc := not C.Encoding;
  nb := 0; r := 1;
  while r < Range do begin Inc(nb); r := r shl 1; end;
  node := 1;
  mix := (Ord(El) * 8 + (Ctx and 7)) * 4;
  if not Stat then
  begin
    Sy.Cx := Cx;
    Sy.Nb := nb;
    Sy.Sel2 := Sel2;
    Sy.Mix := mix + 2048; Sy.MixCap := 3;
    Sy.Ap := Ord(El) * 64 + (Ctx and 3); Sy.ApCap := 31; Sy.ApMul := 4;
    Sy.Val := V;
    Ac^.ToC(ar, 2 * nb + 16);
    poa_m8_bits(Core, ar, Sy);
    Ac^.FromC(ar);
    if not enc then V := Sy.Val;
    nb := 0;
  end
  else SetSlots;
  for i := nb - 1 downto 0 do
  begin
    if node >= 16 then
    begin
      for j := 0 to TM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(node), 99);
      SetSlots;
      sub := 0;
      node := 1;
    end
    else sub := node;
    if enc then b := (V shr i) and 1 else b := 0;
    b := CodeBit(b, sub, mix + IMin(nb - 1 - i, 3) + 2048, Ord(El) * 64 + (nb - 1 - i) * 4 + (Ctx and 3));
    node := node * 2 + b;
    if not enc then V := V * 2 + b;
  end;
  if not enc and (LongWord(V) >= Range) then raise ETheora.Create('symbol out of range');
end;

{ A run (1 to Range-1): its class as "more than class k" decisions, then
  the bits within the class. }
procedure TThModel.Run(C: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord; var V: LongInt);
const
  SB_BASE: array[0..7] of LongInt = (1, 2, 4, 6, 10, 18, 34, 4130);
  BK_BASE: array[0..6] of LongInt = (1, 3, 5, 7, 11, 15, 31);
var
  enc: Boolean;
  k, nk, b, j: Integer;
  lo, hi: LongInt;
  r: LongInt;
  p0, p1: LongInt;
begin
  enc := not C.Encoding;
  if El = teBlkRun then nk := 6 else nk := 7;
  p0 := Prev[El][Ctx and 7][0];
  p1 := Prev[El][Ctx and 7][1];
  for j := 0 to TM_INPUTS - 1 do ;
  Cx[0] := Hash3(Ord(El), LongWord(Ctx), 0);
  Cx[1] := Hash3(Ord(El) + 32, LongWord(Ctx), LongWord(p0));
  Cx[2] := Hash3(Ord(El) + 64, LongWord(Ctx), LongWord(p0) * 4096 + LongWord(p1));
  Cx[3] := Hash3(Ord(El) + 96, LongWord(Ctx) * 2 + LongWord(C.FrameType), LongWord(C.Qis[0]));
  Cx[4] := Hash3(Ord(El) + 128, LongWord(Ctx), LongWord(Prev[El][(Ctx xor 1) and 7][0]));
  Cx[5] := Hash3(Ord(El) + 160, LongWord(Ctx), LongWord(IMin(p0, 40)) * 64 + LongWord(IMin(p1, 40)));
  Cx[6] := Hash3(Ord(El) + 192, LongWord(Ctx), LongWord(C.CurFrag shr 6));
  Cx[7] := Hash3(Ord(El) + 224, 0, 0);
  Sel2 := 3000 + Ord(El) * 4 + (Ctx and 3);
  SetSlots;
  { the class }
  k := 0;
  repeat
    if El = teBlkRun then hi := BK_BASE[k + 1] else hi := SB_BASE[k + 1];
    if enc then b := Ord(V >= hi) else b := 0;
    b := CodeBit(b, k, 2400 + Ord(El) * 16 + k, 3000 + Ord(El) * 16 + k);
    if b = 0 then Break;
    Inc(k);
  until k >= nk - 1;
  if El = teBlkRun then begin lo := BK_BASE[k]; hi := BK_BASE[k + 1]; end
  else begin lo := SB_BASE[k]; hi := SB_BASE[k + 1]; end;
  { within it }
  for j := 0 to TM_INPUTS - 1 do Cx[j] := Hash3(Cx[j], LongWord(k), 55);
  if enc then r := V - lo else r := 0;
  Generic(C, El, k, LongWord(hi - lo), r);
  if not enc then V := lo + r;
  Prev[El][Ctx and 7][1] := p0;
  Prev[El][Ctx and 7][0] := V;
end;

procedure TThModel.Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
  var V: LongInt);
var
  p0, p1, tok, z, f, pl, lm: LongInt;
begin
  StatEl := El;
  case El of
    teToken: Token(Coder, V);
    teSbPartRun, teSbFullRun, teQiiRun, teQii2Run, teBlkRun: Run(Coder, El, Ctx, Range, V);
  else
    begin
      p0 := Prev[El][Ctx and 7][0];
      p1 := Prev[El][Ctx and 7][1];
      Cx[0] := Hash3(Ord(El), LongWord(Ctx), 1);
      Cx[1] := Hash3(Ord(El) + 32, LongWord(Ctx), LongWord(p0));
      Cx[2] := Hash3(Ord(El) + 64, LongWord(Ctx), LongWord(p0) * 4096 + LongWord(p1));
      Cx[3] := Hash3(Ord(El) + 96, LongWord(Ctx) * 2 + LongWord(Coder.FrameType), 0);
      Cx[4] := Hash3(Ord(El) + 128, LongWord(Ctx), LongWord(Prev[El][(Ctx xor 1) and 7][0]));
      Cx[5] := Hash3(Ord(El) + 160, 0, LongWord(p0));
      Cx[6] := Hash3(Ord(El) + 192, LongWord(Ctx), LongWord(Prev[teMode][0][0]) * 64 + LongWord(Prev[teMode][0][1]));
      Cx[7] := Hash3(Ord(El) + 224, 0, 0);
      if El = teExtra then
      begin
        tok := Ctx; z := Coder.CurZzi; f := Coder.CurFrag; pl := Coder.CurPlane;
        lm := 0;
        if z > 0 then lm := MagClass(Abs(Coder.Coef[f * 64 + z - 1]));
        Cx[2] := Hash3(200, LongWord(tok) * 64 + LongWord(z), LongWord(pl > 0));
        Cx[4] := Hash3(201, LongWord(tok) * 8 + LongWord(ZBand(z)), LongWord(lm));
        Cx[5] := Hash3(202, LongWord(tok), LongWord(Coder.Qis[Coder.Qii[f]]));
        Cx[6] := Hash3(203, LongWord(tok) * 8 + LongWord(ZBand(z)), LongWord(Coder.FrameType) * 2 + LongWord(pl > 0));
      end;
      Sel2 := 3500 + Ord(El) * 8 + (Ctx and 7);
      Generic(Coder, El, Ctx, Range, V);
      Prev[El][Ctx and 7][1] := p0;
      Prev[El][Ctx and 7][0] := V;
    end;
  end;
end;

initialization
  InitTokenTree;
end.
