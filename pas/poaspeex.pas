{ Speex: a packet read down to the fields of its frames (in-band messages,
  the narrowband layer's submode, LSP indices, pitch, gains and codebook
  indices, and the wideband and ultra-wideband layers' fields), without
  decoding any audio.
  Speex's fields have fixed widths, set by the submode of their layer, so
  the reader is written once and works in both directions through a
  TSxCoder: reading a packet, the coder takes each field from its bits;
  writing one, it writes the field it is given. A hook sees every field:
  the model codes it there.
  The fields, their order and widths follow libspeex 1.2 (libspeex/
  nb_celp.c, sb_celp.c, modes.c, modes_wb.c, quant_lsp.c, ltp.c,
  cb_search.c, speex_callbacks.c), which is
  Copyright 2002-2008 Xiph.org Foundation, Jean-Marc Valin,
  Copyright 2005-2007 Analog Devices Inc.,
  under the BSD licence in doc/speex-COPYING. Only the parts that decide
  which fields a packet holds are here. }
unit poaspeex;

{$I poa.inc}

interface

uses SysUtils;

type
  ESpeex = class(Exception);

  { What a field is, for the model. }
  TSxElem = (seNbFlag, seNbMode, seInbandId, seInbandData, seUserSize, seUserData,
    seLsp, seOlPitch, seForcedGain, seQe, seExtra, sePitch, sePitchGain, seSubGain,
    seSign, seShape,
    seWbFlag, seWbMode, seWbLsp, seWbFold, seWbQgc, seWbSign, seWbShape,
    seTail);

  { What a stream's header says that its packets need. }
  TSxSetup = record
    Mode: Integer;            { 0 narrowband, 1 wideband, 2 ultra-wideband }
    Fpp: Integer;             { frames in a packet }
    Extra: Integer;           { extra headers after the comment }
  end;

  TSxCoder = class;

  { Sees every field. Reading (Coder.Encoding = False) V holds the field
    read; writing, the hook must set it. Range: the field is 0..Range-1.
    Ctx: which of the element's fields this is (LSP index, sub-vector). }
  TSxHook = class
    procedure Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
      var V: LongInt); virtual; abstract;
  end;

  TSxCoder = class
  public
    Encoding: Boolean;
    Hook: TSxHook;
    Setup: TSxSetup;
    Data: PByte;
    Len: LongInt;                 { the packet's size, the same both ways }
    Pos: Int64;                   { in bits }
    Out: array of Byte;
    { where the reader is, for the model }
    Frame, Layer, SubMode, Sub: Integer;
    constructor Create(const ASetup: TSxSetup);
    procedure InitDecode(P: PByte; ALen: LongInt);
    procedure InitEncode(ALen: LongInt);
    { the packet, read or written; raises ESpeex when it is not one this
      reader can write back }
    procedure Packet;
    function OutBytes: LongInt;
  private
    function Remaining: Int64;
    procedure Need(N: Integer);
    function RawRead(N: Integer): LongWord;
    procedure RawWrite(V: LongWord; N: Integer);
    function Field(El: TSxElem; Ctx: LongInt; N: Integer): LongWord;
    { a layer flag that is read only when it is 1 (the decoder peeks it) }
    function PeekFlag(El: TSxElem): Boolean;
    function NbLayer: Boolean;
    procedure WbLayer(Uwb: Boolean);
  end;

{ The Speex header packet (80 bytes): its mode, frames per packet and extra
  headers. False when it is not one. }
function SpeexReadHeader(P: PByte; Len: LongInt; out S: TSxSetup): Boolean;

{ Whether the packet P[0..Len-1] is read to its fields and written back
  byte for byte (the bytes after its fields taken as they are). }
function SpeexRoundTrip(C: TSxCoder; P: PByte; Len: LongInt): Boolean;

implementation

type
  TNbSubmode = record
    LspN: Integer;          { 6-bit LSP indices: 3 (lbr) or 5 }
    LbrPitch: Boolean;      { a 7-bit open-loop pitch per frame }
    ForcedGain: Boolean;    { a 4-bit pitch gain per frame }
    PitchBits, GainBits: Integer;   { per subframe (3-tap pitch); 0 0: none }
    SubGain: Integer;       { bits of a subframe's gain: 0, 1 or 3 }
    NSub, ShapeBits: Integer;       { the innovation's sub-vectors; 0: noise }
    HaveSign: Boolean;
    Double: Boolean;        { the innovation twice }
  end;
  TWbSubmode = record
    NSub, ShapeBits: Integer;   { 0: folding (a 5-bit gain per subframe) }
    HaveSign, Double: Boolean;
  end;

const
  NB: array[1..8] of TNbSubmode = (
    (LspN: 3; LbrPitch: True;  ForcedGain: True;  PitchBits: 0; GainBits: 0; SubGain: 0; NSub: 0; ShapeBits: 0; HaveSign: False; Double: False),
    (LspN: 3; LbrPitch: True;  ForcedGain: False; PitchBits: 0; GainBits: 5; SubGain: 0; NSub: 4; ShapeBits: 4; HaveSign: False; Double: False),
    (LspN: 3; LbrPitch: False; ForcedGain: False; PitchBits: 7; GainBits: 5; SubGain: 1; NSub: 4; ShapeBits: 5; HaveSign: False; Double: False),
    (LspN: 3; LbrPitch: False; ForcedGain: False; PitchBits: 7; GainBits: 5; SubGain: 1; NSub: 5; ShapeBits: 7; HaveSign: False; Double: False),
    (LspN: 5; LbrPitch: False; ForcedGain: False; PitchBits: 7; GainBits: 7; SubGain: 3; NSub: 8; ShapeBits: 6; HaveSign: False; Double: False),
    (LspN: 5; LbrPitch: False; ForcedGain: False; PitchBits: 7; GainBits: 7; SubGain: 3; NSub: 8; ShapeBits: 8; HaveSign: False; Double: False),
    (LspN: 5; LbrPitch: False; ForcedGain: False; PitchBits: 7; GainBits: 7; SubGain: 3; NSub: 8; ShapeBits: 6; HaveSign: False; Double: True),
    (LspN: 3; LbrPitch: True;  ForcedGain: True;  PitchBits: 0; GainBits: 0; SubGain: 0; NSub: 2; ShapeBits: 5; HaveSign: False; Double: False));
  WB: array[1..4] of TWbSubmode = (
    (NSub: 0; ShapeBits: 0; HaveSign: False; Double: False),
    (NSub: 4; ShapeBits: 5; HaveSign: False; Double: False),
    (NSub: 5; ShapeBits: 7; HaveSign: True;  Double: False),
    (NSub: 5; ShapeBits: 7; HaveSign: True;  Double: True));
  NSUBFRAMES = 4;

function LE32(P: PByte): LongInt;
begin
  Result := LongInt(LongWord(P[0]) or (LongWord(P[1]) shl 8) or
    (LongWord(P[2]) shl 16) or (LongWord(P[3]) shl 24));
end;

function SpeexReadHeader(P: PByte; Len: LongInt; out S: TSxSetup): Boolean;
begin
  Result := False;
  S.Mode := 0; S.Fpp := 1; S.Extra := 0;
  if (Len < 80) or (CompareByte(P^, PChar('Speex   ')^, 8) <> 0) then Exit;
  S.Mode := LE32(P + 40);
  S.Fpp := LE32(P + 64);
  S.Extra := LE32(P + 68);
  if (S.Mode < 0) or (S.Mode > 2) then Exit;
  if (S.Fpp < 1) or (S.Fpp > 64) then Exit;
  if (S.Extra < 0) or (S.Extra > 1000) then Exit;
  Result := True;
end;

constructor TSxCoder.Create(const ASetup: TSxSetup);
begin
  inherited Create;
  Setup := ASetup;
end;

procedure TSxCoder.InitDecode(P: PByte; ALen: LongInt);
begin
  Encoding := False;
  Data := P; Len := ALen; Pos := 0;
  Frame := 0; Layer := 0; SubMode := 0; Sub := 0;
end;

procedure TSxCoder.InitEncode(ALen: LongInt);
begin
  Encoding := True;
  Data := nil; Len := ALen; Pos := 0;
  Frame := 0; Layer := 0; SubMode := 0; Sub := 0;
  if Length(Out) < ALen + 8 then SetLength(Out, ALen + 8);
  FillChar(Out[0], Length(Out), 0);
end;

function TSxCoder.OutBytes: LongInt;
begin
  Result := (Pos + 7) shr 3;
end;

function TSxCoder.Remaining: Int64;
begin
  Result := Int64(Len) * 8 - Pos;
end;

procedure TSxCoder.Need(N: Integer);
begin
  if Pos + N > Int64(Len) * 8 then raise ESpeex.Create('packet overrun');
end;

function TSxCoder.RawRead(N: Integer): LongWord;
var i: Integer;
begin
  Need(N);
  Result := 0;
  for i := 1 to N do
  begin
    Result := (Result shl 1) or ((Data[Pos shr 3] shr (7 - (Pos and 7))) and 1);
    Inc(Pos);
  end;
end;

procedure TSxCoder.RawWrite(V: LongWord; N: Integer);
var i: Integer;
begin
  Need(N);
  for i := N - 1 downto 0 do
  begin
    if (V shr i) and 1 <> 0 then
      Out[Pos shr 3] := Out[Pos shr 3] or (1 shl (7 - (Pos and 7)));
    Inc(Pos);
  end;
end;

function TSxCoder.Field(El: TSxElem; Ctx: LongInt; N: Integer): LongWord;
var v: LongInt;
begin
  if N = 0 then Exit(0);
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, El, Ctx, LongWord(1) shl N, v);
    if (v < 0) or (LongWord(v) shr N <> 0) then raise ESpeex.Create('field out of range');
    RawWrite(LongWord(v), N);
  end
  else
  begin
    v := LongInt(RawRead(N));
    Hook.Sym(Self, El, Ctx, LongWord(1) shl N, v);
  end;
  Result := LongWord(v);
end;

function TSxCoder.PeekFlag(El: TSxElem): Boolean;
var v: LongInt;
begin
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, El, 0, 2, v);
    if (v < 0) or (v > 1) then raise ESpeex.Create('flag out of range');
    if v = 1 then RawWrite(1, 1);
  end
  else
  begin
    v := 0;
    if (Remaining > 0) and ((Data[Pos shr 3] shr (7 - (Pos and 7))) and 1 = 1) then
    begin
      v := 1;
      Inc(Pos);
    end;
    Hook.Sym(Self, El, 0, 2, v);
  end;
  Result := v = 1;
end;

{ The narrowband layer, after any in-band messages; False at a terminator
  or where the decoder would stop. }
function TSxCoder.NbLayer: Boolean;
var
  m, id, adv, sz, i, j, k: LongInt;
  s: TNbSubmode;
begin
  Result := False;
  Layer := 0; Sub := 0;
  repeat
    if Remaining < 5 then Exit;
    if Field(seNbFlag, 0, 1) <> 0 then
      raise ESpeex.Create('a wideband block where the narrowband one goes');
    m := Field(seNbMode, 0, 4);
    if m = 15 then Exit;
    if m = 14 then
    begin
      id := Field(seInbandId, 0, 4);
      if id < 2 then adv := 1 else if id < 8 then adv := 4 else if id < 10 then adv := 8
      else if id < 12 then adv := 16 else if id < 14 then adv := 32 else adv := 64;
      while adv > 0 do
      begin
        if adv > 16 then k := 16 else k := adv;
        Field(seInbandData, id, k);
        Dec(adv, k);
      end;
    end
    else if m = 13 then
    begin
      sz := Field(seUserSize, 0, 4);
      Field(seUserData, 0, 5);
      for i := 1 to sz do Field(seUserData, 1, 8);
    end
    else if m > 8 then raise ESpeex.Create('invalid mode');
  until m <= 8;
  SubMode := m;
  Result := True;
  if m = 0 then Exit;
  s := NB[m];
  for i := 0 to s.LspN - 1 do Field(seLsp, i + 8 * Ord(s.LspN = 5), 6);
  if s.LbrPitch then Field(seOlPitch, 0, 7);
  if s.ForcedGain then Field(seForcedGain, 0, 4);
  Field(seQe, 0, 5);
  if m = 1 then Field(seExtra, 0, 4);
  for i := 0 to NSUBFRAMES - 1 do
  begin
    Sub := i;
    Field(sePitch, 0, s.PitchBits);
    Field(sePitchGain, 0, s.GainBits);
    Field(seSubGain, 0, s.SubGain);
    for k := 0 to Ord(s.Double) do
      for j := 0 to s.NSub - 1 do
      begin
        if s.HaveSign then Field(seSign, j, 1);
        Field(seShape, j + 16 * k, s.ShapeBits);
      end;
  end;
end;

procedure TSxCoder.WbLayer(Uwb: Boolean);
var
  m, i, j, k: LongInt;
  s: TWbSubmode;
begin
  Layer := 1 + Ord(Uwb); Sub := 0;
  if not PeekFlag(seWbFlag) then begin SubMode := 0; Exit; end;
  m := Field(seWbMode, Layer, 3);
  SubMode := m;
  if (m = 0) or (m > 4) or (Uwb and (m <> 1)) then
    if m = 0 then Exit else raise ESpeex.Create('invalid wideband mode');
  s := WB[m];
  Field(seWbLsp, 0, 6);
  Field(seWbLsp, 1, 6);
  for i := 0 to NSUBFRAMES - 1 do
  begin
    Sub := i;
    if s.NSub = 0 then Field(seWbFold, 0, 5)
    else
    begin
      Field(seWbQgc, 0, 4);
      for k := 0 to Ord(s.Double) do
        for j := 0 to s.NSub - 1 do
        begin
          if s.HaveSign then Field(seWbSign, j, 1);
          Field(seWbShape, j + 16 * k, s.ShapeBits);
        end;
    end;
  end;
end;

procedure TSxCoder.Packet;
var f, n: Integer;
begin
  for f := 0 to Setup.Fpp - 1 do
  begin
    Frame := f;
    if not NbLayer then Break;
    if Setup.Mode >= 1 then WbLayer(False);
    if Setup.Mode >= 2 then WbLayer(True);
  end;
  Layer := 3;
  n := (8 - (Pos and 7)) and 7;
  Field(seTail, 0, n);
end;

{ ---------------------------------------------------------------- round trip }

type
  TSxTape = class(TSxHook)
    V: array of LongInt;
    Cnt, At: LongInt;
    procedure Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
      var X: LongInt); override;
  end;

procedure TSxTape.Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
  var X: LongInt);
begin
  if not Coder.Encoding then
  begin
    { 16 bits of in-band data: the model keeps a field in a SmallInt, so
      such a packet goes as plain bytes, which every release reads }
    if X > High(SmallInt) then raise ESpeex.Create('field too large for the model');
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 256);
    V[Cnt] := X;
    Inc(Cnt);
  end
  else
  begin
    if At >= Cnt then raise ESpeex.Create('more fields written than read');
    X := V[At];
    Inc(At);
  end;
end;

function SpeexRoundTrip(C: TSxCoder; P: PByte; Len: LongInt): Boolean;
var
  tape: TSxTape;
  hook: TSxHook;
  used: LongInt;
begin
  Result := False;
  if Len <= 0 then Exit;
  hook := C.Hook;
  tape := TSxTape.Create;
  try
    try
      C.Hook := tape;
      C.InitDecode(P, Len);
      C.Packet;
      used := C.OutBytes;
      C.InitEncode(Len);
      C.Packet;
      if (C.OutBytes <> used) or (tape.At <> tape.Cnt) then Exit;
      Result := CompareByte(C.Out[0], P^, used) = 0;
    except
      on ESpeex do Result := False;
    end;
  finally
    C.Hook := hook;
    tape.Free;
  end;
end;

end.
