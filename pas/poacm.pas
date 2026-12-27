{ The entropy coder and the pieces the models are built from.

  - TArith: a binary arithmetic coder, 32-bit range, probabilities of 16
    bits. The same object encodes or decodes; Code(bit, p) returns the bit
    (the one given when encoding, the one read when decoding).
  - TCtxTable: adaptive bit probabilities addressed by a hashed context.
    Each slot learns fast at first and slower as it sees more bits.
  - TMixer: logistic mixing of several predictions, with weight sets
    selected by a small context.

  Everything is integer arithmetic, so encoder and decoder compute the
  same numbers on every platform. }
unit poacm;

{$I poa.inc}
{ POA_FAST: the release build of the model, without range and overflow
  checks (every table index here is masked to the table's size). The test
  builds keep them. }
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$else}
  {$ifopt R-}{$fatal poacm: range checks ($R+) are mandatory}{$endif}
  {$ifopt Q-}{$fatal poacm: overflow checks ($Q+) are mandatory}{$endif}
{$endif}

interface

uses SysUtils, poasysmem;

const
  CM_MAX_INPUTS = 16;
  MIX_RATE = 10;               { mixer learning rate, in 1/16384 }

type
  { a .poa that is damaged, or not one (poaside and poaformat name it too) }
  EPoaFormat = class(Exception);
  EPoaCpu = class(Exception);   { a processor POA does not run on }

  { poacore.c's view of a TArith }
  TArCore = record
    X1, X2, X: LongWord;
    Enc: LongInt;
    Buf: PByte;
    Pos, Len: PtrInt;
    Bad: LongInt;
  end;

  TArith = record
    Encoding: Boolean;
    X1, X2, X: LongWord;
    Buf: TBytes;                { encoding: output; decoding: input }
    BufPos: SizeInt;
    Fin: SizeInt;               { decoding: how many bytes of Buf there are }
    Want, Spare: SizeInt;       { encoding: the length expected, and what Buf has over it }
    { room: the bytes expected, taken at once (what is not written takes no
      memory); first: where in Buf they start }
    procedure InitEncode(room: SizeInt = 4096; first: SizeInt = 0);
    procedure Grow(room: SizeInt);
    procedure InitDecode(const a: TBytes; first: SizeInt);
    { this coder handed to poacore.c, with room for that many bytes, and
      taken back }
    procedure ToC(out ar: TArCore; room: SizeInt);
    procedure FromC(const ar: TArCore);
    function Code(bit: Integer; p16: Integer): Integer;   { p16 = P(bit = 1) * 65536 }
    procedure Flush;            { encoding: the last bytes; then Buf up to BufPos is the output }
    function Finish: TBytes;    { the same, and returns a copy of it }
  end;

  TCtxTable = record
    Bits: Integer;
    S: array of LongWord;       { probability (low 16 bits) and hit count (high 16) }
    procedure Init(aBits: Integer);
    function Slot(h: LongWord): SizeInt;
    function P(i: SizeInt): Integer;
    procedure Update(i: SizeInt; bit: Integer);
  end;

  TMixer = record
    NIn, NSets: Integer;
    W: array of Integer;        { NSets * NIn, 16.16 fixed point }
    X: array[0..CM_MAX_INPUTS - 1] of Integer;   { stretched inputs }
    Cnt: Integer;
    Sel: Integer;
    Pr: Integer;                { last output, 12 bits }
    procedure Init(aNIn, aNSets: Integer);
    procedure Add(st: Integer);
    function Mix(aSel: Integer): Integer;          { returns P(1) in 12 bits }
    procedure Update(bit: Integer);
  end;

  { poacore.c's state for the Vorbis model's bit (the same layout) }
  TVbCore = record
    Tab: array[0..12 - 1] of PLongWord;
    Mask: PtrInt;
    Rate: PLongInt;
    Stretch, Squash: PSmallInt;
    W1, W2, W3, Wf: PLongInt;
    Apm1, Apm2, Apm3: PWord;
    Limit, ApmMode, MixRate, Mix2Rate: LongInt;
    Base: array[0..12 - 1] of PtrInt;
    PriorSt: LongInt;
    Sp: array[0..12 - 1] of PLongWord;
    St: array[0..12 + 1] of LongInt;
    W, X2, X3, Wl: PLongInt;
    S1, S2, S3, P1, P2, P3, Pr: LongInt;
    I1, I2, I3: PtrInt;
  end;

  { one residue vector for poacore.c's poa_vb_digits (what each field is:
    there) }
  TDigCore = record
    Dims, Lv, Z, S, Nch, J0, Step, Book, Pass, Shift, Sel2, Sel3: LongInt;
    Prev, Val: LongWord;
    ValQ, ByRank: PLongInt;
    Pri: PSmallInt;
    PriOff: PLongInt;
    Acc, PAcc, PAcc2: PLongInt;
    NAcc, NPAcc, NPAcc2: PtrInt;
    Curve: PPByte;
    NCurve: PPtrInt;
  end;

  { poacore.c's state for the FLAC, Theora and Speex models' bit }
  TM8Core = record
    Tab: array[0..7] of PLongWord;
    Mask: PtrInt;
    Rate: PLongInt;
    Stretch, Squash: PSmallInt;
    W1, W2: PLongInt;
    Ap1, Ap2: PWord;
    Base: array[0..7] of PtrInt;
    Sp: array[0..7] of PLongWord;
    St: array[0..8] of LongInt;
    W, X2: PLongInt;
    Pr1, Pr2: LongInt;
    I1, I2: PtrInt;
  end;

  { poacore.c's state for the Opus model's bit }
  TO8Core = record
    Tab: array[0..7] of PLongWord;
    Mask: PtrInt;
    Rate: PLongInt;
    Stretch, Squash: PSmallInt;
    W1, W2, W3, Wf: PLongInt;
    Ap1, Ap2: PWord;
    Base: array[0..7] of PtrInt;
    Prior: LongInt;
    Sp: array[0..7] of PLongWord;
    St: array[0..9] of LongInt;
    W, X2, X3, Wl: PLongInt;
    S1, S2, S3, Pr1, Pr2, Pr3, Pm: LongInt;
    I1, I2: PtrInt;
  end;

  { one symbol for its poa_m8_bits and poa_m8_token }
  TM8Sym = record
    Cx: array[0..7] of LongWord;
    Salt: LongWord;
    Shift: LongInt;
    Sel2, Mix, MixCap: LongInt;
    Ap, ApCap, ApMul: LongInt;
    Nb, Val: LongInt;
    NodeId: PByte;
    Leaf: PShortInt;
    Bits: PByte;
  end;

  { one symbol, or one pulse vector, for its poa_op_sym and poa_op_pulses }
  TOpCore = record
    V: PQWord;
    PMag: PByte;
    Y: PLongInt;
    Shift: LongInt;
    Base: LongWord;
    Band, Depth, N, K, UsePrev: LongInt;
    El, Info, Nb, Kind, Param, Prev, Last, Fl16, PTheta, Sel2, Sel3, Val: LongInt;
    Range: LongWord;
    Icdf: PByte;
  end;

  { Adaptive probability map: refines a probability given a small context. }
  TApm = record
    T: array of Word;
    Idx: SizeInt;
    procedure Init(n: Integer);
    function Refine(pr12, ctx: Integer): Integer; inline;
    procedure Update(bit: Integer); inline;
  end;

function Stretch(p12: Integer): Integer; inline;     { ln(p/(1-p)), scaled by 256, p in 12 bits }
function Squash(d: Integer): Integer;        { inverse; returns 12 bits }
function Hash3(a, b, c: LongWord): LongWord;
{ poacore.c is built for SSE2 on 32-bit x86 (every processor since 2004).
  Without it: HaveCpu is False, for the units that call it as they start,
  and NeedCpu, where all coding does, raises EPoaCpu }
function HaveCpu: Boolean;
procedure NeedCpu;
function poa_vb_predict(var c: TVbCore; node, sel, sel2, sel3: LongInt): LongInt; cdecl; external;
procedure poa_vb_update(var c: TVbCore; bit: LongInt); cdecl; external;
procedure poa_vb_prior(stretch: PSmallInt; lv, dims, z: LongInt; byrank: PLongInt; mass: Pointer;
  o: PSmallInt); cdecl; external;
procedure poa_vb_digits(var c: TVbCore; var a: TArCore; var g: TDigCore); cdecl; external;
function poa_m8_predict(var c: TM8Core; sub, mixSel, sel2, apCtx: LongInt): LongInt; cdecl; external;
procedure poa_m8_update(var c: TM8Core; bit: LongInt); cdecl; external;
function poa_o8_predict(var c: TO8Core; sub, mixSel, sel2, sel3, apCtx: LongInt): LongInt; cdecl; external;
procedure poa_o8_update(var c: TO8Core; bit: LongInt); cdecl; external;
procedure poa_m8_bits(var c: TM8Core; var a: TArCore; var g: TM8Sym); cdecl; external;
procedure poa_m8_token(var c: TM8Core; var a: TArCore; var g: TM8Sym); cdecl; external;
procedure poa_op_pulses(var c: TO8Core; var a: TArCore; var g: TOpCore); cdecl; external;
procedure poa_op_sym(var c: TO8Core; var a: TArCore; var g: TOpCore); cdecl; external;
procedure poa_op_uinit; cdecl; external;
function poa_op_urow(n, k: LongInt): LongWord; cdecl; external;
procedure poa_op_unrank(n, k: LongInt; i: LongWord; y: PLongInt); cdecl; external;
function poa_op_rank(n: LongInt; y: PLongInt; out nc: LongWord): LongWord; cdecl; external;

var
  RateTab: array[0..255] of Integer;   { counter learning rate by hit count, in 1/65536 }
  StretchTab: array[0..4095] of SmallInt;
  SquashTab: array[-2047..2047] of SmallInt;

implementation

{$L poacore.o}



{ Squash by interpolation in a 33-point table: integers only, so every
  platform builds the same tables. }
function SquashCalc(d: Integer): Integer;
const
  T: array[0..32] of Integer = (1, 2, 3, 6, 10, 16, 27, 45, 73, 120, 194,
    310, 488, 747, 1101, 1546, 2047, 2549, 2994, 3348, 3607, 3785, 3901,
    3975, 4022, 4050, 4068, 4079, 4085, 4089, 4092, 4093, 4094);
var
  w, i: Integer;
begin
  if d > 2047 then Exit(4095);
  if d < -2047 then Exit(1);
  i := (d + 2048) shr 7;
  w := (d + 2048) and 127;
  Result := (T[i] * (128 - w) + T[i + 1] * w + 64) shr 7;
end;


function Squash(d: Integer): Integer;
begin
  if d > 2047 then d := 2047;
  if d < -2047 then d := -2047;
  Result := SquashTab[d];
end;

function Stretch(p12: Integer): Integer;
begin
  Result := StretchTab[p12];
end;

procedure InitTables;
var
  i, pi, j, v: Integer;
begin
  { stretch is the inverse of squash, found by search }
  for i := -2047 to 2047 do
    SquashTab[i] := SquashCalc(i);
  pi := 0;
  for i := -2047 to 2047 do
  begin
    v := SquashTab[i];
    for j := pi to v do
      StretchTab[j] := i;
    pi := v + 1;
  end;
  for j := pi to 4095 do
    StretchTab[j] := 2047;
  for i := 0 to 255 do
    RateTab[i] := 65536 div (i + 2);
end;

{ Hashing wraps around on purpose: overflow checks are off here only. }
{$push}{$Q-}{$R-}
function Hash3(a, b, c: LongWord): LongWord;
var
  h: LongWord;
begin
  h := a * 2654435761 + b * 2246822519 + c * 3266489917;
  h := h xor (h shr 15);
  h := h * 668265263;
  h := h xor (h shr 13);
  h := h * 2246822519;
  Result := h xor (h shr 16);
end;
{$pop}

{ ---- arithmetic coder ---- }

{$ifdef cpui386}
var
  NoSse2: Boolean = False;

{$push}{$asmmode intel}
function HaveSse2: Boolean; assembler; nostackframe;
asm
  push ebx
  mov eax, 1
  cpuid
  mov eax, edx
  shr eax, 26
  and eax, 1
  pop ebx
end;
{$pop}
{$endif}

function HaveCpu: Boolean;
begin
  Result := {$ifdef cpui386}not NoSse2{$else}True{$endif};
end;

procedure NeedCpu;
begin
  if not HaveCpu then raise EPoaCpu.Create('this processor has no SSE2, which POA needs');
end;

procedure TArith.InitEncode(room, first: SizeInt);
begin
  NeedCpu;
  Encoding := True;
  X1 := 0;
  X2 := $FFFFFFFF;
  if room < 4096 then room := 4096;
  Want := first + room;
  Spare := 0;
  if room >= 1 shl 16 then Spare := 1 shl 18;
  Buf := RawBytes(Want + Spare);
  BufPos := first;
end;

procedure TArith.InitDecode(const a: TBytes; first: SizeInt);
var
  i: Integer;
begin
  NeedCpu;
  Encoding := False;
  X1 := 0;
  X2 := $FFFFFFFF;
  Buf := a;
  Fin := Length(a);
  BufPos := first;
  X := 0;
  for i := 1 to 4 do
  begin
    X := (X shl 8);
    if BufPos < Fin then X := X or Buf[BufPos];
    Inc(BufPos);
  end;
end;

{ Longer: the models ask for the most a step may take, often far more than it
  does. That goes on top of the length expected, and as soon as it is known,
  when there is little to copy. }
procedure TArith.Grow(room: SizeInt);
var
  b: TBytes;
begin
  if room > Spare then Spare := 2 * room;
  if BufPos + room > Want + Spare then Want := 2 * Want;
  if BufPos > Want then Want := BufPos;
  b := RawBytes(Want + Spare);
  Move(Buf[0], b[0], BufPos);
  Buf := b;
end;

procedure TArith.ToC(out ar: TArCore; room: SizeInt);
begin
  if Encoding and ((room > Spare) or (BufPos + room > Length(Buf))) then Grow(room);
  ar.X1 := X1; ar.X2 := X2; ar.X := X;
  ar.Enc := Ord(Encoding);
  ar.Buf := PByte(Buf); ar.Pos := BufPos;
  if Encoding then ar.Len := Length(Buf) else ar.Len := Fin;
  ar.Bad := 0;
end;

procedure TArith.FromC(const ar: TArCore);
begin
  if ar.Bad <> 0 then raise EPoaFormat.Create('damaged stream (read past its end)');
  X1 := ar.X1; X2 := ar.X2; X := ar.X; BufPos := ar.Pos;
end;

function TArith.Code(bit: Integer; p16: Integer): Integer;
var
  xmid: LongWord;
  w: QWord;
begin
  if p16 < 1 then p16 := 1;
  if p16 > 65535 then p16 := 65535;
  { in a QWord first: LongWord() around a 64-bit expression may make FPC
    work it out in 32 bits (the family's template, from PEA) }
  w := QWord(X2 - X1) * QWord(p16);
  w := w shr 16;
  xmid := X1 + LongWord(w);
  if Encoding then
    Result := bit
  else if X <= xmid then
    Result := 1
  else
    Result := 0;
  if Result <> 0 then X2 := xmid else X1 := xmid + 1;
  while ((X1 xor X2) and $FF000000) = 0 do
  begin
    if Encoding then
    begin
      if BufPos >= Length(Buf) then Grow(16);
      Buf[BufPos] := X2 shr 24;
      Inc(BufPos);
    end
    else
    begin
      X := (X shl 8);
      if BufPos < Fin then X := X or Buf[BufPos];
      Inc(BufPos);
      { a coded stream is read at most 4 bytes past its end (the decoder
        reads 4 ahead of the encoder): past that, damage, which would
        otherwise go on decoding from zeros up to the output's cap }
      if BufPos > Fin + 8 then
        raise EPoaFormat.Create('damaged stream (read past its end)');
    end;
    X1 := X1 shl 8;
    X2 := (X2 shl 8) or 255;
  end;
end;

procedure TArith.Flush;
var
  i: Integer;
begin
  { four bytes of X1 pin the final interval }
  for i := 0 to 3 do
  begin
    if BufPos >= Length(Buf) then Grow(16);
    Buf[BufPos] := (X1 shr (24 - 8 * i)) and $FF;
    Inc(BufPos);
  end;
end;

function TArith.Finish: TBytes;
begin
  Flush;
  Result := Copy(Buf, 0, BufPos);
end;

{ ---- context tables ---- }

procedure TCtxTable.Init(aBits: Integer);
begin
  Bits := aBits;
  S := nil;
  SetLength(S, SizeInt(1) shl aBits);
  FillDWord(S[0], Length(S), 32768);
end;

function TCtxTable.Slot(h: LongWord): SizeInt;
begin
  Result := SizeInt(h shr (32 - Bits));
end;

function TCtxTable.P(i: SizeInt): Integer;
begin
  Result := S[i] and $FFFF;
end;

procedure TCtxTable.Update(i: SizeInt; bit: Integer);
var
  v: LongWord;
  pr, n: Integer;
begin
  v := S[i];
  pr := v and $FFFF;
  n := v shr 16;
  if bit <> 0 then
    pr := pr + (((65535 - pr) * RateTab[n]) shr 16)
  else
    pr := pr - ((pr * RateTab[n]) shr 16);
  if pr < 32 then pr := 32;
  if pr > 65503 then pr := 65503;
  if n < 127 then Inc(n);
  S[i] := LongWord(pr) or (LongWord(n) shl 16);
end;

{ ---- mixer ---- }

procedure TMixer.Init(aNIn, aNSets: Integer);
var
  i: Integer;
begin
  NIn := aNIn;
  NSets := aNSets;
  W := nil;
  SetLength(W, NIn * NSets);
  for i := 0 to High(W) do W[i] := 65536 div 4;
  Cnt := 0;
end;

procedure TMixer.Add(st: Integer);
begin
  X[Cnt] := st;
  Inc(Cnt);
end;

function TMixer.Mix(aSel: Integer): Integer;
var
  i: Integer;
  dot: Int64;
begin
  Sel := aSel * NIn;
  dot := 0;
  for i := 0 to Cnt - 1 do
    dot := dot + Int64(X[i]) * W[Sel + i];
  dot := SarInt64(dot, 16);
  if dot > 2047 then dot := 2047;
  if dot < -2047 then dot := -2047;
  Pr := Squash(Integer(dot));
  Result := Pr;
end;

procedure TMixer.Update(bit: Integer);
var
  err, i: Integer;
begin
  err := (bit shl 12) - Pr;
  for i := 0 to Cnt - 1 do
    W[Sel + i] := W[Sel + i] + Integer(SarInt64(Int64(X[i]) * err * MIX_RATE, 14));
  Cnt := 0;
end;

{ ---- APM ---- }

procedure TApm.Init(n: Integer);
var
  i, j: Integer;
begin
  T := nil;
  SetLength(T, n * 33);
  for i := 0 to n - 1 do
    for j := 0 to 32 do
      T[i * 33 + j] := Squash((j - 16) * 128) * 16;
  Idx := 0;
end;

function TApm.Refine(pr12, ctx: Integer): Integer;
var
  s, lo, w: Integer;
begin
  s := Stretch(pr12) + 2048;          { 0..4095 }
  lo := s shr 7;                      { 0..31 }
  w := s and 127;
  Idx := ctx * 33 + lo;
  Result := (T[Idx] * (128 - w) + T[Idx + 1] * w) shr 11;
  if w >= 64 then Inc(Idx);
  if Result < 1 then Result := 1;
  if Result > 4095 then Result := 4095;
end;

procedure TApm.Update(bit: Integer);
var
  g: Integer;
begin
  g := (bit shl 16) + (bit shl 5) - bit - bit;
  T[Idx] := T[Idx] + ((g - T[Idx]) div 64);
end;

initialization
  InitTables;
{$ifdef cpui386}
  NoSse2 := not HaveSse2;
{$endif}
end.
