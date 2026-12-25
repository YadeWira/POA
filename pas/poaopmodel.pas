{ The model for the symbols of Opus CELT frames (see poaopus): context
  mixing over binary decisions, coded with the arithmetic coder of poacm.

  It is a TOpHook. While a frame is read from its packet (the range
  decoder, Coder.Encoding = False) each symbol is encoded here; while a
  frame is written back (the range encoder) each symbol is decoded here and
  handed to the range encoder.

  Pulse vectors are coded one coefficient at a time: the magnitude as a
  run of "more than m" decisions, then the sign. One input of the mixer is
  the probability the original coder gave that decision (every vector with
  the same N and K equally likely), worked out from V(N,K); for the other
  symbols, the pdf the original coder used.

  The contexts of a symbol are hashed once; its successive decisions use
  neighbouring slots of each table (node or count added to the slot), so a
  symbol touches one cache line per table. }
unit poaopmodel;

{$I poa.inc}
{ POA_FAST: the release build of the model, without range and overflow
  checks (every table index here is masked to the table's size). The test
  builds keep them. }
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses SysUtils, poacm, poaopus;

const
  OM_INPUTS = 8;

type
  TOpModel = class(TOpHook)
  public
    Ac: ^TArith;
    Stat: Boolean;                   { development: cost per element, in bits; then
                                       everything is coded in Pascal, not by poacore.c }
    StatEl: TOpElem;
    Cost: array[TOpElem] of Double;
    constructor Create(TabBits: Integer);
    procedure Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
      Range: LongWord; var V: LongInt); override;
    procedure Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer;
      var Y: array of LongInt); override;
    procedure StartFrame(Coder: TOpCoder); override;
  private
    T: array[0..OM_INPUTS - 1] of TCtxTable;
    TabMask: SizeInt;
    Ctx: array[0..OM_INPUTS - 1] of LongWord;
    SlotBase: array[0..OM_INPUTS - 1] of SizeInt;
    Mx: TMixer;
    Ap1, Ap2: TApm;
    Prior: Integer;                  { stretched; 0 = none }
    PrevSym: array[0..4095] of LongInt;       { last value per (element, band, info) }
    LastInFrame: array[TOpElem] of LongInt;   { previous symbol of the element in this frame }
    PrevMag: array[0..CELT_NB - 1, 0..15, 0..OP_MAX_N - 1] of Byte;
    PrevN: array[0..CELT_NB - 1, 0..15] of SmallInt;
    PrevTheta: array[0..CELT_NB - 1, 0..31] of LongInt;  { last angle, in 1/64 of a quarter turn }
    Mx2, Mx3: TMixer;
    Wf: array[0..255, 0..3] of Integer;   { second layer: the three mixers }   { coarse energy symbol of each band this frame (channel 0) }
    Sel2, Sel3: Integer;
    Op: TOpCore;
    Core: TO8Core;             { second and third mixers' weight sets }
    procedure SetSlots;
    function CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
    function SymKey(El: TOpElem; Band, Info: Integer): Integer;
  end;

{ V(n, k): the vectors of n values with k pulses, saturated; rows of 131 }
function OpVectors: PQWord;

implementation

function IMinI(A, B: LongInt): LongInt; inline;
begin if A < B then Result := A else Result := B; end;

function IMaxI(A, B: LongInt): LongInt; inline;
begin if A > B then Result := A else Result := B; end;

{$push}{$R-}{$Q-}

var
  VTab: array[0..OP_MAX_N, 0..130] of QWord;

procedure InitV;
var
  n, k: Integer;
  s: QWord;
const
  SAT = QWord(1) shl 62;
begin
  for k := 0 to 130 do VTab[0, k] := 0;
  VTab[0, 0] := 1;
  for n := 1 to OP_MAX_N do
  begin
    VTab[n, 0] := 1;
    for k := 1 to 130 do
    begin
      s := VTab[n - 1, k] + VTab[n, k - 1] + VTab[n - 1, k - 1];
      if s > SAT then s := SAT;
      VTab[n, k] := s;
    end;
  end;
end;

function OpVectors: PQWord;
begin
  Result := @VTab[0, 0];
end;

function Ratio12(A, B: QWord): Integer;
begin
  while B > (QWord(1) shl 50) do begin A := A shr 1; B := B shr 1; end;
  if B = 0 then Exit(2048);
  Result := Integer((A * 4096) div B);
  if Result < 1 then Result := 1;
  if Result > 4095 then Result := 4095;
end;

{$pop}

constructor TOpModel.Create(TabBits: Integer);
var
  i: Integer;
begin
  inherited Create;
  for i := 0 to OM_INPUTS - 1 do T[i].Init(TabBits);
  TabMask := (SizeInt(1) shl TabBits) - 1;
  Mx.Init(OM_INPUTS + 2, 64 * 4);
  Mx2.Init(OM_INPUTS + 2, 4096);
  Mx3.Init(OM_INPUTS + 2, 4096);
  for i := 0 to 255 do
  begin
    Wf[i, 0] := 65536 * 4 div 10; Wf[i, 1] := 65536 * 3 div 10; Wf[i, 2] := 65536 * 3 div 10; Wf[i, 3] := 0;
  end;
  FillChar(PrevTheta, SizeOf(PrevTheta), 0);
  Ap1.Init(1024);
  Ap2.Init(4096);
  for i := 0 to OM_INPUTS - 1 do Core.Tab[i] := @T[i].S[0];
  Core.Mask := TabMask;
  Core.Rate := @RateTab[0];
  Core.Stretch := @StretchTab[0];
  Core.Squash := @SquashTab[-2047];
  Core.W1 := @Mx.W[0]; Core.W2 := @Mx2.W[0]; Core.W3 := @Mx3.W[0];
  Core.Wf := @Wf[0, 0];
  Core.Ap1 := @Ap1.T[0]; Core.Ap2 := @Ap2.T[0];
  Op := Default(TOpCore);
  Op.V := @VTab[0, 0];
  Op.Shift := 32 - TabBits;
  FillChar(PrevSym, SizeOf(PrevSym), 0);
  FillChar(PrevMag, SizeOf(PrevMag), 0);
  FillChar(PrevN, SizeOf(PrevN), 0);
end;

procedure TOpModel.StartFrame(Coder: TOpCoder);
var
  e: TOpElem;
begin
  for e := Low(TOpElem) to High(TOpElem) do LastInFrame[e] := 0;
end;

function TOpModel.SymKey(El: TOpElem; Band, Info: Integer): Integer;
begin
  Result := (Ord(El) * 32 + (Band + 1)) * 8 + (Info and 7);
  Result := Result and 4095;
end;

procedure TOpModel.SetSlots;
var
  i: Integer;
begin
  for i := 0 to OM_INPUTS - 1 do
  begin
    SlotBase[i] := T[i].Slot(Hash3(Ctx[i], LongWord(i), 11)) and not SizeInt(15);
    Core.Base[i] := SlotBase[i];
  end;
end;

{ Codes one decision in slot Sub (0..15) after SlotBase of every table;
  Prior (stretched) is the extra input. Encoding when Ac^.Encoding. }
function TOpModel.CodeBit(Bit, Sub, MixSel, ApCtx: Integer): Integer;
var
  i, pm, p1, p2, p, q, n, err, s1, s2, s3, fs, pr1, pr2, pr3, e1, e2, e3: Integer;
  st: array[0..OM_INPUTS + 1] of Integer;
  sp: array[0..OM_INPUTS - 1] of PLongWord;
  dot, dot2, dot3: Int64;
  w, w2, w3, wl: PInteger;
  v: LongWord;
begin
  if not Stat then
  begin
    Core.Prior := Prior;
    p := poa_o8_predict(Core, Sub, MixSel, Sel2, Sel3, ApCtx);
    Bit := Ac^.Code(Bit, p shl 4);
    poa_o8_update(Core, Bit);
    Exit(Bit);
  end;
  w := @Mx.W[MixSel * Mx.NIn];
  w2 := @Mx2.W[(Sel2 and 4095) * Mx2.NIn];
  w3 := @Mx3.W[(Sel3 and 4095) * Mx3.NIn];
  dot := 0; dot2 := 0; dot3 := 0;
  for i := 0 to OM_INPUTS - 1 do
  begin
    sp[i] := @T[i].S[(SlotBase[i] + Sub) and TabMask];
    q := StretchTab[(sp[i]^ and $FFFF) shr 4];
    st[i] := q;
    dot := dot + Int64(q) * w[i];
    dot2 := dot2 + Int64(q) * w2[i];
    dot3 := dot3 + Int64(q) * w3[i];
  end;
  st[OM_INPUTS] := Prior;
  st[OM_INPUTS + 1] := 256;
  for i := OM_INPUTS to OM_INPUTS + 1 do
  begin
    dot := dot + Int64(st[i]) * w[i];
    dot2 := dot2 + Int64(st[i]) * w2[i];
    dot3 := dot3 + Int64(st[i]) * w3[i];
  end;
  s1 := SarInt64(dot, 16); if s1 > 2047 then s1 := 2047; if s1 < -2047 then s1 := -2047;
  s2 := SarInt64(dot2, 16); if s2 > 2047 then s2 := 2047; if s2 < -2047 then s2 := -2047;
  s3 := SarInt64(dot3, 16); if s3 > 2047 then s3 := 2047; if s3 < -2047 then s3 := -2047;
  pr1 := SquashTab[s1]; pr2 := SquashTab[s2]; pr3 := SquashTab[s3];
  { second layer }
  wl := @Wf[MixSel and 255, 0];
  fs := Integer(SarInt64(Int64(s1) * wl[0] + Int64(s2) * wl[1] + Int64(s3) * wl[2] + Int64(256) * wl[3], 16));
  if fs > 2047 then fs := 2047;
  if fs < -2047 then fs := -2047;
  pm := SquashTab[fs];
  p1 := Ap1.Refine(pm, ApCtx and 1023);
  p2 := Ap2.Refine(pm, (ApCtx * 7 + MixSel) and 4095);
  p := (2 * pm + p1 + p2) shr 2;
  if p < 1 then p := 1;
  if p > 4095 then p := 4095;
  Bit := Ac^.Code(Bit, p shl 4);
  if Stat then
    if Bit <> 0 then Cost[StatEl] := Cost[StatEl] - Ln(p / 4096) / Ln(2)
    else Cost[StatEl] := Cost[StatEl] - Ln(1 - p / 4096) / Ln(2);
  if Bit <> 0 then
    for i := 0 to OM_INPUTS - 1 do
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
    for i := 0 to OM_INPUTS - 1 do
    begin
      v := sp[i]^;
      p := v and $FFFF;
      n := v shr 16;
      p := p - ((p * RateTab[n]) shr 16);
      if p < 32 then p := 32;
      if n < 127 then Inc(n);
      sp[i]^ := LongWord(p) or (LongWord(n) shl 16);
    end;
  { |st| <= 2047, |err| <= 4095 * 10: the products fit in 32 bits }
  e1 := ((Bit shl 12) - pr1) * MIX_RATE;
  e2 := ((Bit shl 12) - pr2) * MIX_RATE;
  e3 := ((Bit shl 12) - pr3) * MIX_RATE;
  for i := 0 to OM_INPUTS + 1 do
  begin
    q := st[i];
    w[i] := w[i] + SarLongint(q * e1, 14);
    w2[i] := w2[i] + SarLongint(q * e2, 14);
    w3[i] := w3[i] + SarLongint(q * e3, 14);
  end;
  err := ((Bit shl 12) - pm) * 2;
  wl[0] := wl[0] + Integer(SarInt64(Int64(s1) * err, 14));
  wl[1] := wl[1] + Integer(SarInt64(Int64(s2) * err, 14));
  wl[2] := wl[2] + Integer(SarInt64(Int64(s3) * err, 14));
  wl[3] := wl[3] + Integer(SarInt64(Int64(256) * err, 14));
  Ap1.Update(Bit);
  Ap2.Update(Bit);
  Result := Bit;
end;

{ Weight the original coder gave value X. }
function PdfWeight(C: TOpCoder; X: LongInt): LongInt;
var
  h: LongInt;
begin
  case C.PdfKind of
    pkLogp: if X = 1 then Result := 1 else Result := (1 shl C.PdfParam) - 1;
    pkIcdf:
      if X = 0 then Result := (1 shl C.PdfParam) - C.PdfIcdf[0]
      else Result := LongInt(C.PdfIcdf[X - 1]) - C.PdfIcdf[X];
    pkStep: if X <= C.PdfParam div 2 then Result := 3 else Result := 1;
    pkTri:
      begin
        h := C.PdfParam shr 1;
        if X <= h then Result := X + 1 else Result := C.PdfParam + 1 - X;
      end;
  else Result := 1;
  end;
end;

procedure TOpModel.Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
  Range: LongWord; var V: LongInt);
var
  enc, small: Boolean;
  key, nb, i, bit, node, prev, last, u, th, lo, x, j: LongInt;
  w0, w1: Int64;
  base, bnd: LongWord;
  ar: TArCore;
begin
  enc := not Coder.Encoding;
  StatEl := El;
  key := SymKey(El, Band, Info);
  bnd := LongWord(Band + 1);
  prev := PrevSym[key];
  last := LastInFrame[El];
  base := LongWord(Ord(El)) * 65599 + LongWord(Coder.LM) * 7 + LongWord(Coder.Chans);
  Prior := 0;
  Sel2 := 3000 + (Ord(El) * 32 + (Band + 1)) mod 1000;
  Sel3 := 4100 + Ord(El) * 4 + Coder.LM;
  if El = oeCoarse then
  begin
    { zigzag, then "more than t" up to 15, then 8 bits }
    if enc then
    begin
      if V >= 0 then u := 2 * V else u := -2 * V - 1;
      if u > 15 + 255 then raise EOpus.Create('coarse energy out of range');
    end
    else u := 0;
    Ctx[0] := Hash3(base, bnd + 64 * LongWord(Info), 0);
    Ctx[1] := Hash3(base + 1, 0, LongWord(prev + 1000));
    Ctx[2] := Hash3(base + 2, 0, LongWord(last + 1000));
    Ctx[3] := Hash3(base + 3, bnd * 64, LongWord(Info));
    Ctx[4] := Hash3(base + 4, 0, LongWord(prev + 1000) * 64 + LongWord(last + 1000));
    Ctx[5] := Hash3(base + 5, bnd * 64, LongWord(Info) + LongWord(prev + 1000) * 4);
    Ctx[6] := Hash3(base + 6, 0, LongWord(Coder.FrameLen div 16));
    Ctx[7] := Hash3(base + 7, 0, 0);
    SetSlots;
    th := 0;
    while th < 15 do
    begin
      if enc then bit := Ord(u > th) else bit := 0;
      bit := CodeBit(bit, th, th * 4 + IMinI(3, Abs(last)), th * 32 + LongInt(bnd));
      if bit = 0 then Break;
      Inc(th);
    end;
    if not enc then u := th;
    if th = 15 then
    begin
      node := 1;
      for i := 7 downto 0 do
      begin
        for j := 0 to OM_INPUTS - 1 do Ctx[j] := Hash3(base + 9 + LongWord(j), LongWord(node), LongWord(j));
        SetSlots;
        if enc then bit := ((u - 15) shr i) and 1 else bit := 0;
        bit := CodeBit(bit, 0, 63 * 4, 1000 + i);
        node := node * 2 + bit;
      end;
      if not enc then u := 15 + (node - 256);
    end;
    if not enc then
    begin
      if Odd(u) then V := -(u + 1) div 2 else V := u div 2;
    end;
  end
  else
  begin
    if Range < 2 then raise EOpus.Create('symbol range');
    nb := 0;
    while (LongWord(1) shl nb) < Range do Inc(nb);
    { no symbol of Opus has more values than 2^16; nor more than 16 decisions,
      of 12 bits the dearest }
    if (nb <= 16) and not Stat then
    begin
      Op.El := Ord(El); Op.Base := base; Op.Band := Band; Op.Info := Info; Op.Range := Range; Op.Nb := nb;
      Op.Kind := Ord(Coder.PdfKind); Op.Param := Coder.PdfParam; Op.Icdf := Coder.PdfIcdf;
      Op.Prev := prev; Op.Last := last; Op.Fl16 := Coder.FrameLen div 16;
      if El = oeTheta then Op.PTheta := PrevTheta[Band mod CELT_NB, Info and 31] else Op.PTheta := -1;
      Op.Sel2 := Sel2; Op.Sel3 := Sel3;
      Op.Val := V;
      Ac^.ToC(ar, 64);
      poa_op_sym(Core, ar, Op);
      Ac^.FromC(ar);
      if not enc then V := Op.Val;
      nb := 0;
    end;
    small := nb <= 4;
    node := 1;
    for i := nb - 1 downto 0 do
    begin
      if (small and (i = nb - 1)) or not small then
      begin
        { small alphabets: one hash per symbol, the node picks the slot;
          larger ones: hashed again at every node }
        if small then x := 0 else x := node;
        Ctx[0] := Hash3(base, bnd + 64 * LongWord(Info), LongWord(x));
        Ctx[1] := Hash3(base + 1, LongWord(x), LongWord(prev));
        Ctx[2] := Hash3(base + 2, LongWord(x), LongWord(last));
        Ctx[3] := Hash3(base + 3, bnd * 4096 + LongWord(x), LongWord(prev));
        Ctx[4] := Hash3(base + 4, LongWord(x), LongWord(Info) * 4096 + Range);
        Ctx[5] := Hash3(base + 5, bnd * 4096 + LongWord(x), LongWord(Info) * 1024 + LongWord(last and 1023));
        Ctx[6] := Hash3(base + 6, LongWord(x), LongWord(Coder.FrameLen div 16));
        if El = oeTheta then
          Ctx[7] := Hash3(base + 7, LongWord(x) * 64 + LongWord(PrevTheta[Band mod CELT_NB, Info and 31]), Range * 64 + bnd)
        else
          Ctx[7] := Hash3(base + 7, LongWord(x), Range);
        SetSlots;
      end;
      { prior: the original pdf over the values under this node }
      Prior := 0;
      if (Coder.PdfKind <> pkUniform) or (Range and (Range - 1) <> 0) then
      begin
        lo := (node - (1 shl (nb - 1 - i))) shl (i + 1);
        w0 := 0; w1 := 0;
        x := lo;
        while (x < lo + (1 shl (i + 1))) and (x < LongInt(Range)) do
        begin
          if x < lo + (1 shl i) then Inc(w0, PdfWeight(Coder, x)) else Inc(w1, PdfWeight(Coder, x));
          Inc(x);
        end;
        if w0 + w1 > 0 then
          Prior := Stretch(IMaxI(1, IMinI(4095, Integer((Int64(w1) * 4096) div (w0 + w1)))));
        if w1 = 0 then Prior := -2047;
      end;
      if enc then bit := (V shr i) and 1 else bit := 0;
      if small then x := node else x := 0;
      bit := CodeBit(bit, x, 128 + (Ord(El) and 31) * 4 + IMinI(3, nb - 1 - i), Ord(El) * 32 + (node and 31));
      node := node * 2 + bit;
    end;
    if not enc and (nb > 0) then V := node - (1 shl nb);
  end;
  PrevSym[key] := V;
  LastInFrame[El] := V;
  if (El = oeTheta) and (Band >= 0) and (Range > 1) then
    PrevTheta[Band mod CELT_NB, Info and 31] := (V * 64) div LongInt(Range - 1);
end;

procedure TOpModel.Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer; var Y: array of LongInt);
var
  enc: Boolean;
  j, r, nn, m, mag, bit, a1, a2, a3, pm, dslot, dens, jb, pr: LongInt;
  sge, w: QWord;
  base: LongWord;
  usePrev: Boolean;
  ar: TArCore;
begin
  if not Stat then
  begin
    Op.Base := LongWord(Coder.LM) * 31 + LongWord(Coder.Chans);
    Op.Band := Band; Op.Depth := Depth; Op.N := N; Op.K := K;
    Op.UsePrev := Ord(PrevN[Band, Depth and 15] = N);
    Op.PMag := @PrevMag[Band, Depth and 15, 0];
    Op.Y := @Y[0];
    { at most N + K decisions and K signs, of 12 bits the dearest }
    Ac^.ToC(ar, 2 * (N + 2 * K) + 64);
    poa_op_pulses(Core, ar, Op);
    Ac^.FromC(ar);
    PrevN[Band, Depth and 15] := N;
    Prior := 0;
    Exit;
  end;
  enc := not Coder.Encoding;
  StatEl := oePulses;
  r := K;
  a1 := 0; a2 := 0; a3 := 0;
  dslot := Depth and 15;
  usePrev := PrevN[Band, dslot] = N;
  dens := IMinI(15, (K * 4) div N);
  base := LongWord(Coder.LM) * 31 + LongWord(Coder.Chans);
  for j := 0 to N - 1 do
  begin
    nn := N - j;
    if r = 0 then
    begin
      Y[j] := 0;
      Continue;
    end;
    if nn = 1 then
      mag := r
    else
    begin
      if enc then mag := Abs(Y[j]) else mag := 0;
      if usePrev then pm := PrevMag[Band, dslot, j] else pm := 7;
      jb := (j * 16) div N;
      Ctx[0] := Hash3(base, LongWord(IMinI(r, 31)) * 64 + LongWord(IMinI(nn, 63)), 0);
      Ctx[1] := Hash3(base + 1, LongWord(Band) * 256 + LongWord(jb) * 16 + LongWord(dens), 0);
      Ctx[2] := Hash3(base + 2, LongWord(IMinI(a1, 7)) * 64 + LongWord(IMinI(a2, 7)) * 8, LongWord(IMinI(r, 15)));
      Ctx[3] := Hash3(base + 3, LongWord(pm) * 64 + LongWord(IMinI(a1, 7)) * 8, LongWord(dens));
      Ctx[4] := Hash3(base + 4, LongWord(IMinI(a1, 3)) * 256 + LongWord(IMinI(a2, 3)) * 64 + LongWord(IMinI(a3, 3)) * 16,
        LongWord(IMinI(r, 15)) * 64 + LongWord(IMinI(nn, 63)));
      Ctx[5] := Hash3(base + 5, LongWord(Band) * 64 + LongWord(j and 63), LongWord(pm));
      Ctx[6] := Hash3(base + 6, LongWord(N) * 256 + LongWord(IMinI(K, 255)), LongWord(IMinI(j, 255)));
      Ctx[7] := Hash3(base + 7, LongWord(Depth) * 64 + LongWord(Band), LongWord(dens));
      SetSlots;
      Sel2 := (Band * 16 + IMinI(dens, 15)) * 8 + IMinI(a1, 7);
      Sel3 := (IMinI(r, 31) * 64 + IMinI(nn, 63)) * 2 + Ord(pm < 7);
      sge := VTab[nn, r];
      m := 0;
      while m < r do
      begin
        if m = 0 then w := VTab[nn - 1, r] else w := 2 * VTab[nn - 1, r - m];
        pr := Ratio12(sge - w, sge);
        Prior := StretchTab[pr];
        if enc then bit := Ord(mag > m) else bit := 0;
        bit := CodeBit(bit, IMinI(m, 15), IMinI(m, 3) * 64 + IMinI(15, pr shr 8) * 4 + IMinI(a1, 3),
          IMinI(m, 7) * 128 + IMinI(r, 15) * 8 + IMinI(pm, 7));
        if bit = 0 then Break;
        sge := sge - w;
        Inc(m);
      end;
      mag := m;
    end;
    if mag > 0 then
    begin
      StatEl := oeSign1;
      Prior := 0;
      Ctx[0] := Hash3(base + 20, LongWord(Band) * 256 + LongWord(IMinI(j, 255)), 0);
      Ctx[1] := Hash3(base + 21, LongWord(Ord((j > 0) and (Y[IMaxI(j - 1, 0)] < 0))) * 2 + LongWord(Ord(j > 0)), LongWord(Band));
      Ctx[2] := Hash3(base + 22, 0, 0);
      Ctx[3] := Hash3(base + 23, LongWord(mag), 0);
      Ctx[4] := Hash3(base + 24, LongWord(N), LongWord(j));
      Ctx[5] := Hash3(base + 25, 0, 1);
      Ctx[6] := Hash3(base + 26, 0, 2);
      Ctx[7] := Hash3(base + 27, 0, 3);
      SetSlots;
      Sel2 := 4000 + IMinI(mag, 7);
      Sel3 := 4000 + IMinI(j, 63);
      if enc then bit := Ord(Y[j] < 0) else bit := 0;
      bit := CodeBit(bit, 0, 255, 4000 + IMinI(mag, 7));
      if bit <> 0 then Y[j] := -mag else Y[j] := mag;
      StatEl := oePulses;
    end
    else Y[j] := 0;
    r := r - mag;
    a3 := a2; a2 := a1; a1 := mag;
  end;
  for j := 0 to N - 1 do PrevMag[Band, dslot, j] := IMinI(7, Abs(Y[j]));
  PrevN[Band, dslot] := N;
  Prior := 0;
end;

initialization
  InitV;
end.
