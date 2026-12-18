{ The model for the symbols of Opus CELT frames (see poaopus): context
  mixing over binary decisions, coded with the arithmetic coder of poacm.

  It is a TOpHook. While a frame is read from its packet (the range
  decoder, Coder.Encoding = False) each symbol is encoded here; while a
  frame is written back (the range encoder) each symbol is decoded here and
  handed to the range encoder.

  Pulse vectors are coded one coefficient at a time: the magnitude as a
  run of "more than m" decisions, then the sign. One input of the mixer is
  the probability the original coder gave that decision (every vector with
  the same N and K equally likely), worked out from V(N,K). }
unit poaopmodel;

{$I poa.inc}

interface

uses SysUtils, poacm, poaopus;

const
  OM_INPUTS = 8;

type
  TOpModel = class(TOpHook)
  public
    Ac: ^TArith;
    Stat: Boolean;                   { development: cost per element, in bits }
    StatEl: TOpElem;
    Cost: array[TOpElem] of Double;
    constructor Create(TabBits: Integer);
    procedure Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
      Range: LongWord; var V: LongInt); override;
    procedure Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer;
      var Y: array of LongInt); override;
    procedure StartFrame(Coder: TOpCoder);
  private
    T: array[0..OM_INPUTS - 1] of TCtxTable;
    Ctx: array[0..OM_INPUTS - 1] of LongWord;
    Slots: array[0..OM_INPUTS - 1] of SizeInt;
    Mx: TMixer;
    Ap1, Ap2: TApm;
    Prior: Integer;                  { stretched; 0 = none }
    PrevSym: array[0..4095] of LongInt;       { last value per (element, band, info) }
    LastInFrame: array[TOpElem] of LongInt;   { previous symbol of the element in this frame }
    PrevMag: array[0..CELT_NB - 1, 0..15, 0..OP_MAX_N - 1] of Byte;
    PrevN: array[0..CELT_NB - 1, 0..15] of SmallInt;
    function CodeBit(Bit: Integer; MixSel, ApCtx: Integer): Integer;
    function SymKey(El: TOpElem; Band, Info: Integer): Integer;
  end;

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
  Mx.Init(OM_INPUTS + 2, 64 * 4);
  Ap1.Init(1024);
  Ap2.Init(4096);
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

function TOpModel.SymKey(El: TOpElem; Band, Info: Integer): Integer;
begin
  Result := (Ord(El) * 32 + (Band + 1)) * 8 + (Info and 7);
  Result := Result and 4095;
end;

{ Codes one decision. Ctx[] must hold the context hashes; Prior (stretched)
  is the extra input. Encoding when Ar.Encoding. }
function TOpModel.CodeBit(Bit: Integer; MixSel, ApCtx: Integer): Integer;
var
  i, pm, p1, p2, p: Integer;
begin
  for i := 0 to OM_INPUTS - 1 do
  begin
    Slots[i] := T[i].Slot(Hash3(Ctx[i], LongWord(i), 11));
    Mx.Add(Stretch(T[i].P(Slots[i]) shr 4));
  end;
  Mx.Add(Prior);
  Mx.Add(256);
  pm := Mx.Mix(MixSel);
  p1 := Ap1.Refine(pm, ApCtx and 1023);
  p2 := Ap2.Refine(pm, (ApCtx * 7 + MixSel) and 4095);
  p := (2 * pm + p1 + p2) shr 2;
  if p < 1 then p := 1;
  if p > 4095 then p := 4095;
  Bit := Ac^.Code(Bit, p shl 4);
  if Stat then
    if Bit <> 0 then Cost[StatEl] := Cost[StatEl] - Ln(p / 4096) / Ln(2)
    else Cost[StatEl] := Cost[StatEl] - Ln(1 - p / 4096) / Ln(2);
  Mx.Update(Bit);
  Ap1.Update(Bit);
  Ap2.Update(Bit);
  for i := 0 to OM_INPUTS - 1 do T[i].Update(Slots[i], Bit);
  Result := Bit;
end;

procedure TOpModel.Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
  Range: LongWord; var V: LongInt);
var
  enc: Boolean;
  key, nb, i, bit, node, prev, last, u, th, lo, x: LongInt;
  w0, w1: Int64;
  base, bnd: LongWord;
begin
  enc := not Coder.Encoding;
  StatEl := El;
  key := SymKey(El, Band, Info);
  bnd := LongWord(Band + 1);
  prev := PrevSym[key];
  last := LastInFrame[El];
  base := LongWord(Ord(El)) * 65599 + LongWord(Coder.LM) * 7 + LongWord(Coder.Chans);
  Prior := 0;
  if El = oeCoarse then
  begin
    { zigzag, then "more than th" up to 15, then 8 raw-ish bits }
    if enc then
    begin
      if V >= 0 then u := 2 * V else u := -2 * V - 1;
      if u > 15 + 255 then raise EOpus.Create('coarse energy out of range');
    end
    else u := 0;
    th := 0;
    while th < 15 do
    begin
      Ctx[0] := Hash3(base, bnd + 64 * LongWord(Info), th);
      Ctx[1] := Hash3(base + 1, th, LongWord(prev + 1000));
      Ctx[2] := Hash3(base + 2, th, LongWord(last + 1000));
      Ctx[3] := Hash3(base + 3, bnd * 64 + th, LongWord(Info));
      Ctx[4] := Hash3(base + 4, th, LongWord(prev + 1000) * 64 + LongWord(last + 1000));
      Ctx[5] := Hash3(base + 5, bnd * 64 + th, LongWord(Info));
      Ctx[6] := Hash3(base + 6, th, LongWord(Coder.Storage div 16));
      Ctx[7] := Hash3(base + 7, th, 0);
      if enc then bit := Ord(u > th) else bit := 0;
      bit := CodeBit(bit, th * 4 + IMinI(3, Abs(last)), th * 32 + bnd);
      if bit = 0 then Break;
      Inc(th);
    end;
    if not enc then u := th;
    if th = 15 then
    begin
      node := 1;
      for i := 7 downto 0 do
      begin
        Ctx[0] := Hash3(base + 9, node, 0);
        for nb := 1 to OM_INPUTS - 1 do Ctx[nb] := Hash3(base + 9 + nb, node, nb);
        if enc then bit := ((u - 15) shr i) and 1 else bit := 0;
        bit := CodeBit(bit, 63 * 4, 1000 + i);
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
    node := 1;
    for i := nb - 1 downto 0 do
    begin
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
      Ctx[0] := Hash3(base, bnd + 64 * LongWord(Info), node);
      Ctx[1] := Hash3(base + 1, node, LongWord(prev));
      Ctx[2] := Hash3(base + 2, node, LongWord(last));
      Ctx[3] := Hash3(base + 3, bnd * 4096 + node, LongWord(prev));
      Ctx[4] := Hash3(base + 4, node, LongWord(Info) * 4096 + Range);
      Ctx[5] := Hash3(base + 5, bnd * 4096 + node, LongWord(Info) * 1024 + LongWord(last and 1023));
      Ctx[6] := Hash3(base + 6, node, LongWord(Coder.Storage div 16));
      Ctx[7] := Hash3(base + 7, node, Range);
      if enc then bit := (V shr i) and 1 else bit := 0;
      bit := CodeBit(bit, 128 + (Ord(El) and 31) * 4 + IMinI(3, nb - 1 - i), Ord(El) * 32 + (node and 31));
      node := node * 2 + bit;
    end;
    if not enc then V := node - (1 shl nb);
  end;
  PrevSym[key] := V;
  LastInFrame[El] := V;
end;

procedure TOpModel.Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer; var Y: array of LongInt);
var
  enc: Boolean;
  j, r, nn, m, mag, bit, a1, a2, a3, pm, dslot, dens, jb: LongInt;
  sge, w: QWord;
  base: LongWord;
  usePrev: Boolean;
begin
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
      sge := VTab[nn, r];
      m := 0;
      while m < r do
      begin
        if m = 0 then w := VTab[nn - 1, r] else w := 2 * VTab[nn - 1, r - m];
        Prior := Stretch(Ratio12(sge - w, sge));
        Ctx[0] := Hash3(base, LongWord(IMinI(r, 31)) * 64 + LongWord(IMinI(nn, 63)), m);
        Ctx[1] := Hash3(base + 1, LongWord(Band) * 256 + LongWord(jb) * 16 + LongWord(dens), m);
        Ctx[2] := Hash3(base + 2, LongWord(IMinI(a1, 7)) * 64 + LongWord(IMinI(a2, 7)) * 8 + LongWord(IMinI(m, 7)), LongWord(IMinI(r, 15)));
        Ctx[3] := Hash3(base + 3, LongWord(pm) * 64 + LongWord(IMinI(m, 7)) * 8 + LongWord(IMinI(a1, 7)), LongWord(dens));
        Ctx[4] := Hash3(base + 4, LongWord(IMinI(a1, 3)) * 256 + LongWord(IMinI(a2, 3)) * 64 + LongWord(IMinI(a3, 3)) * 16 + LongWord(IMinI(m, 15)), LongWord(IMinI(r, 15)) * 64 + LongWord(IMinI(nn, 63)));
        Ctx[5] := Hash3(base + 5, LongWord(Band) * 64 + LongWord(j and 63), LongWord(IMinI(m, 7)) * 16 + LongWord(pm));
        Ctx[6] := Hash3(base + 6, LongWord(N) * 256 + LongWord(IMinI(K, 255)), LongWord(m) * 256 + LongWord(IMinI(j, 255)));
        Ctx[7] := Hash3(base + 7, LongWord(Depth) * 64 + LongWord(Band), LongWord(IMinI(m, 7)) * 16 + LongWord(dens));
        if enc then bit := Ord(mag > m) else bit := 0;
        bit := CodeBit(bit, IMinI(m, 3) * 64 + IMinI(15, Ratio12(sge - w, sge) shr 8) * 4 + IMinI(a1, 3),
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
      if enc then bit := Ord(Y[j] < 0) else bit := 0;
      bit := CodeBit(bit, 255, 4000 + IMinI(mag, 7));
      if bit <> 0 then Y[j] := -mag else Y[j] := mag;
    end
    else Y[j] := 0;
    StatEl := oePulses;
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
