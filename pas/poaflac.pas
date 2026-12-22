{ FLAC in Ogg: an audio packet (one FLAC frame) read down to its fields
  and residuals (the frame header, each subframe's type, wasted bits, warm
  up samples, predictor coefficients, Rice parameters and residuals),
  without decoding any audio.
  The reader is written once and works in both directions through a
  TFlCoder: reading a frame, the coder takes each field from its bits;
  writing one, it writes the field it is given. A hook sees every field and
  residual: the model codes them there. The frame header's CRC-8 and the
  frame's CRC-16 are not fields: the writer computes them, and a frame
  whose CRCs are not right does not come back (it stays bytes).
  The frame's layout follows the FLAC format (RFC 9639). }
unit poaflac;

{$I poa.inc}

interface

uses SysUtils;

type
  EFlac = class(Exception);
  { the frame goes on past the bytes there are }
  EFlacOverrun = class(EFlac);

  { What a field is, for the model. }
  TFlElem = (feSync, feBlocking, feBsCode, feSrCode, feChan, feSsCode,
    feNumSame, feNum, feBsExtra, feSrExtra,
    feSubType, feWasted, feWastedK, feConst, feVerbatim, feWarm,
    feLpcPrec, feLpcShift, feCoef, feResMethod, fePartOrder, feRice, feEscBits);

  { What a stream's STREAMINFO says that its frames need. }
  TFlInfo = record
    Rate, Channels, Bps: Integer;
  end;

  TFlCoder = class;

  { Sees every field and residual. Reading (Coder.Encoding = False) V holds
    the value read; writing, the hook must set it. Sym: an unsigned field
    of Bits bits (0 < Bits <= 36). Res: a signed residual, with the coder's
    RiceK (-1: an escaped partition of EscBits bits), Chan and ResIdx. }
  TFlHook = class
    procedure Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var V: Int64); virtual; abstract;
    procedure Res(C: TFlCoder; var V: Int64); virtual; abstract;
  end;

  TFlCoder = class
  public
    Encoding: Boolean;
    Hook: TFlHook;
    Info: TFlInfo;
    Data: PByte;
    Len: LongInt;
    Pos: Int64;                   { in bits }
    Out: array of Byte;
    { where the reader is, for the model }
    BlockSize, NChan, Assign, Chan, SubKind, PredOrder, RiceK, EscBits, ResIdx: Integer;
    { the frame number of the frame before, to predict this one's }
    HaveLast: Boolean;
    LastNum: Int64;
    LastBlock: Integer;
    constructor Create(const AInfo: TFlInfo);
    procedure InitDecode(P: PByte; ALen: LongInt);
    procedure InitEncode(ALen: LongInt);
    { the frame, read or written; raises EFlac when it is not one this
      reader can write back }
    procedure Frame;
    function OutBytes: LongInt;
  private
    function Bytes: PByte;
    procedure Need(N: Int64);
    function RawRead(N: Integer): QWord;
    procedure RawWrite(V: QWord; N: Integer);
    function Field(El: TFlElem; Ctx, N: Integer): Int64;
    function SField(El: TFlElem; Ctx, N: Integer): Int64;
    procedure Number(Blocking: Integer);
    procedure Subframe(Bps: Integer);
    procedure Residual(Order: Integer);
  end;

{ The first packet of an Ogg FLAC stream (0x7F "FLAC" ... STREAMINFO).
  False when it is not one. }
function FlacReadInfo(P: PByte; Len: LongInt; out I: TFlInfo): Boolean;

{ The same from STREAMINFO's 34 bytes. }
function FlacStreamInfo(q: PByte; out I: TFlInfo): Boolean;

{ Whether P[0..Len-1] starts like a FLAC frame (an audio packet). }
function FlacIsFrame(P: PByte; Len: LongInt): Boolean;

{ Whether the frame P[0..Len-1] is read to its fields and written back byte
  for byte (the bytes after the frame taken as they are). Leaves the
  coder's frame number prediction as it was. }
function FlacRoundTrip(C: TFlCoder; P: PByte; Len: LongInt): Boolean;

implementation

var
  Crc8Tab: array[0..255] of Byte;
  Crc16Tab: array[0..255] of Word;

procedure InitCrc;
var i, j: Integer; c: LongWord;
begin
  for i := 0 to 255 do
  begin
    c := i;
    for j := 0 to 7 do
      if c and $80 <> 0 then c := ((c shl 1) xor $07) and $FF else c := (c shl 1) and $FF;
    Crc8Tab[i] := c;
    c := LongWord(i) shl 8;
    for j := 0 to 7 do
      if c and $8000 <> 0 then c := ((c shl 1) xor $8005) and $FFFF else c := (c shl 1) and $FFFF;
    Crc16Tab[i] := c;
  end;
end;

function Crc8(P: PByte; N: LongInt): Byte;
var i: LongInt; c: Byte;
begin
  c := 0;
  for i := 0 to N - 1 do c := Crc8Tab[c xor P[i]];
  Result := c;
end;

function Crc16(P: PByte; N: LongInt): Word;
var i: LongInt; c: Word;
begin
  c := 0;
  for i := 0 to N - 1 do c := Word((c shl 8) xor Crc16Tab[(c shr 8) xor P[i]]);
  Result := c;
end;

function FlacStreamInfo(q: PByte; out I: TFlInfo): Boolean;
begin
  I.Rate := (LongInt(q[10]) shl 12) or (LongInt(q[11]) shl 4) or (q[12] shr 4);
  I.Channels := ((q[12] shr 1) and 7) + 1;
  I.Bps := (((q[12] and 1) shl 4) or (q[13] shr 4)) + 1;
  Result := I.Bps >= 4;
end;

function FlacReadInfo(P: PByte; Len: LongInt; out I: TFlInfo): Boolean;
begin
  Result := False;
  I.Rate := 0; I.Channels := 0; I.Bps := 0;
  { 7F "FLAC" major minor count(2) "fLaC" block header(4) STREAMINFO(34) }
  if (Len < 51) or (P[0] <> $7F) or (CompareByte(P[1], PChar('FLAC')^, 4) <> 0) then Exit;
  if CompareByte(P[9], PChar('fLaC')^, 4) <> 0 then Exit;
  if P[13] and $7F <> 0 then Exit;
  Result := FlacStreamInfo(P + 17, I);
end;

function FlacIsFrame(P: PByte; Len: LongInt): Boolean;
begin
  Result := (Len >= 6) and (P[0] = $FF) and (P[1] and $FC = $F8);
end;

constructor TFlCoder.Create(const AInfo: TFlInfo);
begin
  inherited Create;
  Info := AInfo;
end;

procedure TFlCoder.InitDecode(P: PByte; ALen: LongInt);
begin
  Encoding := False;
  Data := P; Len := ALen; Pos := 0;
end;

procedure TFlCoder.InitEncode(ALen: LongInt);
begin
  Encoding := True;
  Data := nil; Len := ALen; Pos := 0;
  if Length(Out) < ALen + 8 then SetLength(Out, ALen + 8);
  FillChar(Out[0], Length(Out), 0);
end;

function TFlCoder.OutBytes: LongInt;
begin
  Result := (Pos + 7) shr 3;
end;

function TFlCoder.Bytes: PByte;
begin
  if Encoding then Result := @Out[0] else Result := Data;
end;

procedure TFlCoder.Need(N: Int64);
begin
  if (N < 0) or (Pos + N > Int64(Len) * 8) then raise EFlacOverrun.Create('frame overrun');
end;

function TFlCoder.RawRead(N: Integer): QWord;
var i, room: Integer;
begin
  Need(N);
  Result := 0;
  while N > 0 do
  begin
    room := 8 - (Pos and 7);                    { bits left in this byte }
    i := N;
    if i > room then i := room;
    Result := (Result shl i) or ((Data[Pos shr 3] shr (room - i)) and ((1 shl i) - 1));
    Inc(Pos, i);
    Dec(N, i);
  end;
end;

procedure TFlCoder.RawWrite(V: QWord; N: Integer);
var i, room: Integer;
begin
  Need(N);
  while N > 0 do
  begin
    room := 8 - (Pos and 7);
    i := N;
    if i > room then i := room;
    Out[Pos shr 3] := Out[Pos shr 3] or (Byte((V shr (N - i)) and ((1 shl i) - 1)) shl (room - i));
    Inc(Pos, i);
    Dec(N, i);
  end;
end;

{ An unsigned field of N bits. }
function TFlCoder.Field(El: TFlElem; Ctx, N: Integer): Int64;
var v: Int64;
begin
  if N = 0 then Exit(0);
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, El, Ctx, N, v);
    if (v < 0) or (QWord(v) shr N <> 0) then raise EFlac.Create('field out of range');
    RawWrite(QWord(v), N);
  end
  else
  begin
    v := Int64(RawRead(N));
    Hook.Sym(Self, El, Ctx, N, v);
  end;
  Result := v;
end;

{ A signed field of N bits (two's complement). }
function TFlCoder.SField(El: TFlElem; Ctx, N: Integer): Int64;
var u: Int64;
begin
  if N = 0 then Exit(0);
  u := Field(El, Ctx, N);
  if (u shr (N - 1)) and 1 <> 0 then Result := u - (Int64(1) shl N) else Result := u;
end;

{ The frame or sample number, UTF-8 coded; coded as whether it is the one
  that follows the frame before, and if not as itself. }
procedure TFlCoder.Number(Blocking: Integer);
var
  b0, b: QWord;
  v, pred, same: Int64;
  n, i, canon: Integer;
begin
  if HaveLast then
    if Blocking = 0 then pred := LastNum + 1 else pred := LastNum + LastBlock
  else pred := 0;
  if not Encoding then
  begin
    b0 := RawRead(8);
    if b0 < $80 then begin n := 0; v := b0; end
    else if b0 and $E0 = $C0 then begin n := 1; v := b0 and $1F; end
    else if b0 and $F0 = $E0 then begin n := 2; v := b0 and $0F; end
    else if b0 and $F8 = $F0 then begin n := 3; v := b0 and $07; end
    else if b0 and $FC = $F8 then begin n := 4; v := b0 and $03; end
    else if b0 and $FE = $FC then begin n := 5; v := b0 and $01; end
    else if b0 = $FE then begin n := 6; v := 0; end
    else raise EFlac.Create('bad frame number');
    for i := 1 to n do
    begin
      b := RawRead(8);
      if b and $C0 <> $80 then raise EFlac.Create('bad frame number');
      v := (v shl 6) or Int64(b and $3F);
    end;
    { only the shortest coding comes back }
    if v < $80 then canon := 0 else if v < $800 then canon := 1
    else if v < $10000 then canon := 2 else if v < $200000 then canon := 3
    else if v < $4000000 then canon := 4 else if v < $80000000 then canon := 5 else canon := 6;
    if canon <> n then raise EFlac.Create('frame number not in its shortest coding');
    same := Ord(v = pred);
    Hook.Sym(Self, feNumSame, Blocking, 1, same);
    if same = 0 then Hook.Sym(Self, feNum, Blocking, 36, v);
  end
  else
  begin
    same := 0;
    Hook.Sym(Self, feNumSame, Blocking, 1, same);
    if same = 1 then v := pred
    else
    begin
      v := 0;
      Hook.Sym(Self, feNum, Blocking, 36, v);
    end;
    if (v < 0) or (v >= Int64(1) shl 36) then raise EFlac.Create('frame number out of range');
    if v < $80 then RawWrite(v, 8)
    else
    begin
      if v < $800 then n := 1 else if v < $10000 then n := 2 else if v < $200000 then n := 3
      else if v < $4000000 then n := 4 else if v < $80000000 then n := 5 else n := 6;
      case n of
        1: b0 := $C0 or (v shr 6);
        2: b0 := $E0 or (v shr 12);
        3: b0 := $F0 or (v shr 18);
        4: b0 := $F8 or (v shr 24);
        5: b0 := $FC or (v shr 30);
      else b0 := $FE;
      end;
      RawWrite(b0, 8);
      for i := n - 1 downto 0 do RawWrite($80 or ((v shr (6 * i)) and $3F), 8);
    end;
  end;
  LastNum := v;
end;

procedure TFlCoder.Residual(Order: Integer);
var
  meth, pb, esc, po, p, cnt, j, k, n: Integer;
  q, low, u: QWord;
  v: Int64;
begin
  meth := Field(feResMethod, 0, 2);
  if meth > 1 then raise EFlac.Create('reserved residual coding');
  pb := 4 + meth;
  esc := (1 shl pb) - 1;
  po := Field(fePartOrder, 0, 4);
  if ((BlockSize shr po) shl po <> BlockSize) or ((BlockSize shr po) < Order) then
    raise EFlac.Create('bad partition order');
  ResIdx := Order;
  for p := 0 to (1 shl po) - 1 do
  begin
    k := Field(feRice, p, pb);
    cnt := BlockSize shr po;
    if p = 0 then Dec(cnt, Order);
    if k = esc then
    begin
      n := Field(feEscBits, 0, 5);
      RiceK := -1; EscBits := n;
      for j := 1 to cnt do
      begin
        if not Encoding then
        begin
          if n = 0 then v := 0
          else
          begin
            v := Int64(RawRead(n));
            if (v shr (n - 1)) and 1 <> 0 then v := v - (Int64(1) shl n);
          end;
          Hook.Res(Self, v);
        end
        else
        begin
          v := 0;
          Hook.Res(Self, v);
          if n = 0 then
          begin
            if v <> 0 then raise EFlac.Create('residual out of range');
          end
          else
          begin
            if (v < -(Int64(1) shl (n - 1))) or (v >= Int64(1) shl (n - 1)) then
              raise EFlac.Create('residual out of range');
            RawWrite(QWord(v) and ((QWord(1) shl n) - 1), n);
          end;
        end;
        Inc(ResIdx);
      end;
    end
    else
    begin
      RiceK := k; EscBits := 0;
      for j := 1 to cnt do
      begin
        if not Encoding then
        begin
          q := 0;
          repeat
            if Pos >= Int64(Len) * 8 then raise EFlacOverrun.Create('frame overrun');
            if (Data[Pos shr 3] shr (7 - (Pos and 7))) and 1 <> 0 then Break;
            Inc(q);
            Inc(Pos);
          until False;
          Inc(Pos);
          if q > QWord(1) shl 40 then raise EFlac.Create('residual out of range');
          low := RawRead(k);
          u := (q shl k) or low;
          if u and 1 <> 0 then v := -Int64(u shr 1) - 1 else v := Int64(u shr 1);
          Hook.Res(Self, v);
        end
        else
        begin
          v := 0;
          Hook.Res(Self, v);
          if (v > Int64(1) shl 40) or (v < -(Int64(1) shl 40)) then raise EFlac.Create('residual out of range');
          if v < 0 then u := QWord(-v) * 2 - 1 else u := QWord(v) * 2;
          q := u shr k;
          Need(Int64(q) + 1 + k);
          Inc(Pos, q);
          RawWrite(1, 1);
          RawWrite(u and ((QWord(1) shl k) - 1), k);
        end;
        Inc(ResIdx);
      end;
    end;
  end;
end;

procedure TFlCoder.Subframe(Bps: Integer);
var
  t, w, order, prec, i: Integer;
  z: Int64;
begin
  if Field(feSubType, 0, 1) <> 0 then raise EFlac.Create('subframe padding');
  t := Field(feSubType, 1, 6);
  SubKind := t;
  PredOrder := 0;
  w := 0;
  if Field(feWasted, 0, 1) <> 0 then
  begin
    if not Encoding then
    begin
      repeat
        Need(1);
        Inc(w);
        if (Data[Pos shr 3] shr (7 - (Pos and 7))) and 1 <> 0 then Break;
        Inc(Pos);
        if w > Bps then raise EFlac.Create('too many wasted bits');
      until False;
      Inc(Pos);
      z := w - 1;
      Hook.Sym(Self, feWastedK, 0, 6, z);
    end
    else
    begin
      z := 0;
      Hook.Sym(Self, feWastedK, 0, 6, z);
      w := z + 1;
      if w > Bps then raise EFlac.Create('too many wasted bits');
      Need(w);
      Inc(Pos, w - 1);
      RawWrite(1, 1);
    end;
    Dec(Bps, w);
  end;
  if t = 0 then SField(feConst, 0, Bps)
  else if t = 1 then
    for i := 0 to BlockSize - 1 do SField(feVerbatim, 0, Bps)
  else if (t >= 8) and (t <= 12) then
  begin
    order := t - 8;
    PredOrder := order;
    if order > BlockSize then raise EFlac.Create('order past the block');
    for i := 0 to order - 1 do SField(feWarm, i, Bps);
    Residual(order);
  end
  else if t >= 32 then
  begin
    order := t - 31;
    PredOrder := order;
    if order > BlockSize then raise EFlac.Create('order past the block');
    for i := 0 to order - 1 do SField(feWarm, i, Bps);
    prec := Field(feLpcPrec, 0, 4);
    if prec = 15 then raise EFlac.Create('bad coefficient precision');
    Field(feLpcShift, 0, 5);
    for i := 0 to order - 1 do SField(feCoef, i, prec + 1);
    Residual(order);
  end
  else raise EFlac.Create('reserved subframe type');
end;

const
  SR_BPS: array[0..7] of Integer = (0, 8, 12, 0, 16, 20, 24, 32);

procedure TFlCoder.Frame;
var
  blk, bsc, src, ch, ssc, bps, c, b, n: Integer;
  hdrEnd: LongInt;
  crc: Int64;
  saveNum: Int64;
begin
  saveNum := LastNum;
  { what the model sees starts the same in both directions }
  BlockSize := 0; NChan := 0; Assign := 0; Chan := 0; SubKind := 0;
  PredOrder := 0; RiceK := 0; EscBits := 0; ResIdx := 0;
  try
    if Field(feSync, 0, 14) <> $3FFE then raise EFlac.Create('no frame sync');
    if Field(feSync, 1, 1) <> 0 then raise EFlac.Create('reserved bit set');
    blk := Field(feBlocking, 0, 1);
    bsc := Field(feBsCode, 0, 4);
    if bsc = 0 then raise EFlac.Create('reserved block size');
    src := Field(feSrCode, 0, 4);
    if src = 15 then raise EFlac.Create('bad sample rate');
    ch := Field(feChan, 0, 4);
    if ch > 10 then raise EFlac.Create('reserved channel assignment');
    ssc := Field(feSsCode, 0, 3);
    if ssc = 3 then raise EFlac.Create('reserved sample size');
    if Field(feSync, 2, 1) <> 0 then raise EFlac.Create('reserved bit set');
    Number(blk);
    case bsc of
      1: BlockSize := 192;
      2..5: BlockSize := 576 shl (bsc - 2);
      6: BlockSize := Field(feBsExtra, 0, 8) + 1;
      7: BlockSize := Field(feBsExtra, 1, 16) + 1;
    else BlockSize := 256 shl (bsc - 8);
    end;
    if src = 12 then Field(feSrExtra, 0, 8)
    else if src = 13 then Field(feSrExtra, 1, 16)
    else if src = 14 then Field(feSrExtra, 2, 16);
    { the header's CRC-8 }
    hdrEnd := Pos shr 3;
    if Encoding then RawWrite(Crc8(Bytes, hdrEnd), 8)
    else if RawRead(8) <> Crc8(Bytes, hdrEnd) then raise EFlac.Create('header CRC');
    if ssc = 0 then bps := Info.Bps else bps := SR_BPS[ssc];
    if (bps < 4) or (bps > 32) then raise EFlac.Create('bad sample size');
    if ch <= 7 then NChan := ch + 1 else NChan := 2;
    Assign := ch;
    for c := 0 to NChan - 1 do
    begin
      Chan := c;
      b := bps;
      if ((ch = 8) and (c = 1)) or ((ch = 9) and (c = 0)) or ((ch = 10) and (c = 1)) then Inc(b);
      Subframe(b);
    end;
    { zero bits to the byte, then the frame's CRC-16 }
    n := (8 - (Pos and 7)) and 7;
    if Encoding then Inc(Pos, n)
    else if RawRead(n) <> 0 then raise EFlac.Create('frame padding');
    crc := Crc16(Bytes, Pos shr 3);
    if Encoding then RawWrite(crc, 16)
    else if Int64(RawRead(16)) <> crc then raise EFlac.Create('frame CRC');
    HaveLast := True;
    LastBlock := BlockSize;
  except
    LastNum := saveNum;
    raise;
  end;
end;

{ ---------------------------------------------------------------- round trip }

type
  TFlTape = class(TFlHook)
    V: array of Int64;
    Cnt, At: LongInt;
    procedure Put(Coder: TFlCoder; var X: Int64);
    procedure Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var X: Int64); override;
    procedure Res(C: TFlCoder; var X: Int64); override;
  end;

procedure TFlTape.Put(Coder: TFlCoder; var X: Int64);
begin
  if not Coder.Encoding then
  begin
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 1024);
    V[Cnt] := X;
    Inc(Cnt);
  end
  else
  begin
    if At >= Cnt then raise EFlac.Create('more fields written than read');
    X := V[At];
    Inc(At);
  end;
end;

procedure TFlTape.Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var X: Int64);
begin
  Put(C, X);
end;

procedure TFlTape.Res(C: TFlCoder; var X: Int64);
begin
  Put(C, X);
end;

var
  Tape: TFlTape = nil;

function FlacRoundTrip(C: TFlCoder; P: PByte; Len: LongInt): Boolean;
var
  tp: TFlTape;
  hook: TFlHook;
  used: LongInt;
  hl: Boolean;
  ln: Int64;
  lb: Integer;
begin
  Result := False;
  if not FlacIsFrame(P, Len) then Exit;
  hook := C.Hook;
  hl := C.HaveLast; ln := C.LastNum; lb := C.LastBlock;
  tp := TFlTape.Create;
  try
    try
      C.Hook := tp;
      C.InitDecode(P, Len);
      C.Frame;
      used := C.OutBytes;
      C.HaveLast := hl; C.LastNum := ln; C.LastBlock := lb;
      C.InitEncode(Len);
      C.Frame;
      if (C.OutBytes <> used) or (tp.At <> tp.Cnt) then Exit;
      Result := CompareByte(C.Out[0], P^, used) = 0;
    except
      on EFlac do Result := False;
    end;
  finally
    C.Hook := hook;
    C.HaveLast := hl; C.LastNum := ln; C.LastBlock := lb;
    tp.Free;
  end;
end;

initialization
  InitCrc;
end.
