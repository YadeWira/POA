{ Small models for what is not audio: numbers, flags and bytes. }
unit poaside;

{$I poa.inc}
{ POA_FAST: the release build of the model, without range and overflow
  checks (every table index here is masked to the table's size). The test
  builds keep them. }
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$else}
  {$ifopt R-}{$fatal poaside: range checks ($R+) are mandatory}{$endif}
  {$ifopt Q-}{$fatal poaside: overflow checks ($Q+) are mandatory}{$endif}
{$endif}

interface

uses SysUtils, Math, poacm;

type
  EPoaFormat = poacm.EPoaFormat;

const
  HIST_HASH_BITS = 20;

type
  { poacore.c's SideSlot and SideCore }
  TSideSlot = record
    Key, V: LongWord;
  end;
  PSideSlot = ^TSideSlot;
  TSideCore = record
    Stretch, Squash: PSmallInt;
    Rate: PInteger;
    T: array[0..3] of PLongWord;
    Mt: PLongWord;
    W: PInteger;
    Map: PSideSlot;
    H: array[0..3] of LongWord;
    Bits, E, Ml, Shift, N: LongInt;
  end;

  TSideModels = class
    Num: TCtxTable;
    Flag: TCtxTable;
    { the bytes' four tables: 16 MB that a file's headers use little of. Up
      to a quarter of that, only the counters in use (ByteMap, hashed);
      then the tables, for good. The same numbers either way }
    ByteT: array[0..3] of TCtxTable;
    ByteBits: Integer;
    ByteMap: array of TSideSlot;
    ByteN: LongInt;                 { slots taken }
    ByteMx: TMixer;
    C1, C2, C3: LongWord;
    { match model: predicts the next byte from a dictionary (Dict), at the
      place where the last bytes were last seen in it }
    Dict: PByte;
    DictLen: SizeInt;
    DictHash: PLongInt;             { hash of 4 bytes -> position after them + 1 }
    MPtr: SizeInt;                  { predicted byte is Dict[MPtr]; -1 = none }
    MLen: Integer;
    H4: LongWord;                   { the last 4 bytes of this packet }
    NB: SizeInt;                    { bytes of this packet so far }
    MatchT: TCtxTable;
    UseMatch: Boolean;
    { the history: every byte CodeBytes coded without the dictionary, in
      order, so that a packet coded as bytes is predicted from the earlier
      ones (Theora, FLAC, Speex: their packets repeat a lot) }
    Hist: TBytes;
    HistLen: SizeInt;
    { hash of 4 bytes -> position after them + 1; the same: few at first (V:
      the position), then all }
    HistHash: array of LongInt;
    HistMap: array of TSideSlot;
    HistN: LongInt;
    InHist: Boolean;
    { decoding: the most bytes one CodeBytes may give (the output's room);
      a larger count read from a damaged stream is refused before it is
      allocated }
    MaxBytes: QWord;
    { encoding: a number of more than 32 bits was coded (the zpaq-std
      plugin's ZPAQL decoder has 32-bit numbers only) }
    Wide: Boolean;
    constructor Create(tabBits: Integer = 20);
    procedure SetDict(p: PByte; n: SizeInt);
    function CodeFlag(var ac: TArith; bit, ctx: Integer): Integer;
    function CodeNumBit(var ac: TArith; bit: Integer; h: LongWord): Integer;
    function CodeNum(var ac: TArith; v: QWord; ctx: Integer): QWord;
    function CodeByte(var ac: TArith; b, salt: Integer): Integer;
    procedure ByteRoom;
    procedure HistRoom;
    procedure HistPut(h: LongWord; at: LongInt);
    function HistGet(h: LongWord): LongInt;
    procedure FillCore(out sc: TSideCore; e, salt: Integer);
    function CodeRun(var ac: TArith; const d: TBytes; i, n: SizeInt; salt: Integer): SizeInt;
    { withDict: predict from the dictionary too (Vorbis headers) }
    procedure CodeBytes(var ac: TArith; var d: TBytes; n: SizeInt; salt: Integer;
      withDict: Boolean = False);
  end;


function BitLength(v: QWord): Integer;

var
  Trace: Boolean = False;
  NoRuns: Boolean = False;   { every byte by itself: the same streams (tests) }
  NoMaps: Boolean = False;   { the tables whole from the start: the same (tests) }

implementation


constructor TSideModels.Create(tabBits: Integer);
begin
  inherited Create;
  MaxBytes := High(QWord);
  Num.Init(16);
  Flag.Init(12);
  if tabBits > 20 then tabBits := 20;
  ByteBits := tabBits;
  ByteMx.Init(6, 512);
  MatchT.Init(12);
  Dict := nil;
  DictLen := 0;
  MPtr := -1;
  UseMatch := False;
  C1 := 0; C2 := 0; C3 := 0;
end;

function TSideModels.CodeFlag(var ac: TArith; bit, ctx: Integer): Integer;
var
  s: SizeInt;
begin
  s := ctx and ((1 shl 12) - 1);
  Result := ac.Code(bit, Flag.P(s));
  Flag.Update(s, Result);
  if Trace then WriteLn(StdErr, 'F ', ctx, ' ', Result);
end;

function BitLength(v: QWord): Integer;
begin
  Result := 0;
  while v <> 0 do
  begin
    Inc(Result);
    v := v shr 1;
  end;
end;

{ The bit length (0..64) through a 7-level tree, then the bits below the
  leading one, the top four of them with context.

  Written with one bit per call to CodeNumBit: FPC 3.2.2 at -O2 miscompiled
  the earlier single-loop version (tests/test_side failed at -O2 and -O3
  only, 11/11/2026). }
function TSideModels.CodeNumBit(var ac: TArith; bit: Integer; h: LongWord): Integer;
var
  s: SizeInt;
begin
  s := Num.Slot(h);
  Result := ac.Code(bit, Num.P(s));
  Num.Update(s, Result);
end;

function TSideModels.CodeNum(var ac: TArith; v: QWord; ctx: Integer): QWord;
var
  n, node, i, bit: Integer;
  r: QWord;
  h: LongWord;
begin
  if ac.Encoding then n := BitLength(v) else n := 0;
  if n > 32 then Wide := True;
  node := 1;
  for i := 6 downto 0 do
  begin
    bit := CodeNumBit(ac, (n shr i) and 1, Hash3(LongWord(ctx), LongWord(node), 1));
    node := (node shl 1) or bit;
  end;
  n := node - 128;
  if n > 64 then raise EPoaFormat.Create('damaged stream (number)');
  r := 0;
  if n > 0 then
  begin
    r := 1;
    for i := n - 2 downto 0 do
    begin
      if ac.Encoding then bit := Integer((v shr i) and 1) else bit := 0;
      if i >= n - 5 then
        h := Hash3(LongWord(ctx), LongWord(n) or (LongWord(i) shl 8), LongWord(r and $FF) + 2)
      else
        h := Hash3(LongWord(ctx), LongWord(n) or (LongWord(i) shl 8), 3);
      bit := CodeNumBit(ac, bit, h);
      r := (r shl 1) or QWord(bit);
    end;
  end;
  Result := r;
  if Trace then WriteLn(StdErr, 'N ', ctx, ' ', r);
end;

function Hash4(v: LongWord): LongWord;
begin
  Result := Hash3(v, 0, 99) shr 16;
end;

function HashH(v: LongWord): LongWord;
begin
  Result := Hash3(v, 0, 98) shr (32 - HIST_HASH_BITS);
end;

{ the dictionary's hash, made once: there is only one (VORBIS_DICT) }
var
  DictLock: TRTLCriticalSection;
  LastDict: PByte = nil;
  LastLen: SizeInt = 0;
  LastHash: array[0..65535] of LongInt;

procedure TSideModels.SetDict(p: PByte; n: SizeInt);
var
  i: SizeInt;
  v: LongWord;
begin
  Dict := p;
  DictLen := n;
  EnterCriticalSection(DictLock);
  if LastDict = nil then
  begin
    v := 0;
    for i := 0 to n - 1 do
    begin
      v := (v shl 8) or p[i];
      if i >= 3 then LastHash[Hash4(v)] := i + 2;     { position after the 4 bytes, + 1 }
    end;
    LastDict := p;
    LastLen := n;
  end;
  LeaveCriticalSection(DictLock);
  if (LastDict <> p) or (LastLen <> n) then raise Exception.Create('SetDict: another dictionary');
  DictHash := @LastHash[0];
end;

procedure poa_side_move(from: PSideSlot; n: LongInt; dest: PSideSlot; shift: LongInt); cdecl; external;
procedure poa_side_flat(from: PSideSlot; n: LongInt; t: Pointer; bits: LongInt); cdecl; external;
function poa_side_byte(var c: TSideCore; var a: TArCore; b: LongInt): LongInt; cdecl; external;
function poa_side_run(var c: TSideCore; var a: TArCore; b, n: LongInt): LongInt; cdecl; external;

const
  MAP_FIRST = 12;      { log2 of a map's slots at first }

{ room in the map for a byte's 32 counters, a third of it free; the tables
  when it would take a quarter of what they do }
procedure TSideModels.ByteRoom;
var
  m: array of TSideSlot;
  t: array[0..3] of PLongWord;
  i, n: LongInt;
begin
  n := Length(ByteMap);
  if (n > 0) and (ByteN + 32 <= n - n div 3) then Exit;
  if n = 0 then n := 1 shl MAP_FIRST else n := 2 * n;
  if NoMaps or (n > (1 shl ByteBits) div 2) then
  begin
    for i := 0 to 3 do
    begin
      ByteT[i].Init(ByteBits);
      t[i] := @ByteT[i].S[0];
    end;
    if ByteMap <> nil then poa_side_flat(@ByteMap[0], Length(ByteMap), @t[0], ByteBits);
    ByteMap := nil;
    Exit;
  end;
  m := nil;
  SetLength(m, n);
  if ByteMap <> nil then poa_side_move(@ByteMap[0], Length(ByteMap), @m[0], 32 - BsrDWord(n));
  ByteMap := m;
end;

{ the slot of h's, or the free one where it goes }
function HistSlot(const m: array of TSideSlot; h: LongWord): SizeInt;
begin
  { h is a hash's upper bits }
  Result := h and LongWord(High(m));
  while (m[Result].Key <> 0) and (m[Result].Key <> h + 1) do Result := (Result + 1) and High(m);
end;

function TSideModels.HistGet(h: LongWord): LongInt;
begin
  { a free one: 0 }
  if HistHash <> nil then Result := HistHash[h] else Result := LongInt(HistMap[HistSlot(HistMap, h)].V);
end;

procedure TSideModels.HistPut(h: LongWord; at: LongInt);
var
  i: SizeInt;
begin
  if HistHash = nil then
  begin
    i := HistSlot(HistMap, h);
    HistMap[i].V := LongWord(at);
    if HistMap[i].Key <> 0 then Exit;
    HistMap[i].Key := h + 1;
    Inc(HistN);
    if HistN > Length(HistMap) div 2 then HistRoom;
  end
  else HistHash[h] := at;
end;

procedure TSideModels.HistRoom;
var
  m: array of TSideSlot;
  i, n: SizeInt;
begin
  if HistMap = nil then n := 1 shl MAP_FIRST else n := 2 * Length(HistMap);
  if NoMaps or (n > 1 shl (HIST_HASH_BITS - 3)) then
  begin
    SetLength(HistHash, SizeInt(1) shl HIST_HASH_BITS);
    for i := 0 to High(HistMap) do
      if HistMap[i].Key <> 0 then HistHash[HistMap[i].Key - 1] := LongInt(HistMap[i].V);
    HistMap := nil;
    Exit;
  end;
  m := nil;
  SetLength(m, n);
  for i := 0 to High(HistMap) do
    if HistMap[i].Key <> 0 then m[HistSlot(m, HistMap[i].Key - 1)] := HistMap[i];
  HistMap := m;
end;

{ what poacore.c needs for the next byte; e: the match's guess, or -1 }
procedure TSideModels.FillCore(out sc: TSideCore; e, salt: Integer);
var
  i: Integer;
begin
  sc.H[0] := Hash3(LongWord(salt), 0, 10);
  sc.H[1] := Hash3(LongWord(salt), C1, 11);
  sc.H[2] := Hash3(LongWord(salt), C1 or (C2 shl 8), 12);
  sc.H[3] := Hash3(LongWord(salt), C1 or (C2 shl 8) or (C3 shl 16), 13);
  if MLen > 15 then sc.Ml := 15 else sc.Ml := MLen;
  sc.E := e;
  sc.Stretch := @StretchTab[0];
  sc.Squash := @SquashTab[0];
  sc.Rate := @RateTab[0];
  if ByteT[0].S = nil then ByteRoom;
  sc.Map := nil;
  if ByteMap <> nil then
  begin
    sc.Map := @ByteMap[0];
    sc.Shift := 32 - BsrDWord(Length(ByteMap));
    sc.N := ByteN;
  end
  else
    for i := 0 to 3 do sc.T[i] := @ByteT[i].S[0];
  sc.Bits := ByteBits;
  sc.Mt := @MatchT.S[0];
  sc.W := @ByteMx.W[0];
end;

const
  RUN_FROM = 64;       { bytes the match has to have guessed before a run is tried }
  RUN_MOST = 4096;     { bytes a try }

{ In a run of one byte (the last three are the same, and the match guesses
  it): the bytes of it after d[i - 1] that poa_side_run can do at once, at
  most up to d[n - 1]; the same as CodeByte for each. d is read when
  encoding only; the caller writes them, and the history. 0: none. }
function TSideModels.CodeRun(var ac: TArith; const d: TBytes; i, n: SizeInt; salt: Integer): SizeInt;
var
  sc: TSideCore;
  ar: TArCore;
  most: SizeInt;
begin
  Result := 0;
  if (MPtr < 0) or (MPtr >= DictLen) or (Dict[MPtr] <> C1) then Exit;
  most := n - i;
  if most > RUN_MOST then most := RUN_MOST;
  { the match guesses C1 as long as the history has it; past its end come
    this run's own bytes }
  while (Result < most) and ((MPtr + Result >= DictLen) or (Dict[MPtr + Result] = C1)) do Inc(Result);
  most := Result;
  Result := 0;
  if ac.Encoding then
  begin
    while (Result < most) and (d[i + Result] = C1) do Inc(Result);
    most := Result;
  end;
  if most = 0 then Exit;
  FillCore(sc, C1, salt);
  ac.ToC(ar, 256);
  Result := poa_side_run(sc, ar, C1, most);
  ac.FromC(ar);
  Inc(MPtr, Result);
  Inc(MLen, Result);
  Inc(NB, Result);
end;

function TSideModels.CodeByte(var ac: TArith; b, salt: Integer): Integer;
var
  e: Integer;
  matching: Boolean;
  cand: SizeInt;
  sc: TSideCore;
  ar: TArCore;
begin
  matching := UseMatch and (MPtr >= 0) and (MPtr < DictLen);
  if matching then e := Dict[MPtr] else e := -1;
  FillCore(sc, e, salt);
  { eight decisions: at most four bytes each }
  ac.ToC(ar, 64);
  Result := poa_side_byte(sc, ar, b and 255);
  if sc.Map <> nil then ByteN := sc.N;
  ac.FromC(ar);
  C3 := C2; C2 := C1; C1 := Result;
  { follow or find the match }
  if UseMatch then
  begin
    H4 := (H4 shl 8) or LongWord(Result);
    Inc(NB);
    if matching and (e = Result) then
    begin
      Inc(MPtr);
      Inc(MLen);
    end
    else
    begin
      MPtr := -1;
      MLen := 0;
    end;
    if (MPtr < 0) and (NB >= 4) and (DictLen > 0) then
    begin
      if InHist then cand := SizeInt(HistGet(HashH(H4))) - 1
      else cand := SizeInt(DictHash[Hash4(H4)]) - 1;
      if (cand >= 4) and (cand <= DictLen) and
         (((LongWord(Dict[cand - 4]) shl 24) or (LongWord(Dict[cand - 3]) shl 16) or
           (LongWord(Dict[cand - 2]) shl 8) or Dict[cand - 1]) = H4) then
        MPtr := cand;
    end;
  end;
end;

procedure TSideModels.CodeBytes(var ac: TArith; var d: TBytes; n: SizeInt; salt: Integer;
  withDict: Boolean);
var
  i, sl, run, next: SizeInt;
  sd: PByte;
begin
  if not ac.Encoding then
  begin
    if (n < 0) or (QWord(n) > MaxBytes) then raise EPoaFormat.Create('damaged stream (length)');
    d := nil;
    SetLength(d, n);
  end;
  C1 := 0; C2 := 0; C3 := 0;
  MPtr := -1;
  MLen := 0;
  H4 := 0;
  NB := 0;
  if withDict then
  begin
    UseMatch := DictLen > 0;
    for i := 0 to n - 1 do
      d[i] := CodeByte(ac, d[i], salt);
    UseMatch := False;
    Exit;
  end;
  { from the history: room for this packet first, so that Dict does not
    move while it is coded }
  if (HistHash = nil) and (HistMap = nil) then HistRoom;
  if HistLen + n > Length(Hist) then
  begin
    if HistLen + n > 2 * Length(Hist) then SetLength(Hist, HistLen + n + 4096)
    else SetLength(Hist, 2 * Length(Hist));
  end;
  sd := Dict; sl := DictLen;
  if Length(Hist) > 0 then Dict := @Hist[0] else Dict := nil;
  DictLen := HistLen;
  InHist := True;
  UseMatch := True;
  i := 0;
  next := 0;
  while i < n do
  begin
    d[i] := CodeByte(ac, d[i], salt);
    Hist[HistLen] := d[i];
    Inc(HistLen);
    DictLen := HistLen;
    if (NB >= 4) and (HistLen < High(LongInt) - 1) then HistPut(HashH(H4), LongInt(HistLen + 1));
    Inc(i);
    if NoRuns or (MLen < RUN_FROM) or (i < next) or (C1 <> C2) or (C1 <> C3) then Continue;
    { the first try looks at a few bytes only: most often the models are
      not there yet }
    next := Min(n, i + RUN_FROM);
    repeat
      run := CodeRun(ac, d, i, next, salt);
      next := n;
      if run = 0 then Break;
      FillChar(d[i], run, Byte(C1));
      FillChar(Hist[HistLen], run, Byte(C1));
      Inc(HistLen, run);
      DictLen := HistLen;
      { H4 is four of them already: only the last place of it counts }
      if HistLen < High(LongInt) - 1 then HistPut(HashH(H4), LongInt(HistLen + 1));
      Inc(i, run);
    until i >= n;
    next := i + RUN_FROM;
  end;
  UseMatch := False;
  InHist := False;
  Dict := sd; DictLen := sl;
end;

initialization
  InitCriticalSection(DictLock);

finalization
  DoneCriticalSection(DictLock);
end.
