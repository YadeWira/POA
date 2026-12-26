{ The model for Vorbis audio packets: codes each event of the walk
  (poavorbis) with the arithmetic coder, predicting it from what came
  before in the same packet, in the other channel and in the previous
  packet.

  A codebook entry is coded as the path down its codebook's tree, one bit
  per node; a node with a single child costs nothing. A raw field is coded
  bit by bit, most significant first. Every bit is predicted by several
  contexts that are mixed:

    0  the codebook (or field) and the node alone
    1  + the position in the spectrum (partition, codeword) and pass
    2  + the previous entry of this channel and pass
    3  + the entry at the same place in the previous packet of the same
         block size
    4  + the entry at the same place in the previous channel of this packet
    5  + the two previous entries
    6  + previous packet and previous channel together

  Encoding and decoding run exactly the same code (CodeEvent); the only
  difference is where the bits come from. }
unit poavbmodel;

{$I poa.inc}
{ POA_FAST: the release build of the model, without range and overflow
  checks (every table index here is masked to the table's size). The test
  builds keep them. }
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$else}
  {$ifopt R-}{$fatal poavbmodel: range checks ($R+) are mandatory}{$endif}
  {$ifopt Q-}{$fatal poavbmodel: overflow checks ($Q+) are mandatory}{$endif}
{$endif}

interface

uses SysUtils, poacm, poavorbis;

const
  VM_INPUTS = 12;
  VM_TAB_BITS = 20;             { the most; smaller inputs get smaller tables (TableBits) }
  VM_HIST_BITS = 18;

type
  { Floor 1 of one channel in the packet being coded, rebuilt as the
    decoder does (step 2 of the specification) from the values coded so
    far, so that later values and the residue can be predicted from it. }
  TFloorTrack = record
    Used: Boolean;
    Fl: ^TFloor1;
    Done: Integer;                    { posts with a final value: 0..Done }
    Raw, Fin: array[0..64] of Integer;
    Curve: array of Byte;             { floor level per spectral bin (0..255) }
  end;

  TVbModel = class
  private
    Setup: ^TVorbisSetup;
    T: array[0..VM_INPUTS - 1] of TCtxTable;
    Mx: TMixer;
    Mx2, Mx3: TMixer;                 { more weight sets, chosen by other contexts }
    Wf: array[0..63, 0..3] of Integer;   { second layer: the three mixers and a bias }
    Sel2, Sel3: Integer;
    Core: TVbCore;
    Apm1, Apm2, Apm3: TApm;
    PrevVal: array of LongWord;       { hash(place, block size) -> value + 1 }
    CurVal: array of LongWord;        { hash(place without channel) -> value + 1, this packet }
    CurCh: array of Byte;             { which channel wrote CurVal }
    CurStamp: array of LongWord;
    Stamp: LongWord;
    BlockFlag: Integer;
    Last1, Last2: array[0..255, 0..7] of LongWord;   { previous entries per channel and pass }
    Ctx: array[0..VM_INPUTS - 1] of LongWord;
    SlotBase: array[0..VM_INPUTS - 1] of SizeInt;  { slot of node 0 for each context }
    Slots: array[0..VM_INPUTS - 1] of SizeInt;
    TailT: TCtxTable;
    Mode: Integer;
    Fl: array[0..255] of TFloorTrack;
    CurvesReady: Boolean;
    PriorSt: Integer;                 { stretched codebook probability of a 1, an input of the mixer }
    PriorP: Integer;                  { the same, not stretched (for VbStats); a field, not a
                                        global: threads that each code a stream would share it }
    { residue values per position of the residue's own vector domain
      (interleaved for type 2), all passes so far, this packet and the
      last packet of each block size }
    Acc: array[0..255] of array of Integer;
    AccUsed: array[0..255] of Integer;
    PrevAcc, PrevAcc2: array[0..1, 0..255] of array of Integer;
    { final floor values of the last packet of each block size (+ 1, 0 = none) }
    PrevFin: array[0..1, 0..255] of array of SmallInt;
    { residue classes (+ 1, 0 = none) per partition: this packet, and the
      last packet of each block size }
    Cls: array[0..255] of array of Byte;
    ClsUsed: array[0..255] of Integer;
    PrevCls: array[0..1, 0..255] of array of Byte;
    procedure CodeClasses(var ac: TArith; var ev: TVbEvent; const r: TResidue; prev, l1: LongWord);
    function ResidueOf(const ev: TVbEvent): Integer;
    function FoldOf(ch, i, fin: Integer): Integer;
    function FloorExpect(ch, i, bf: Integer): Integer;
    function MagQ(m: Integer): LongWord; inline;
    function SQ(v: Integer): LongWord; inline;
    procedure SpanOf(const ev: TVbEvent; out j0, step, s: Integer);
    procedure CodeDigits(var ac: TArith; var ev: TVbEvent; j0, step, s: Integer; prev, other, l1: LongWord);
    function PriorOf(a, b: QWord): Integer;
    procedure SavePartitions;
    procedure FloorStart(ch: Integer);
    procedure FloorAdvance(ch, upto: Integer);
    function FloorPredict(ch, i: Integer): Integer;
    procedure BuildCurves;
    function ResidueLevel(const ev: TVbEvent): Integer;
    function CodeBit(var ac: TArith; bit, node, sel: Integer): Integer;
    function PlaceKey(const ev: TVbEvent; withCh: Boolean): LongWord;
  public
    TabMask: SizeInt;
    TabPtr: array[0..VM_INPUTS - 1] of PLongWord;
    { tabBits: log2 of each context table's slots (TableBits of the input size) }
    procedure SetSlots;
    constructor Create(tabBits: Integer = VM_TAB_BITS);
    procedure SetSetup(var s: TVorbisSetup);
    procedure StartPacket;
    { the packet coded last is done with now, while the setup it was coded
      with still stands: before a header packet replaces that setup }
    procedure EndPacket;
    function UsesSetup(const s: TVorbisSetup): Boolean;
    { Codes ev.Val (encoding) or fills it (decoding). }
    procedure CodeEvent(var ac: TArith; var ev: TVbEvent);
    { The tail of a packet: nbits bits, given (encoding) or read. }
    procedure CodeTail(var ac: TArith; var bits: TBytes; nbits: SizeInt);
  end;

{ Table size for an input of n bytes: about 2 slots per input byte, at
  least 2^16, at most 2^VM_TAB_BITS. Part of the format: the decoder
  derives it from the size in the header. }
function TableBits(n: QWord): Integer;

var
  { Statistics for tuning: bits spent per tag (only when VbStats is set). }
  VbStats: Boolean = False;
  { the bit in C (poacore.c), the same as in Pascal; False: in Pascal }
  VbC: Boolean = True;
  VbLimit: Integer = 60;
  VbDigits: Boolean = True;
  VbMix2Rate: Integer = 2;
  VbApm: Integer = 1;
  DigCost, DigPrior: array[0..7] of Double;
  DigN: array[0..7] of Int64;
  VbMixRate: Integer = 4;
  VbCost: array[TVbTag] of Double;
  VbCount: array[TVbTag] of Int64;
  CurTag: TVbTag;

type
  { Symbols from the model, for the walker when decompressing. }
  TVbModelSource = class(TVbSource)
    Model: TVbModel;
    Ac: ^TArith;
    function Raw(const ev: TVbEvent): LongWord; override;
    function Code(const ev: TVbEvent): Integer; override;
  end;

implementation



function TableBits(n: QWord): Integer;
begin
  Result := 16;
  while (Result < VM_TAB_BITS) and ((QWord(1) shl (Result - 1)) < n) do Inc(Result);
end;

constructor TVbModel.Create(tabBits: Integer);
var
  i, k: Integer;
begin
  inherited Create;
  if tabBits > VM_TAB_BITS then tabBits := VM_TAB_BITS;
  if tabBits < 12 then tabBits := 12;
  TabMask := (SizeInt(1) shl tabBits) - 1;
  for i := 0 to VM_INPUTS - 1 do
  begin
    T[i].Init(tabBits);
    TabPtr[i] := @T[i].S[0];
  end;
  Mx.Init(VM_INPUTS + 2, 16 * 24);
  Mx2.Init(VM_INPUTS + 2, 1024);
  Mx3.Init(VM_INPUTS + 2, 1024);
  for i := 0 to 63 do
  begin
    for k := 0 to 2 do Wf[i, k] := 65536 div 3;
    Wf[i, 3] := 0;
  end;
  { the digit sets start from the codebook's own probability }
  for i := 13 * 16 to 16 * 24 - 1 do
  begin
    for k := 0 to VM_INPUTS + 1 do Mx.W[i * Mx.NIn + k] := 65536 div 32;
    Mx.W[i * Mx.NIn + VM_INPUTS] := 65536;
  end;
  Apm1.Init(16 * 64);
  Apm2.Init(1 shl 14);
  Apm3.Init(1 shl 13);
  for i := 0 to VM_INPUTS - 1 do Core.Tab[i] := TabPtr[i];
  Core.Mask := TabMask;
  Core.Rate := @RateTab[0];
  Core.Stretch := @StretchTab[0];
  Core.Squash := @SquashTab[-2047];
  Core.W1 := @Mx.W[0]; Core.W2 := @Mx2.W[0]; Core.W3 := @Mx3.W[0];
  Core.Wf := @Wf[0, 0];
  Core.Apm1 := @Apm1.T[0]; Core.Apm2 := @Apm2.T[0]; Core.Apm3 := @Apm3.T[0];
  Core.Limit := VbLimit; Core.ApmMode := VbApm; Core.MixRate := VbMixRate; Core.Mix2Rate := VbMix2Rate;
  SetLength(PrevVal, 1 shl VM_HIST_BITS);
  SetLength(CurVal, 1 shl VM_HIST_BITS);
  SetLength(CurCh, 1 shl VM_HIST_BITS);
  SetLength(CurStamp, 1 shl VM_HIST_BITS);
  FillChar(PrevVal[0], Length(PrevVal) * SizeOf(LongWord), 0);
  FillChar(CurStamp[0], Length(CurStamp) * SizeOf(LongWord), 0);
  Stamp := 0;
  TailT.Init(12);
end;

procedure TVbModel.SetSetup(var s: TVorbisSetup);
begin
  VorbisMasses(s);
  Setup := @s;
end;

procedure TVbModel.EndPacket;
var
  c: Integer;
begin
  SavePartitions;
  Mode := -1;
  for c := 0 to 255 do Fl[c].Used := False;
end;

function TVbModel.UsesSetup(const s: TVorbisSetup): Boolean;
begin
  Result := Setup = @s;
end;

procedure TVbModel.StartPacket;
var
  c: Integer;
begin
  SavePartitions;
  Inc(Stamp);
  BlockFlag := 0;
  Mode := -1;
  CurvesReady := False;
  for c := 0 to 255 do Fl[c].Used := False;
  FillChar(Last1, SizeOf(Last1), 0);
  FillChar(Last2, SizeOf(Last2), 0);
end;

{ At the end of a packet: its partition magnitudes become the previous
  ones for its block size, and the per-packet ones are cleared. }
procedure TVbModel.SavePartitions;
var
  c, n, i: Integer;
begin
  if Mode >= 0 then
    for c := 0 to Setup^.Channels - 1 do
    begin
      if Fl[c].Used then
      begin
        n := Length(Fl[c].Fl^.X);
        FloorAdvance(c, n);
        SetLength(PrevFin[BlockFlag, c], n);
        for i := 0 to n - 1 do PrevFin[BlockFlag, c][i] := Fl[c].Fin[i] + 1;
      end
      else
        PrevFin[BlockFlag, c] := nil;
    end;
  for c := 0 to 255 do
  begin
    n := AccUsed[c];
    if n = 0 then Continue;
    PrevAcc2[BlockFlag, c] := Copy(PrevAcc[BlockFlag, c]);
    if Length(PrevAcc[BlockFlag, c]) < n then SetLength(PrevAcc[BlockFlag, c], n);
    Move(Acc[c][0], PrevAcc[BlockFlag, c][0], n * SizeOf(Integer));
    if Length(PrevAcc[BlockFlag, c]) > n then
      FillChar(PrevAcc[BlockFlag, c][n], (Length(PrevAcc[BlockFlag, c]) - n) * SizeOf(Integer), 0);
    FillChar(Acc[c][0], n * SizeOf(Integer), 0);
    AccUsed[c] := 0;
  end;
  for c := 0 to 255 do
  begin
    n := ClsUsed[c];
    if n = 0 then Continue;
    if Length(PrevCls[BlockFlag, c]) < n then SetLength(PrevCls[BlockFlag, c], n);
    Move(Cls[c][0], PrevCls[BlockFlag, c][0], n);
    if Length(PrevCls[BlockFlag, c]) > n then
      FillChar(PrevCls[BlockFlag, c][n], Length(PrevCls[BlockFlag, c]) - n, 0);
    FillChar(Cls[c][0], n, 0);
    ClsUsed[c] := 0;
  end;
end;

{ The residue of the submap of a channel in the current mode, -1 if none. }
function TVbModel.ResidueOf(const ev: TVbEvent): Integer;
var
  m: ^TMapping;
begin
  Result := -1;
  if (Mode < 0) or (ev.Ch >= Setup^.Channels) then Exit;
  m := @Setup^.Mappings[Setup^.Modes[Mode].Mapping];
  Result := m^.SubResidue[m^.Mux[ev.Ch]];
end;

{ A class codeword, coded one class (partition) at a time, each class by
  its bits with the codebook's probability as an input, and the classes
  around it (last packet, lower partitions, the other channel) and the
  last packet's energy there as contexts. }
procedure TVbModel.CodeClasses(var ac: TArith; var ev: TVbEvent; const r: TResidue;
  prev, l1: LongWord);
var
  cpc, ncls, k, q, part, c, oc, nb, b, node, hv, x, sel, pe, j, jn, lvl, pc1, pc2, pp, pn, ocl: Integer;
  e, rest, base: LongWord;
  w: array[0..63] of QWord;
  w1, w0: QWord;
  pw: Int64;
  bf: Integer;
  bk: ^TVorbisBook;

  function PrevC(i: Integer): Integer; inline;
  begin
    if (i >= 0) and (i < Length(PrevCls[bf, c])) then Result := PrevCls[bf, c][i] else Result := 0;
  end;

  function CurC(ch, i: Integer): Integer; inline;
  begin
    if (i >= 0) and (i < Length(Cls[ch])) then Result := Cls[ch][i] else Result := 0;
  end;

begin
  bk := @Setup^.Books[r.ClassBook];
  cpc := bk^.Dims;
  ncls := r.Classes;
  bf := BlockFlag;
  c := ev.Ch;
  { the channel coded before this one in the same partitions, if any }
  oc := -1;
  if c > 0 then oc := c - 1;
  nb := 0;
  while (1 shl nb) < ncls do Inc(nb);
  pw := 1;
  for k := 1 to cpc - 1 do pw := pw * ncls;
  if ac.Encoding then rest := ev.Val else rest := 0;
  e := 0;
  if Length(Cls[c]) < Integer(ev.Pos) + cpc + 2 then SetLength(Cls[c], 2 * (Integer(ev.Pos) + cpc) + 64);
  if not CurvesReady then BuildCurves;
  for k := 0 to cpc - 1 do
  begin
    part := Integer(ev.Pos) + k;
    { what the codebook says: mass of each class given those before }
    for x := 0 to ncls - 1 do
      w[x] := r.ClassMass[k][e * LongWord(ncls) + LongWord(x)];
    { last packet's energy in this partition }
    pe := 0;
    j := r.RBegin + part * r.PartSize;
    jn := j + r.PartSize;
    if jn > Length(PrevAcc[bf, c]) then jn := Length(PrevAcc[bf, c]);
    while j < jn do begin pe := pe + Abs(PrevAcc[bf, c][j]); Inc(j); end;
    lvl := 0;
    if Fl[c].Used and (Length(Fl[c].Curve) > 0) then
    begin
      j := (r.RBegin + part * r.PartSize + r.PartSize div 2);
      if r.RType = 2 then j := j div Setup^.Channels;
      if j < Length(Fl[c].Curve) then lvl := Fl[c].Curve[j];
    end;
    pc1 := CurC(c, part - 1);
    pc2 := CurC(c, part - 2);
    pp := PrevC(part);
    pn := PrevC(part - 1) + 64 * PrevC(part + 1);
    if oc >= 0 then ocl := CurC(oc, part) else ocl := 0;
    base := Hash3(LongWord(r.ClassBook) or (LongWord(bf) shl 8), 55, 21);
    Ctx[0] := Hash3(base, LongWord(pp), 1);
    Ctx[1] := Hash3(base, LongWord(pp) or (LongWord(pc1) shl 8), 2);
    Ctx[2] := Hash3(base, LongWord(pc1) or (LongWord(pc2) shl 8), 3);
    Ctx[3] := Hash3(base, LongWord(pp) or (LongWord(pn) shl 8), 4);
    Ctx[4] := Hash3(base, LongWord(ocl) or (LongWord(pp) shl 8), 5);
    Ctx[5] := Hash3(base, MagQ(pe) or (LongWord(pp) shl 8), 6);
    Ctx[6] := Hash3(base, MagQ(pe) or (LongWord(lvl shr 3) shl 8), 7);
    Ctx[7] := Hash3(base, LongWord(part) or (LongWord(pp) shl 16), 8);
    Ctx[8] := Hash3(base, LongWord(k) or (e shl 4), prev + 12);
    Ctx[9] := Hash3(base, LongWord(lvl shr 4) or (LongWord(pp) shl 8) or (LongWord(pc1) shl 16), 14);
    Ctx[10] := Hash3(base, MagQ(pe) or (LongWord(pc1) shl 8), 15);
    Ctx[11] := Hash3(base, 0, 16);
    SetSlots;
    if ac.Encoding then q := (rest div LongWord(pw)) mod LongWord(ncls) else q := 0;
    { the class, high bit first, skipping what the codebook rules out }
    hv := 0;
    node := 1;
    for b := nb - 1 downto 0 do
    begin
      w0 := 0; w1 := 0;
      for x := 0 to ncls - 1 do
        if (x shr (b + 1)) = hv then
        begin
          if ((x shr b) and 1) <> 0 then w1 := w1 + w[x] else w0 := w0 + w[x];
        end;
      if (w0 = 0) and (w1 = 0) then
      begin
        { damaged input: take the lower half if it holds a class }
        x := 0;
        if (hv * 2) * (1 shl b) >= ncls then x := 1;
      end
      else if w1 = 0 then x := 0
      else if w0 = 0 then x := 1
      else
      begin
        x := (q shr b) and 1;
        PriorSt := PriorOf(w1, w0);
        sel := 256 + (node and 15) + 16 * Integer(MagQ(pe) shr 2);
        if sel > 16 * 24 - 1 then sel := 16 * 24 - 1;
        Sel2 := 768 + ((r.ClassBook and 15) * 16 + (node and 15)) and 255;
        Sel3 := 768 + (pp * 16 + (node and 15)) and 255;
        x := CodeBit(ac, x, node, sel);
      end;
      hv := hv * 2 + x;
      node := node * 2 + x;
    end;
    if hv >= ncls then hv := ncls - 1;
    q := hv;
    e := e * LongWord(ncls) + LongWord(q);
    pw := pw div ncls;
    if pw < 1 then pw := 1;
    if ac.Encoding then rest := rest mod LongWord(pw * ncls);
    Cls[c][part] := q + 1;
    if ClsUsed[c] <= part then ClsUsed[c] := part + 1;
  end;
  PriorSt := 0;
  ev.Val := e;
end;

{ A signed value (1/16 units) as a small level with its sign. }
function TVbModel.SQ(v: Integer): LongWord;
begin
  if v < 0 then Result := MagQ(-v) or 32 else Result := MagQ(v);
end;

{ Where a residue vector lies in its residue's vector domain
  (interleaved for type 2): first position, stride between its values. }
procedure TVbModel.SpanOf(const ev: TVbEvent; out j0, step, s: Integer);
var
  m: ^TMapping;
  r: ^TResidue;
  sm, c, nch: Integer;
begin
  m := @Setup^.Mappings[Setup^.Modes[Mode].Mapping];
  sm := m^.Mux[ev.Ch];
  r := @Setup^.Residues[m^.SubResidue[sm]];
  s := 1;
  if r^.RType = 2 then
  begin
    nch := 0;
    for c := 0 to Setup^.Channels - 1 do
      if m^.Mux[c] = sm then Inc(nch);
    if nch > 0 then s := nch;
  end;
  if r^.RType = 0 then
  begin
    step := r^.PartSize div Setup^.Books[ev.Book].Dims;
    j0 := r^.RBegin + Integer(ev.Pos) * r^.PartSize + ev.Sub;
  end
  else
  begin
    step := 1;
    j0 := r^.RBegin + Integer(ev.Pos) * r^.PartSize + Integer(ev.Sub) * Setup^.Books[ev.Book].Dims;
  end;
end;

{ The codebook's probability that a decision is 1: a against b (masses). }
function TVbModel.PriorOf(a, b: QWord): Integer;
var
  p: QWord;
begin
  p := (a shl 12) div (a + b);
  if p < 1 then p := 1;
  if p > 4095 then p := 4095;
  PriorP := p;
  Result := StretchTab[p];
end;

{ A grid book's Pri, PriOff and PriZ, from its Mass. At most three times
  as many values as Mass has cells, of a quarter of their size. }
procedure BookPriors(var bk: TVorbisBook);
var
  k, d, n, pw, lv: Integer;
begin
  lv := bk.LookupValues;
  bk.PriZ := 0;
  for d := 1 to lv - 1 do
    if Abs(bk.ValQ[bk.ByRank[d]]) < Abs(bk.ValQ[bk.ByRank[bk.PriZ]]) then bk.PriZ := d;
  SetLength(bk.PriOff, bk.Dims);
  n := 0;
  pw := 1;
  for k := 0 to bk.Dims - 1 do
  begin
    bk.PriOff[k] := n;
    Inc(n, pw * (lv + 2));
    if k < bk.Dims - 1 then pw := pw * lv;
  end;
  SetLength(bk.Pri, n);
  poa_vb_prior(@StretchTab[0], lv, bk.Dims, bk.PriZ, @bk.ByRank[0], @bk.Mass[0], @bk.Pri[0]);
end;

{ A residue vector of a grid book, coded one value (digit) at a time:
  zero or not, sign, then how far from zero. Each decision has the
  codebook's own probability for it (from the lengths of the entries
  still possible) as an input of the mixer, and the values around it
  (lower bins, the other channel, earlier passes, the last packet, the
  floor) as contexts. The entry is the digits, so this is exact. }
procedure TVbModel.CodeDigits(var ac: TArith; var ev: TVbEvent; j0, step, s: Integer;
  prev, other, l1: LongWord);
var
  bk: ^TVorbisBook;
  m: ^TMapping;
  sm, c, nch, ci, j, k, lv, z, d, rest, bit, b2, tv, mg, sel, bin, flv, i, x, dd, nv, nzc: Integer;
  chs: array[0..255] of Integer;
  w: array[0..63] of QWord;
  a1, a2, ap, e0, e1, pv, pvn, prevd: Integer;
  base, e, pw: LongWord;
  bf: Integer;
  wz, wnz, wup, wdn, wthis, wfar: QWord;
  ar: TArCore;
  g: TDigCore;
  cv: array[0..255] of PByte;
  ncv: array[0..255] of PtrInt;
  pz, pzP: Integer;

  function AccAt(i: Integer): Integer; inline;
  begin
    if (i >= 0) and (i < Length(Acc[ev.Ch])) then Result := Acc[ev.Ch][i] else Result := 0;
  end;

  function PrevAt(i: Integer): Integer; inline;
  begin
    if (i >= 0) and (i < Length(PrevAcc[bf, ev.Ch])) then Result := PrevAcc[bf, ev.Ch][i] else Result := 0;
  end;

begin
  bk := @Setup^.Books[ev.Book];
  m := @Setup^.Mappings[Setup^.Modes[Mode].Mapping];
  sm := m^.Mux[ev.Ch];
  bf := BlockFlag;
  lv := bk^.LookupValues;
  nch := 0;
  if s > 1 then
    for c := 0 to Setup^.Channels - 1 do
      if m^.Mux[c] = sm then begin chs[nch] := c; Inc(nch); end;
  if nch = 0 then begin nch := 1; chs[0] := ev.Ch; s := 1; end;
  if Length(Acc[ev.Ch]) < j0 + step * bk^.Dims + 2 * s + 2 then
    SetLength(Acc[ev.Ch], 2 * (j0 + step * bk^.Dims) + 64);
  if not CurvesReady then BuildCurves;
  if VbC then
  begin
    { the rest of this procedure, in C (poacore.c) }
    if bk^.PriOff = nil then BookPriors(bk^);
    for c := 0 to nch - 1 do
      if Fl[chs[c]].Used then
      begin
        cv[c] := PByte(Fl[chs[c]].Curve);
        ncv[c] := Length(Fl[chs[c]].Curve);
      end
      else
      begin
        cv[c] := nil;
        ncv[c] := 0;
      end;
    { a value is at most 65 decisions, of 12 bits at most each }
    if ac.Encoding and (ac.BufPos + 128 * SizeInt(bk^.Dims) + 64 > Length(ac.Buf)) then
      SetLength(ac.Buf, 2 * Length(ac.Buf) + 128 * SizeInt(bk^.Dims) + 64);
    ar.X1 := ac.X1; ar.X2 := ac.X2; ar.X := ac.X;
    ar.Enc := Ord(ac.Encoding);
    ar.Buf := PByte(ac.Buf); ar.Pos := ac.BufPos; ar.Len := Length(ac.Buf);
    ar.Bad := 0;
    g.Dims := bk^.Dims; g.Lv := lv; g.Z := bk^.PriZ;
    g.S := s; g.Nch := nch; g.J0 := j0; g.Step := step;
    g.Book := ev.Book; g.Pass := ev.Pass; g.Shift := 32 - T[0].Bits;
    g.Sel2 := Sel2; g.Sel3 := Sel3;
    g.Prev := prev; g.Val := ev.Val;
    g.ValQ := @bk^.ValQ[0]; g.ByRank := @bk^.ByRank[0];
    g.Pri := @bk^.Pri[0]; g.PriOff := @bk^.PriOff[0];
    g.Acc := @Acc[ev.Ch][0]; g.NAcc := Length(Acc[ev.Ch]);
    g.PAcc := PLongInt(PrevAcc[bf, ev.Ch]); g.NPAcc := Length(PrevAcc[bf, ev.Ch]);
    g.PAcc2 := PLongInt(PrevAcc2[bf, ev.Ch]); g.NPAcc2 := Length(PrevAcc2[bf, ev.Ch]);
    g.Curve := @cv[0]; g.NCurve := @ncv[0];
    poa_vb_digits(Core, ar, g);
    if ar.Bad <> 0 then raise EPoaFormat.Create('damaged stream (read past its end)');
    ac.X1 := ar.X1; ac.X2 := ar.X2; ac.X := ar.X; ac.BufPos := ar.Pos;
    Sel2 := g.Sel2; Sel3 := g.Sel3;
    j := j0 + (bk^.Dims - 1) * step;
    if AccUsed[ev.Ch] <= j then AccUsed[ev.Ch] := j + 1;
    PriorSt := 0;
    ev.Val := g.Val;
    Exit;
  end;
  { z: the rank of the value nearest to zero }
  z := 0;
  for d := 1 to lv - 1 do
    if Abs(bk^.ValQ[bk^.ByRank[d]]) < Abs(bk^.ValQ[bk^.ByRank[z]]) then z := d;
  if ac.Encoding then rest := ev.Val else rest := 0;
  e := 0;
  pw := 1;
  prevd := 0;
  nzc := 0;
  for k := 0 to bk^.Dims - 1 do
  begin
    j := j0 + k * step;
    if s > 1 then begin ci := j mod nch; bin := j div nch; end
    else begin ci := 0; bin := j; end;
    c := chs[ci];
    if Fl[c].Used and (bin < Length(Fl[c].Curve)) then flv := Fl[c].Curve[bin] else flv := 0;
    { what the codebook says about this digit }
    for d := 0 to lv - 1 do
      w[d] := bk^.Mass[k][e + LongWord(bk^.ByRank[d]) * pw];
    wz := w[z];
    wnz := 0;
    for d := 0 to lv - 1 do if d <> z then wnz := wnz + w[d];
    if wz + wnz = 0 then begin w[z] := 1; wz := 1; end;   { damaged input: anything decodes }
    nv := 0;
    for d := 0 to lv - 1 do if w[d] <> 0 then begin Inc(nv); x := d; end;
    if nv <= 1 then
    begin
      { forced by the codebook: nothing to code }
      if nv = 0 then x := z;
      d := x;
      if ac.Encoding then rest := rest div lv;
    end
    else
    begin
    a1 := AccAt(j - s);
    a2 := AccAt(j - 2 * s);
    if nch > 1 then
    begin
      if ci > 0 then ap := AccAt(j - 1) else ap := AccAt(j + 1);
    end
    else ap := 0;
    e0 := Acc[ev.Ch][j];
    e1 := AccAt(j + s);
    pv := PrevAt(j);
    pvn := Abs(PrevAt(j - s)) + Abs(PrevAt(j + s));
    pz := PriorOf(wnz, wz);
    pzP := PriorP;
    base := Hash3(LongWord(ev.Book) or (LongWord(ci) shl 16) or (LongWord(ev.Pass and 7) shl 20), 77, 13);
    Ctx[2] := Hash3(base, e or (LongWord(k) shl 24), prev * 3 + 3);
    Ctx[3] := Hash3(base, LongWord(bin shr 1) or (LongWord(Ord(e = 0)) shl 20), 4);
    Ctx[4] := Hash3(base, SQ(a1) or (SQ(a2) shl 6) or (SQ(AccAt(j - 3 * s)) shl 12), 5);
    Ctx[5] := Hash3(base, SQ(e0) or (SQ(e1) shl 6), 6);
    Ctx[6] := Hash3(base, SQ(pv) or (MagQ(pvn) shl 6), 7);
    Ctx[7] := Hash3(base, SQ(ap) or (SQ(a1) shl 6), 8);
    Ctx[8] := Hash3(base, LongWord(bin shr 3), SQ(pv) + 64 * SQ(a1) + 99);
    Ctx[9] := Hash3(base, LongWord(nzc) or (LongWord(k) shl 4) or (SQ(pv) shl 8), 14);
    if (j < Length(PrevAcc2[bf, ev.Ch])) then x := PrevAcc2[bf, ev.Ch][j] else x := 0;
    Ctx[10] := Hash3(base, SQ(x) or (SQ(pv) shl 6) or (SQ(a1) shl 12), 15);
    Ctx[11] := Hash3(base, MagQ(Abs(a1) + Abs(a2) + Abs(AccAt(j - 3 * s)) + Abs(ap)) or
      (LongWord(flv shr 3) shl 6) or (MagQ(pvn) shl 11), 16);
    Ctx[1] := Hash3(base, LongWord(bin shr 2), SQ(e0) + 64 * SQ(ap) + 98);
    Ctx[0] := Hash3(base, e or (LongWord(k) shl 24), LongWord(bin shr 5) + 1);
    SetSlots;
    mg := MagQ(Abs(a1) + Abs(ap) + Abs(pv));
    if mg > 15 then mg := 15;
    x := MagQ(Abs(e0) + Abs(pv)); if x > 31 then x := 31;
    Sel3 := ((pz + 2048) shr 7) * 32 + x;
    if ac.Encoding then
    begin
      x := rest mod lv;
      rest := rest div lv;
      d := 0;
      while bk^.ByRank[d] <> x do Inc(d);
    end
    else d := z;
    { zero or not }
    sel := 13 * 16 + mg;
    if wz = 0 then bit := 1
    else if wnz = 0 then bit := 0
    else
    begin
      bit := Ord(d <> z);
      PriorSt := pz;
      PriorP := pzP;
      Sel2 := (ev.Book and 15) * 64 + (bin shr 4) and 63;
      bit := CodeBit(ac, bit, 0, sel);
    end;
    if bit = 0 then d := z
    else
    begin
      wup := 0; wdn := 0;
      for x := 0 to lv - 1 do
        if x > z then wup := wup + w[x] else if x < z then wdn := wdn + w[x];
      sel := 13 * 16 + 16 + mg;
      if wdn = 0 then bit := 1
      else if wup = 0 then bit := 0
      else
      begin
        bit := Ord(d > z);
        PriorSt := PriorOf(wup, wdn);
        Sel2 := (ev.Book and 31) * 32 + 1 + Ord(ap > 0) + 2 * Ord(ap < 0);
        bit := CodeBit(ac, bit, 1, sel);
      end;
      sel := 13 * 16 + 32 + mg;
      if bit <> 0 then begin tv := d - z - 1; wfar := wup; end
      else begin tv := z - d - 1; wfar := wdn; end;
      { unary over the distances, skipping those the codebook rules out }
      i := 0;
      repeat
        if bit <> 0 then dd := z + 1 + i else dd := z - 1 - i;
        wthis := w[dd];
        wfar := wfar - wthis;
        if wfar = 0 then Break;
        if wthis <> 0 then
        begin
          if ac.Encoding then b2 := Ord(tv > i) else b2 := 0;
          PriorSt := PriorOf(wfar, wthis);
          Sel2 := (ev.Book and 31) * 32 + 4 + 2 * (i and 7) + bit + 16 * Ord(i > 7);
          if i < 12 then b2 := CodeBit(ac, b2, 2 + 2 * i + bit, sel)
          else b2 := CodeBit(ac, b2, 2 + 24 + bit, sel);
          if b2 = 0 then Break;
        end;
        Inc(i);
      until False;
      if bit <> 0 then d := z + 1 + i else d := z - 1 - i;
    end;
    end;
    d := bk^.ByRank[d];
    e := e + LongWord(d) * pw;
    pw := pw * LongWord(lv);
    prevd := bk^.ValQ[d];
    if (prevd <> 0) and (nzc < 15) then Inc(nzc);
    Acc[ev.Ch][j] := Acc[ev.Ch][j] + bk^.ValQ[d];
    if Abs(Acc[ev.Ch][j]) > 1 shl 24 then Acc[ev.Ch][j] := 0;
    if AccUsed[ev.Ch] <= j then AccUsed[ev.Ch] := j + 1;
  end;
  PriorSt := 0;
  ev.Val := e;
end;

{ A magnitude (1/16 units) as a small level: about two steps per octave. }
function TVbModel.MagQ(m: Integer): LongWord;
var
  l: LongWord;
begin
  if m <= 0 then Exit(0);
  if m <= 3 then Exit(LongWord(m and 1) + 1);
  l := BsrDWord(LongWord(m)) - 1;      { the l with 2 <= m shr l <= 3 }
  Result := 2 * l + LongWord((m shr l) and 1) + 1;
  if Result > 31 then Result := 31;
end;

function TVbModel.PlaceKey(const ev: TVbEvent; withCh: Boolean): LongWord;
var
  c: LongWord;
begin
  if withCh then c := ev.Ch else c := 0;
  Result := Hash3(LongWord(Ord(ev.Tag)) or (LongWord(ev.Pass) shl 8) or (c shl 16) or
                  (LongWord(BlockFlag) shl 24),
                  LongWord(ev.Pos) or (LongWord(ev.Sub) shl 16), LongWord(ev.Book) and $FFFF);
end;

{ ---- floor tracking ---- }

function RenderPoint(x0, y0, x1, y1, x: Integer): Integer;
var
  dy, adx, ady, err, off: Integer;
begin
  dy := y1 - y0;
  adx := x1 - x0;
  if adx <= 0 then Exit(y0);
  ady := Abs(dy);
  err := ady * (x - x0);
  off := err div adx;
  if dy < 0 then Result := y0 - off else Result := y0 + off;
end;

procedure TVbModel.FloorStart(ch: Integer);
var
  m: ^TMapping;
  f: ^TFloor;
begin
  Fl[ch].Used := False;
  Fl[ch].Fl := nil;
  if (Mode < 0) or (ch >= Setup^.Channels) then Exit;
  m := @Setup^.Mappings[Setup^.Modes[Mode].Mapping];
  f := @Setup^.Floors[m^.SubFloor[m^.Mux[ch]]];
  if f^.FType <> 1 then Exit;
  Fl[ch].Used := True;
  Fl[ch].Fl := @f^.F1;
  Fl[ch].Done := -1;
  FillChar(Fl[ch].Raw, SizeOf(Fl[ch].Raw), 0);
end;

{ The value predicted for post i from its two neighbours' final values. }
function TVbModel.FloorPredict(ch, i: Integer): Integer;
var
  f: ^TFloor1;
begin
  f := Fl[ch].Fl;
  Result := RenderPoint(f^.X[f^.LowN[i]], Fl[ch].Fin[f^.LowN[i]],
                        f^.X[f^.HighN[i]], Fl[ch].Fin[f^.HighN[i]], f^.X[i]);
end;

{ The value that would code final value fin at post i (i >= 2) given
  what is known now: the inverse of step 2 of the floor. }
function TVbModel.FoldOf(ch, i, fin: Integer): Integer;
var
  f: ^TFloor1;
  pred, hiroom, loroom, room, d: Integer;
begin
  f := Fl[ch].Fl;
  pred := FloorPredict(ch, i);
  hiroom := f^.Range - pred;
  loroom := pred;
  if hiroom < loroom then room := hiroom * 2 else room := loroom * 2;
  d := fin - pred;
  if d = 0 then Result := 0
  else if (d > 0) and (2 * d < room) then Result := 2 * d
  else if (d < 0) and (-2 * d - 1 < room) then Result := -2 * d - 1
  else if hiroom > loroom then Result := fin - pred + loroom
  else Result := pred - fin + hiroom - 1;
  if Result < 0 then Result := 0;
  if Result > 1023 then Result := 1023;
end;

{ FoldOf the final value the last packet of block size bf had at post i
  of channel ch, + 1; 0 if none. }
function TVbModel.FloorExpect(ch, i, bf: Integer): Integer;
begin
  Result := 0;
  if (i < Length(PrevFin[bf, ch])) and (PrevFin[bf, ch][i] > 0) and
     (Length(PrevFin[bf, ch]) = Length(Fl[ch].Fl^.X)) then
    Result := FoldOf(ch, i, PrevFin[bf, ch][i] - 1) + 1;
end;

{ Final values for posts Done+1 .. upto-1 (posts never coded count as 0). }
procedure TVbModel.FloorAdvance(ch, upto: Integer);
var
  f: ^TFloor1;
  i, pred, val, hiroom, loroom, room, fin: Integer;
begin
  f := Fl[ch].Fl;
  if upto > Length(f^.X) then upto := Length(f^.X);
  for i := Fl[ch].Done + 1 to upto - 1 do
  begin
    if i < 2 then
      fin := Fl[ch].Raw[i]
    else
    begin
      pred := FloorPredict(ch, i);
      val := Fl[ch].Raw[i];
      hiroom := f^.Range - pred;
      loroom := pred;
      if hiroom < loroom then room := hiroom * 2 else room := loroom * 2;
      if val = 0 then
        fin := pred
      else if val >= room then
      begin
        if hiroom > loroom then fin := val - loroom + pred
        else fin := pred - val + hiroom - 1;
      end
      else if Odd(val) then
        fin := pred - (val + 1) div 2
      else
        fin := pred + val div 2;
    end;
    if fin < 0 then fin := 0;
    if fin > 255 then fin := 255;
    Fl[ch].Fin[i] := fin;
    Fl[ch].Done := i;
  end;
end;

procedure TVbModel.BuildCurves;
var
  ch, n, k, b, e, y0, y1, dy, adx, v, q, r, dq, dr, mult: Integer;
  f: ^TFloor1;
  cv: PByte;
begin
  CurvesReady := True;
  if BlockFlag <> 0 then n := Setup^.Block1 div 2 else n := Setup^.Block0 div 2;
  for ch := 0 to Setup^.Channels - 1 do
  begin
    if not Fl[ch].Used then Continue;
    f := Fl[ch].Fl;
    FloorAdvance(ch, Length(f^.X));
    SetLength(Fl[ch].Curve, n);
    cv := PByte(Fl[ch].Curve);
    mult := f^.Multiplier;
    { post to post, RenderPoint's values one after the other: the line's
      y0 +- (|dy| * (b - x0)) div adx, its quotient and remainder carried
      from bin to bin. The first post is at 0 and no two are at the same
      place, so the posts cover every bin up to the last one's. }
    b := 0;
    for k := 0 to High(f^.Sorted) do
    begin
      if b >= n then Break;
      y0 := Fl[ch].Fin[f^.Sorted[k]] * mult;
      if k < High(f^.Sorted) then
      begin
        e := f^.X[f^.Sorted[k + 1]];
        y1 := Fl[ch].Fin[f^.Sorted[k + 1]] * mult;
      end
      else
      begin
        e := n;                      { level from the last post on }
        y1 := y0;
      end;
      adx := e - b;
      if adx <= 0 then Continue;
      dy := y1 - y0;
      dq := Abs(dy) div adx;
      dr := Abs(dy) mod adx;
      q := 0;
      r := 0;
      if e > n then e := n;
      while b < e do
      begin
        if dy < 0 then v := y0 - q else v := y0 + q;
        if v < 0 then v := 0;
        if v > 255 then v := 255;
        cv[b] := v;
        Inc(b);
        Inc(q, dq);
        Inc(r, dr);
        if r >= adx then
        begin
          Dec(r, adx);
          Inc(q);
        end;
      end;
    end;
  end;
end;

{ The floor level where a residue partition lies (0..255). }
function TVbModel.ResidueLevel(const ev: TVbEvent): Integer;
var
  m: ^TMapping;
  r: ^TResidue;
  sm, c, nch, idx, bin, v: Integer;
begin
  Result := 0;
  if Mode < 0 then Exit;
  if not CurvesReady then BuildCurves;
  m := @Setup^.Mappings[Setup^.Modes[Mode].Mapping];
  if ev.Ch >= Setup^.Channels then Exit;
  sm := m^.Mux[ev.Ch];
  r := @Setup^.Residues[m^.SubResidue[sm]];
  idx := r^.RBegin + Integer(ev.Pos) * r^.PartSize + r^.PartSize div 2;
  if r^.RType = 2 then
  begin
    nch := 0;
    for c := 0 to Setup^.Channels - 1 do
      if m^.Mux[c] = sm then Inc(nch);
    if nch = 0 then Exit;
    bin := idx div nch;
    for c := 0 to Setup^.Channels - 1 do
      if (m^.Mux[c] = sm) and Fl[c].Used and (bin < Length(Fl[c].Curve)) then
      begin
        v := Fl[c].Curve[bin];
        if v > Result then Result := v;
      end;
  end
  else if Fl[ev.Ch].Used and (idx < Length(Fl[ev.Ch].Curve)) then
    Result := Fl[ev.Ch].Curve[idx];
end;

{ One bit: every table's prediction, mixed, refined by the APM, coded,
  then everything updated. Written out in full (no calls into poacm in
  the loops) because this is where the time goes. }
{ SlotBase from Ctx }
procedure TVbModel.SetSlots;
var
  i: Integer;
begin
  for i := 0 to VM_INPUTS - 1 do
  begin
    SlotBase[i] := T[i].Slot(Hash3(Ctx[i], LongWord(i), 7));
    Core.Base[i] := SlotBase[i];
  end;
end;

function TVbModel.CodeBit(var ac: TArith; bit, node, sel: Integer): Integer;
var
  i, pr, pa, pa2, pa3, p, n, err, q, p1, p2, p3, s1, s2, s3, fs, e1, e2, e3: Integer;
  st: array[0..VM_INPUTS + 1] of Integer;
  sp: array[0..VM_INPUTS - 1] of PLongWord;
  dot, dot2, dot3: Int64;
  w, w2, w3, wl: PInteger;
  v: LongWord;
  dc: Double;
begin
  if VbC then
  begin
    Core.PriorSt := PriorSt;
    q := poa_vb_predict(Core, node, sel, Sel2, Sel3);
    Result := ac.Code(bit, q * 16);
    poa_vb_update(Core, Result);
    Exit;
  end;
  dot := 0; dot2 := 0; dot3 := 0;
  w := @Mx.W[sel * Mx.NIn];
  w2 := @Mx2.W[(Sel2 and 1023) * Mx2.NIn];
  w3 := @Mx3.W[(Sel3 and 1023) * Mx3.NIn];
  for i := 0 to VM_INPUTS - 1 do
  begin
    sp[i] := @TabPtr[i][(SlotBase[i] + node) and TabMask];
    q := StretchTab[(sp[i]^ and $FFFF) shr 4];
    st[i] := q;
    dot := dot + Int64(q) * w[i];
    dot2 := dot2 + Int64(q) * w2[i];
    dot3 := dot3 + Int64(q) * w3[i];
  end;
  st[VM_INPUTS] := PriorSt;
  st[VM_INPUTS + 1] := 256;
  for i := VM_INPUTS to VM_INPUTS + 1 do
  begin
    dot := dot + Int64(st[i]) * w[i];
    dot2 := dot2 + Int64(st[i]) * w2[i];
    dot3 := dot3 + Int64(st[i]) * w3[i];
  end;
  s1 := SarInt64(dot, 16); if s1 > 2047 then s1 := 2047; if s1 < -2047 then s1 := -2047;
  s2 := SarInt64(dot2, 16); if s2 > 2047 then s2 := 2047; if s2 < -2047 then s2 := -2047;
  s3 := SarInt64(dot3, 16); if s3 > 2047 then s3 := 2047; if s3 < -2047 then s3 := -2047;
  p1 := SquashTab[s1]; p2 := SquashTab[s2]; p3 := SquashTab[s3];
  { second layer }
  wl := @Wf[(sel shr 4) and 63, 0];
  fs := Integer(SarInt64(Int64(s1) * wl[0] + Int64(s2) * wl[1] + Int64(s3) * wl[2] + Int64(256) * wl[3], 16));
  if fs > 2047 then fs := 2047;
  if fs < -2047 then fs := -2047;
  pr := SquashTab[fs];
  pa := Apm1.Refine(pr, (sel * 4 + (node and 3)) and (16 * 64 - 1));
  if VbApm = 0 then q := (pr + 3 * pa) div 4
  else
  begin
    i := node; if i > 15 then i := 15;
    pa2 := Apm2.Refine(pr, ((Sel2 and 1023) * 16 + i) and (1 shl 14 - 1));
    pa3 := Apm3.Refine(pr, ((Sel3 and 1023) * 8 + (node and 7)) and (1 shl 13 - 1));
    case VbApm of
      1: q := (2 * pr + 2 * pa + 2 * pa2 + 2 * pa3) div 8;
      2: q := (pr + 3 * pa + 2 * pa2 + 2 * pa3) div 8;
      3: q := (2 * pr + 2 * pa + 3 * pa2 + pa3) div 8;
    else q := (pr + pa + pa2 + pa3) div 4;
    end;
  end;
  Result := ac.Code(bit, q * 16);
  if VbStats then
  begin
    if Result <> 0 then dc := - Ln(q / 4096) / Ln(2) else dc := - Ln(1 - q / 4096) / Ln(2);
    VbCost[CurTag] := VbCost[CurTag] + dc;
    if sel >= 13 * 16 then
    begin
      i := (sel - 13 * 16) div 16;
      DigCost[i] := DigCost[i] + dc;
      if Result <> 0 then dc := - Ln(PriorP / 4096) / Ln(2) else dc := - Ln(1 - PriorP / 4096) / Ln(2);
      DigPrior[i] := DigPrior[i] + dc;
      Inc(DigN[i]);
    end;
  end;
  { tables }
  if Result <> 0 then
    for i := 0 to VM_INPUTS - 1 do
    begin
      v := sp[i]^;
      p := v and $FFFF;
      n := v shr 16;
      p := p + (((65535 - p) * RateTab[n]) shr 16);
      if p > 65503 then p := 65503;
      if n < VbLimit then Inc(n);
      sp[i]^ := LongWord(p) or (LongWord(n) shl 16);
    end
  else
    for i := 0 to VM_INPUTS - 1 do
    begin
      v := sp[i]^;
      p := v and $FFFF;
      n := v shr 16;
      p := p - ((p * RateTab[n]) shr 16);
      if p < 32 then p := 32;
      if n < VbLimit then Inc(n);
      sp[i]^ := LongWord(p) or (LongWord(n) shl 16);
    end;
  { mixers: |st| <= 2047 and |err| <= 4095 * rate, so for rates up to 16
    the product fits in 32 bits, and the three weight sets go in one pass }
  e1 := ((Result shl 12) - p1) * VbMixRate;
  e2 := ((Result shl 12) - p2) * VbMixRate;
  e3 := ((Result shl 12) - p3) * VbMixRate;
  if VbMixRate <= 16 then
    for i := 0 to VM_INPUTS + 1 do
    begin
      q := st[i];
      w[i] := w[i] + SarLongint(q * e1, 14);
      w2[i] := w2[i] + SarLongint(q * e2, 14);
      w3[i] := w3[i] + SarLongint(q * e3, 14);
    end
  else
    for i := 0 to VM_INPUTS + 1 do
    begin
      w[i] := w[i] + Integer(SarInt64(Int64(st[i]) * e1, 14));
      w2[i] := w2[i] + Integer(SarInt64(Int64(st[i]) * e2, 14));
      w3[i] := w3[i] + Integer(SarInt64(Int64(st[i]) * e3, 14));
    end;
  err := ((Result shl 12) - pr) * VbMix2Rate;
  wl[0] := wl[0] + Integer(SarInt64(Int64(s1) * err, 14));
  wl[1] := wl[1] + Integer(SarInt64(Int64(s2) * err, 14));
  wl[2] := wl[2] + Integer(SarInt64(Int64(s3) * err, 14));
  wl[3] := wl[3] + Integer(SarInt64(Int64(256) * err, 14));
  Apm1.Update(Result);
  if VbApm <> 0 then begin Apm2.Update(Result); Apm3.Update(Result); end;
end;

procedure TVbModel.CodeEvent(var ac: TArith; var ev: TVbEvent);
var
  kp, kc, prev, other, l1, l2, base: LongWord;
  hp, hc: SizeInt;
  node, nx, bit, depth, i, sel: Integer;
  fctx: LongWord;
  bk: ^TVorbisBook;
  v: LongWord;
  c, j0, step, s, ri, fp, fo, fc: Integer;
  digit: Boolean;
begin
  kp := PlaceKey(ev, True);
  kc := PlaceKey(ev, False);
  hp := kp shr (32 - VM_HIST_BITS);
  hc := kc shr (32 - VM_HIST_BITS);
  prev := PrevVal[hp];
  if (CurStamp[hc] = Stamp) and (CurCh[hc] <> ev.Ch) then
    other := CurVal[hc]
  else
    other := 0;
  l1 := Last1[ev.Ch, ev.Pass and 7];
  l2 := Last2[ev.Ch, ev.Pass and 7];
  base := LongWord(Ord(ev.Tag)) or (LongWord(ev.Book and $FFFF) shl 8) or
          (LongWord(Ord(ev.IsCode)) shl 24);
  digit := False;
  c := ev.Ch;
  if VbDigits and (ev.Tag = vtResVec) and ev.IsCode and (Mode >= 0) and
     Setup^.Books[ev.Book].Grid and (Setup^.Books[ev.Book].LookupValues <= 64) and
     (Length(Setup^.Books[ev.Book].Mass) = Setup^.Books[ev.Book].Dims) then
  begin
    SpanOf(ev, j0, step, s);
    if (j0 >= 0) and (j0 < 1 shl 20) then digit := True;
  end;
  ri := -1;
  if VbDigits and not digit and (ev.Tag = vtResClass) and ev.IsCode then
  begin
    ri := ResidueOf(ev);
    if (ri >= 0) and ((Length(Setup^.Residues[ri].ClassMass) = 0) or
       (Setup^.Residues[ri].ClassBook <> ev.Book) or (Setup^.Residues[ri].Classes > 64)) then ri := -1;
  end;
  if digit then
  begin
    if VbStats then begin Inc(VbCount[ev.Tag]); CurTag := ev.Tag; end;
    CodeDigits(ac, ev, j0, step, s, prev, other, l1);
    v := ev.Val;
  end
  else if ri >= 0 then
  begin
    if VbStats then begin Inc(VbCount[ev.Tag]); CurTag := ev.Tag; end;
    CodeClasses(ac, ev, Setup^.Residues[ri], prev, l1);
    v := ev.Val;
  end
  else
  begin

  Ctx[0] := Hash3(base, LongWord(ev.Pos) or (LongWord(ev.Sub) shl 16), LongWord(ev.Pass) + 100);
  Ctx[1] := Hash3(base, l1, 200);
  Ctx[2] := Hash3(base, prev, 300 + LongWord(BlockFlag));
  Ctx[3] := Hash3(base, other, 400);
  Ctx[4] := Hash3(base, l1 or (l2 shl 16), 500);
  Ctx[5] := Hash3(base, prev or (other shl 16), 600);
  Ctx[6] := Hash3(base, prev or (l1 shl 16), 700);
  Ctx[7] := Hash3(base, LongWord(ev.Pos) or (LongWord(ev.Sub) shl 12) or (LongWord(ev.Pass) shl 20), prev + 800 * 65536);
  if VbStats then begin Inc(VbCount[ev.Tag]); CurTag := ev.Tag; end;
  { what the floor says }
  fctx := 0;
  case ev.Tag of
    vtFloorY:
      if Fl[ev.Ch].Used and (ev.Pos >= 2) and (ev.Pos < Length(Fl[ev.Ch].Fl^.X)) then
      begin
        FloorAdvance(ev.Ch, ev.Pos);
        fctx := LongWord(FloorPredict(ev.Ch, ev.Pos)) or $10000;
      end;
    vtResClass, vtResVec:
      fctx := LongWord(ResidueLevel(ev) shr 2) or (LongWord(ev.Pass) shl 8) or $20000;
  end;
  Ctx[8] := Hash3(base, fctx, 1200);
  if (ev.Tag = vtFloorY) and (fctx <> 0) then
  begin
    { what the last packet (each block size) and the other channel had here }
    fp := FloorExpect(ev.Ch, ev.Pos, BlockFlag);
    fo := FloorExpect(ev.Ch, ev.Pos, 1 - BlockFlag);
    if (ev.Ch > 0) and Fl[ev.Ch - 1].Used and (ev.Pos < Length(Fl[ev.Ch - 1].Fl^.X)) and
       (Length(Fl[ev.Ch - 1].Fl^.X) = Length(Fl[ev.Ch].Fl^.X)) then
    begin
      FloorAdvance(ev.Ch - 1, ev.Pos + 1);
      fc := FoldOf(ev.Ch, ev.Pos, Fl[ev.Ch - 1].Fin[ev.Pos]) + 1;
    end
    else fc := 0;
    Ctx[9] := Hash3(base, LongWord(fc) or (LongWord(fp) shl 11), 1400);
    Ctx[10] := Hash3(base, LongWord(fo) or (LongWord(fp) shl 11), 1500);
    Ctx[11] := Hash3(base, LongWord(fp) or (LongWord(fc) shl 11), l1 + 1600);
  end
  else
  begin
    Ctx[9] := Hash3(base, l1 or (other shl 16), 1400);
    Ctx[10] := Hash3(base, LongWord(ev.Pos), fctx + 1500);
    Ctx[11] := Hash3(base, 0, 1600);
  end;
  sel := Ord(ev.Tag) * 16;
  SetSlots;

  if ev.IsCode then
  begin
    bk := @Setup^.Books[ev.Book];
    node := 0;
    depth := 0;
    v := 0;
    repeat
      { the bit of the codeword at this depth }
      if ac.Encoding then
        bit := (bk^.Codes[ev.Val] shr (bk^.Lengths[ev.Val] - 1 - depth)) and 1
      else
        bit := 0;
      if bk^.Tree[node][0] = 0 then bit := 1
      else if bk^.Tree[node][1] = 0 then bit := 0
      else
      begin
        if depth < 15 then i := depth else i := 15;
        Sel2 := (ev.Book and 31) * 32 + i * 2 + Ord(l1 <> 0);
        Sel3 := Ord(ev.Tag) * 64 + i * 4 + Ord(prev <> 0) + 2 * Ord(other <> 0);
        bit := CodeBit(ac, bit, node, sel + i);
      end;
      nx := bk^.Tree[node][bit];
      Inc(depth);
      if nx < 0 then
      begin
        v := -nx - 1;
        Break;
      end;
      node := nx;
    until False;
  end
  else
  begin
    v := 0;
    node := 1;
    for depth := ev.Book - 1 downto 0 do
    begin
      if ac.Encoding then bit := (ev.Val shr depth) and 1 else bit := 0;
      if depth < 15 then i := depth else i := 15;
      Sel2 := 512 + Ord(ev.Tag) * 32 + i * 2 + Ord(l1 <> 0);
      Sel3 := Ord(ev.Tag) * 64 + 32 + i * 2 + Ord(prev <> 0);
      bit := CodeBit(ac, bit, node, sel + i);
      v := v or (LongWord(bit) shl depth);
      node := (node shl 1) or bit;
      if node > $FFFFFF then node := (node and $FFFF) or $10000;
    end;
  end;
  ev.Val := v;
  end;

  { history }
  PrevVal[hp] := v + 1;
  CurVal[hc] := v + 1;
  CurCh[hc] := ev.Ch;
  CurStamp[hc] := Stamp;
  Last2[ev.Ch, ev.Pass and 7] := l1;
  Last1[ev.Ch, ev.Pass and 7] := v + 1;
  case ev.Tag of
    vtMode:
      if v < LongWord(Length(Setup^.Modes)) then
      begin
        BlockFlag := Setup^.Modes[v].BlockFlag;
        Mode := v;
      end;
    vtFloorNZ:
      if v <> 0 then FloorStart(ev.Ch) else Fl[ev.Ch].Used := False;
    vtFloorY0, vtFloorY1, vtFloorY:
      if Fl[ev.Ch].Used and (ev.Pos < Length(Fl[ev.Ch].Fl^.X)) then
      begin
        FloorAdvance(ev.Ch, ev.Pos);
        Fl[ev.Ch].Raw[ev.Pos] := v;
        FloorAdvance(ev.Ch, ev.Pos + 1);
      end;
  end;
end;

procedure TVbModel.CodeTail(var ac: TArith; var bits: TBytes; nbits: SizeInt);
var
  i, bit, s, tc: SizeInt;
  p, prevBit: Integer;
begin
  if not ac.Encoding then
  begin
    bits := nil;
    SetLength(bits, (nbits + 7) div 8);
    if Length(bits) > 0 then FillChar(bits[0], Length(bits), 0);
  end;
  prevBit := 0;
  for i := 0 to nbits - 1 do
  begin
    bit := (bits[i shr 3] shr (i and 7)) and 1;
    if nbits - i > 15 then tc := 15 else tc := nbits - i;
    tc := tc * 2 + prevBit;
    if nbits > 64 then tc := tc + 64;
    s := tc;
    p := TailT.P(s);
    bit := ac.Code(bit, p);
    TailT.Update(s, bit);
    if bit <> 0 then bits[i shr 3] := bits[i shr 3] or (1 shl (i and 7));
    prevBit := bit;
  end;
end;

function TVbModelSource.Raw(const ev: TVbEvent): LongWord;
var
  e: TVbEvent;
begin
  e := ev;
  Model.CodeEvent(Ac^, e);
  Result := e.Val;
end;

function TVbModelSource.Code(const ev: TVbEvent): Integer;
var
  e: TVbEvent;
begin
  e := ev;
  Model.CodeEvent(Ac^, e);
  Result := e.Val;
end;

end.
