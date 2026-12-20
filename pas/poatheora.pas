{ Theora (the Theora I specification, libtheora 1.2): a frame read down to
  the symbols it carries (frame type and qi values, the coded block flags'
  runs, macro block modes, motion vectors, block qi runs, and the DCT
  tokens with their extra bits), without decoding any picture.
  Theora's codes are fixed: the run codes, the mode and motion vector codes
  of the specification, and the 80 Huffman codebooks of the stream's setup
  header. So the reader is written once and works in both directions
  through a TThCoder: reading a frame, the coder takes each symbol from the
  packet's bits; writing one, it writes the code of the symbol it is given.
  A hook sees every symbol: the model codes it there.
  The order of the symbols and the frame geometry (super blocks, their
  Hilbert order, macro blocks) follow libtheora (lib/decode.c, state.c,
  huffdec.c, dequant.c, decinfo.c), which is
  Copyright (C) 2002-2009 Xiph.org Foundation,
  under the BSD licence in doc/theora-COPYING. Only the parts that decide
  which symbols a frame holds are here. }
unit poatheora;

{$I poa.inc}

interface

uses SysUtils;

const
  TH_NHUFF = 80;           { Huffman codebooks in a setup header }
  TH_NTOKENS = 32;         { DCT tokens }
  TH_INF_EOB = High(LongInt);
  { the largest frame read here, in pixels: a reader keeps 3 bytes per
    coefficient (37 MB at this size, 4:4:4); a larger stream's frames stay
    bytes }
  TH_MAX_PIXELS = 2048 * 2048;

  { macro block modes }
  TH_INTER_NOMV = 0; TH_INTRA = 1; TH_INTER_MV = 2; TH_INTER_MV_LAST = 3;
  TH_INTER_MV_LAST2 = 4; TH_GOLDEN_NOMV = 5; TH_GOLDEN_MV = 6;
  TH_INTER_MV_FOUR = 7;

  { extra bits after each DCT token }
  TH_TOKEN_EXTRA: array[0..TH_NTOKENS - 1] of Byte = (
    0, 0, 0, 2, 3, 4, 12, 3, 6,
    0, 0, 0, 0,
    1, 1, 1, 1, 2, 3, 4, 5, 6, 10,
    1, 1, 1, 1, 1, 3, 4,
    2, 3);

type
  ETheora = class(Exception);

  { What a symbol is, for the model. }
  TThElem = (teData, teFrameType, teQi, teQiMore, teIntraRsv,
    teSbPartFlag, teSbPartRun, teSbFullFlag, teSbFullRun, teBlkFlag, teBlkRun,
    teModeScheme, teModeAlpha, teMode, teMvClc, teMv,
    teQiiFlag, teQiiRun, teQii2Flag, teQii2Run,
    teHuffIdx, teToken, teExtra, teTail);

  { One Huffman codebook of the setup header: the tree, to read a token;
    each token's code, to write it. }
  TThHuff = record
    { node k: Child[k][bit]; a leaf is -1 - token }
    Child: array of array[0..1] of LongInt;
    Code: array[0..TH_NTOKENS - 1] of LongWord;
    Len: array[0..TH_NTOKENS - 1] of ShortInt;   { -1: not in the codebook }
    Lone: LongInt;     { the token of a codebook of one code of no bits, or -1 }
  end;

  { What a stream's three headers say that the frames need. }
  TThSetup = class
  public
    FrameW, FrameH: LongInt;       { in pixels, multiples of 16 }
    PixelFmt: Integer;             { 0 4:2:0, 2 4:2:2, 3 4:4:4 }
    Huff: array[0..TH_NHUFF - 1] of TThHuff;
    { the geometry }
    NFrags, NSbs, NMbs: LongInt;
    PlaneHFrags, PlaneVFrags, PlaneFrag0, PlaneNSbs, PlaneSb0: array[0..2] of LongInt;
    { per super block: its 16 fragments in Hilbert order (quad * 4 + block;
      -1 outside the frame) and which quadrants are inside }
    SbMap: array of array[0..15] of LongInt;
    SbQuadValid: array of Byte;
    { per macro block (luma super block * 4 + quad): its four luma
      fragments (-1 when the macro block is outside) }
    MbLuma: array of array[0..3] of LongInt;
    { per fragment: its plane, column and row }
    FragPlane: array of Byte;
    FragX, FragY: array of LongInt;
    HaveGeometry: Boolean;
    function ReadIdent(const P; Len: LongInt): Boolean;
    function ReadSetup(const P; Len: LongInt): Boolean;
    { the geometry arrays: built by the first coder made for the setup,
      freed when no coder needs them (a file with many streams keeps one) }
    procedure BuildGeometry;
    procedure FreeGeometry;
  end;

  TThCoder = class;

  { Sees every symbol. Reading (Coder.Encoding = False) V holds the symbol
    read; writing, the hook must set it. Range: the alphabet is 0..Range-1
    (for the runs, 1..Range-1). Ctx: a further context the reader gives. }
  TThHook = class
    procedure Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
      var V: LongInt); virtual; abstract;
  end;

  TThCoder = class
  public
    Encoding: Boolean;
    Hook: TThHook;
    Setup: TThSetup;
    { the bits: read from Data, or written to Out }
    Data: PByte;
    Len: LongInt;                  { the packet's size, the same both ways }
    Pos: Int64;                    { in bits }
    Out: array of Byte;
    { the frame's state, for the model }
    FrameType: Integer;            { 0 intra, 1 inter }
    NQis: Integer;
    Qis: array[0..2] of Integer;
    SbPartial, SbFully: array of Boolean;
    Coded: array of Boolean;       { per fragment }
    CodedList: array of LongInt;   { the coded fragments, in coded order }
    NCodedPlane: array[0..2] of LongInt;
    MbMode: array of ShortInt;     { per macro block; -1 outside }
    Qii: array of Byte;            { per fragment }
    Next: array of Byte;           { per fragment: the next coefficient to read }
    Live: array of LongInt;        { Tokens: the coded fragments not yet ended }
    Coef: array of SmallInt;       { per fragment * 64: the coefficient values }
    TokenAt: array of ShortInt;    { per fragment * 64: the token that started there, -1 none }
    HuffIdx: array[0..1, 0..1] of Integer;   { [dc/ac][luma/chroma] }
    CurZzi, CurPlane: Integer;
    CurFrag: LongInt;
    constructor Create(ASetup: TThSetup);
    procedure InitDecode(P: PByte; ALen: LongInt);
    procedure InitEncode(ALen: LongInt);
    { the frame, read or written; raises ETheora when it is not one this
      reader can write back }
    procedure Frame;
    { the bytes the frame's bits take: past Len when the packet left out its
      last zero bytes }
    function OutBytes: LongInt;
    { encoding: whether the bits past Len are all zeros (the packet holds
      only its first Len bytes) }
    function TailZero: Boolean;
  private
    procedure Need(N: Integer);
    function RawRead(N: Integer): LongWord;
    procedure RawWrite(V: LongWord; N: Integer);
    function Bits(El: TThElem; Ctx: LongInt; N: Integer): LongWord;
    function SbRun(El: TThElem; Ctx: LongInt): LongInt;
    function BlkRun(Ctx: LongInt): LongInt;
    function ModeIdx(Clc: Boolean; Ctx: LongInt): Integer;
    function MvComp(Clc: Boolean; Ctx: LongInt): Integer;
    function Token(Table: Integer; Ctx: LongInt): Integer;
    procedure CodedFlags;
    procedure Modes;
    procedure Mvs;
    procedure BlockQis;
    procedure Tokens;
  end;

{ The packet type of a Theora header ($80 ident, $81 comment, $82 setup),
  or -1 for a frame. }
function TheoraHeaderType(P: PByte; Len: LongInt): Integer;

{ Whether the frame P[0..Len-1] is read to its symbols and written back
  byte for byte (the bytes after its symbols taken as they are). C is a
  coder for the stream's setup; its hook is left as it was. }
function TheoraRoundTrip(C: TThCoder; P: PByte; Len: LongInt): Boolean;

implementation

{ ---------------------------------------------------------------- bits }

type
  TBitReader = record
    P: PByte;
    Len: LongInt;
    Pos: Int64;
  end;

function BrRead(var B: TBitReader; N: Integer): LongWord;
var i: Integer; byt: LongInt;
begin
  Result := 0;
  for i := 1 to N do
  begin
    byt := B.Pos shr 3;
    if byt >= B.Len then raise ETheora.Create('header ends early');
    Result := (Result shl 1) or ((B.P[byt] shr (7 - (B.Pos and 7))) and 1);
    Inc(B.Pos);
  end;
end;

function ILog(V: LongWord): Integer;
begin
  Result := 0;
  while V <> 0 do begin Inc(Result); V := V shr 1; end;
end;

function TheoraHeaderType(P: PByte; Len: LongInt): Integer;
begin
  Result := -1;
  if (Len >= 7) and (P[0] and $80 <> 0) and (P[1] = Ord('t')) and (P[2] = Ord('h'))
    and (P[3] = Ord('e')) and (P[4] = Ord('o')) and (P[5] = Ord('r')) and (P[6] = Ord('a')) then
    Result := P[0];
end;

{ ---------------------------------------------------------------- setup }

function TThSetup.ReadIdent(const P; Len: LongInt): Boolean;
var b: TBitReader;
begin
  Result := False;
  b.P := @P; b.Len := Len; b.Pos := 7 * 8;
  try
    if BrRead(b, 8) <> 3 then Exit;                 { version major }
    BrRead(b, 16);                                  { minor, subminor }
    FrameW := LongInt(BrRead(b, 16)) shl 4;
    FrameH := LongInt(BrRead(b, 16)) shl 4;
    BrRead(b, 24); BrRead(b, 24); BrRead(b, 16);    { picture size and offset }
    BrRead(b, 32); BrRead(b, 32);                   { frame rate }
    BrRead(b, 24); BrRead(b, 24); BrRead(b, 8);     { aspect, colour space }
    BrRead(b, 24); BrRead(b, 6); BrRead(b, 5);      { bitrate, quality, granule shift }
    PixelFmt := BrRead(b, 2);
  except
    on ETheora do Exit;
  end;
  if (FrameW = 0) or (FrameH = 0) or (PixelFmt = 1) then Exit;
  if Int64(FrameW) * FrameH > TH_MAX_PIXELS then Exit;
  Result := True;
end;

function TThSetup.ReadSetup(const P; Len: LongInt): Boolean;
var
  b: TBitReader;
  nbits, nbm, i, qi, t, nleaves: LongInt;

  { a node of codebook t in preorder: 0 and its two branches, or 1 and a
    5-bit token; the code is the path, 0 first }
  function ReadNode(Depth: Integer; Path: LongWord): LongInt;
  var tok, node: LongInt;
  begin
    with Huff[t] do
      if BrRead(b, 1) = 1 then
      begin
        Inc(nleaves);
        if nleaves > 32 then raise ETheora.Create('too many leaves');
        tok := BrRead(b, 5);
        { a token twice: not a codebook this reader can write back }
        if Len[tok] >= 0 then raise ETheora.Create('token twice');
        Len[tok] := Depth;
        Code[tok] := Path;
        Result := -1 - tok;
      end
      else
      begin
        if Depth >= 32 then raise ETheora.Create('code too long');
        node := Length(Child);
        SetLength(Child, node + 1);
        Child[node][0] := ReadNode(Depth + 1, Path shl 1);
        Child[node][1] := ReadNode(Depth + 1, (Path shl 1) or 1);
        Result := node;
      end;
  end;

var root: LongInt;
begin
  Result := False;
  b.P := @P; b.Len := Len; b.Pos := 7 * 8;
  try
    { the quantizer parameters, skipped }
    nbits := BrRead(b, 3);
    for qi := 0 to 63 do BrRead(b, nbits);
    nbits := BrRead(b, 4) + 1;
    for qi := 0 to 63 do BrRead(b, nbits);
    nbits := BrRead(b, 4) + 1;
    for qi := 0 to 63 do BrRead(b, nbits);
    nbm := BrRead(b, 9) + 1;
    for i := 1 to nbm * 64 do BrRead(b, 8);
    nbits := ILog(LongWord(nbm - 1));
    for i := 0 to 5 do
    begin
      if i > 0 then
        if BrRead(b, 1) = 0 then
        begin
          if i >= 3 then BrRead(b, 1);
          Continue;
        end;
      BrRead(b, nbits);
      qi := 0;
      while qi < 63 do
      begin
        qi := qi + LongInt(BrRead(b, ILog(LongWord(62 - qi)))) + 1;
        BrRead(b, nbits);
      end;
      if qi > 63 then Exit;
    end;
    { the Huffman codebooks; node 0 is the root, unless the codebook is a
      lone leaf }
    for t := 0 to TH_NHUFF - 1 do
      with Huff[t] do
      begin
        for i := 0 to TH_NTOKENS - 1 do begin Len[i] := -1; Code[i] := 0; end;
        SetLength(Child, 0);
        nleaves := 0;
        root := ReadNode(0, 0);
        if root < 0 then Lone := -1 - root else Lone := -1;
      end;
  except
    on ETheora do Exit;
  end;
  Result := True;
end;

procedure TThSetup.FreeGeometry;
begin
  SbMap := nil; SbQuadValid := nil; MbLuma := nil;
  FragPlane := nil; FragX := nil; FragY := nil;
  HaveGeometry := False;
end;

procedure TThSetup.BuildGeometry;
const
  SB_MAP: array[0..3, 0..3, 0..1] of Byte = (
    ((0, 0), (0, 1), (3, 2), (3, 3)),
    ((0, 3), (0, 2), (3, 1), (3, 0)),
    ((1, 0), (1, 3), (2, 0), (2, 3)),
    ((1, 1), (1, 2), (2, 1), (2, 2)));
  MB_MAP: array[0..1, 0..1] of Byte = ((0, 3), (1, 2));
var
  pli, hdec, vdec, sbi, x, y, i, j, imax, jmax, quadi, ymb, xmb, mbx, mby: LongInt;
  f, mbi: LongInt;
begin
  hdec := Ord(PixelFmt and 1 = 0);
  vdec := Ord(PixelFmt and 2 = 0);
  PlaneHFrags[0] := FrameW shr 3; PlaneVFrags[0] := FrameH shr 3;
  for pli := 1 to 2 do
  begin
    PlaneHFrags[pli] := (PlaneHFrags[0] + hdec) shr hdec;
    PlaneVFrags[pli] := (PlaneVFrags[0] + vdec) shr vdec;
  end;
  NFrags := 0; NSbs := 0;
  for pli := 0 to 2 do
  begin
    PlaneFrag0[pli] := NFrags;
    PlaneSb0[pli] := NSbs;
    NFrags := NFrags + PlaneHFrags[pli] * PlaneVFrags[pli];
    PlaneNSbs[pli] := ((PlaneHFrags[pli] + 3) shr 2) * ((PlaneVFrags[pli] + 3) shr 2);
    NSbs := NSbs + PlaneNSbs[pli];
  end;
  NMbs := PlaneNSbs[0] * 4;
  SetLength(SbMap, NSbs);
  SetLength(SbQuadValid, NSbs);
  SetLength(FragPlane, NFrags);
  SetLength(FragX, NFrags);
  SetLength(FragY, NFrags);
  for pli := 0 to 2 do
    for y := 0 to PlaneVFrags[pli] - 1 do
      for x := 0 to PlaneHFrags[pli] - 1 do
      begin
        f := PlaneFrag0[pli] + y * PlaneHFrags[pli] + x;
        FragPlane[f] := pli; FragX[f] := x; FragY[f] := y;
      end;
  for pli := 0 to 2 do
  begin
    sbi := PlaneSb0[pli];
    y := 0;
    while y < PlaneVFrags[pli] do
    begin
      imax := PlaneVFrags[pli] - y; if imax > 4 then imax := 4;
      x := 0;
      while x < PlaneHFrags[pli] do
      begin
        jmax := PlaneHFrags[pli] - x; if jmax > 4 then jmax := 4;
        for i := 0 to 15 do SbMap[sbi][i] := -1;
        for i := 0 to imax - 1 do
          for j := 0 to jmax - 1 do
            SbMap[sbi][SB_MAP[i][j][0] * 4 + SB_MAP[i][j][1]] :=
              PlaneFrag0[pli] + (y + i) * PlaneHFrags[pli] + x + j;
        SbQuadValid[sbi] := 0;
        for quadi := 0 to 3 do
          { the upper left block of a quadrant: index 0, but 2 in quadrant 3 }
          if SbMap[sbi][quadi * 4 + (quadi and (quadi shl 1))] >= 0 then
            SbQuadValid[sbi] := SbQuadValid[sbi] or (1 shl quadi);
        Inc(sbi);
        Inc(x, 4);
      end;
      Inc(y, 4);
    end;
  end;
  HaveGeometry := True;
  SetLength(MbLuma, NMbs);
  sbi := 0;
  y := 0;
  while y < PlaneVFrags[0] do
  begin
    x := 0;
    while x < PlaneHFrags[0] do
    begin
      for ymb := 0 to 1 do
        for xmb := 0 to 1 do
        begin
          mbi := sbi * 4 + MB_MAP[ymb][xmb];
          mbx := x or (xmb shl 1);
          mby := y or (ymb shl 1);
          for i := 0 to 3 do MbLuma[mbi][i] := -1;
          if (mbx >= PlaneHFrags[0]) or (mby >= PlaneVFrags[0]) then Continue;
          for i := 0 to 1 do
            for j := 0 to 1 do
              MbLuma[mbi][i * 2 + j] := (mby + i) * PlaneHFrags[0] + mbx + j;
        end;
      Inc(sbi);
      Inc(x, 4);
    end;
    Inc(y, 4);
  end;
end;

{ ---------------------------------------------------------------- coder }

constructor TThCoder.Create(ASetup: TThSetup);
begin
  inherited Create;
  Setup := ASetup;
  if not Setup.HaveGeometry then Setup.BuildGeometry;
  SetLength(SbPartial, Setup.NSbs);
  SetLength(SbFully, Setup.NSbs);
  SetLength(Coded, Setup.NFrags);
  SetLength(CodedList, Setup.NFrags);
  SetLength(MbMode, Setup.NMbs);
  SetLength(Qii, Setup.NFrags);
  SetLength(Next, Setup.NFrags);
  SetLength(Live, Setup.NFrags);
  SetLength(Coef, Int64(Setup.NFrags) * 64);
  SetLength(TokenAt, Int64(Setup.NFrags) * 64);
end;

{ what the model may look at before the frame sets it: the same both ways }
procedure ResetFrame(C: TThCoder);
begin
  C.FrameType := 0; C.NQis := 1;
  C.Qis[0] := 0; C.Qis[1] := 0; C.Qis[2] := 0;
  C.CurZzi := 0; C.CurPlane := 0; C.CurFrag := 0;
end;

procedure TThCoder.InitDecode(P: PByte; ALen: LongInt);
begin
  ResetFrame(Self);
  Encoding := False;
  Data := P; Len := ALen; Pos := 0;
end;

procedure TThCoder.InitEncode(ALen: LongInt);
begin
  ResetFrame(Self);
  Encoding := True;
  Data := nil; Len := ALen; Pos := 0;
  if Length(Out) < ALen + 8 then SetLength(Out, ALen + 8);
  FillChar(Out[0], Length(Out), 0);
end;

function TThCoder.OutBytes: LongInt;
begin
  Result := (Pos + 7) shr 3;
end;

function TThCoder.TailZero: Boolean;
var i: LongInt;
begin
  Result := True;
  for i := Len to OutBytes - 1 do
    if Out[i] <> 0 then Exit(False);
end;

{ Past the packet's end a reader sees zeros (as libtheora's): an encoder
  may leave out the last zero bytes. A frame that goes more than 64 KB past
  it is not one. }
procedure TThCoder.Need(N: Integer);
var room: LongInt;
begin
  if Pos + N > Int64(Len) * 8 + 8 * 65536 then raise ETheora.Create('frame overrun');
  if Encoding and (((Pos + N + 7) shr 3) > Length(Out)) then
  begin
    room := Length(Out);
    SetLength(Out, 2 * Length(Out) + 64);
    FillChar(Out[room], Length(Out) - room, 0);
  end;
end;

function TThCoder.RawRead(N: Integer): LongWord;
var i: Integer;
begin
  Need(N);
  Result := 0;
  for i := 1 to N do
  begin
    Result := Result shl 1;
    if Pos shr 3 < Len then
      Result := Result or ((Data[Pos shr 3] shr (7 - (Pos and 7))) and 1);
    Inc(Pos);
  end;
end;

procedure TThCoder.RawWrite(V: LongWord; N: Integer);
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

function TThCoder.Bits(El: TThElem; Ctx: LongInt; N: Integer): LongWord;
var v: LongInt;
begin
  if N = 0 then Exit(0);
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, El, Ctx, LongWord(1) shl N, v);
    if (v < 0) or (LongWord(v) shr N <> 0) then raise ETheora.Create('symbol out of range');
    RawWrite(LongWord(v), N);
    Result := LongWord(v);
  end
  else
  begin
    v := LongInt(RawRead(N));
    Hook.Sym(Self, El, Ctx, LongWord(1) shl N, v);
    Result := LongWord(v);
  end;
end;

{ The super block run code: 1 to 4129.
    0 1 | 10x 2-3 | 110x 4-5 | 1110xx 6-9 | 11110xxx 10-17 |
    111110xxxx 18-33 | 111111 and 12 bits 34-4129 }
function TThCoder.SbRun(El: TThElem; Ctx: LongInt): LongInt;
const
  BASE: array[0..6] of LongInt = (1, 2, 4, 6, 10, 18, 34);
  EXTRA: array[0..6] of Integer = (0, 1, 1, 2, 3, 4, 12);
var v, k: LongInt;
begin
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, El, Ctx, 4130, v);
    if (v < 1) or (v > 4129) then raise ETheora.Create('run out of range');
    k := 6;
    while v < BASE[k] do Dec(k);
    { k ones, then a 0 below 6 }
    if k < 6 then RawWrite((LongWord(1) shl (k + 1)) - 2, k + 1)
    else RawWrite(63, 6);
    RawWrite(LongWord(v - BASE[k]), EXTRA[k]);
  end
  else
  begin
    k := 0;
    while (k < 6) and (RawRead(1) = 1) do Inc(k);
    v := BASE[k] + LongInt(RawRead(EXTRA[k]));
    Hook.Sym(Self, El, Ctx, 4130, v);
  end;
  Result := v;
end;

{ The block run code: 1 to 30.
    0x 1-2 | 10x 3-4 | 110x 5-6 | 1110xx 7-10 | 11110xx 11-14 | 11111xxxx 15-30 }
function TThCoder.BlkRun(Ctx: LongInt): LongInt;
const
  BASE: array[0..5] of LongInt = (1, 3, 5, 7, 11, 15);
  EXTRA: array[0..5] of Integer = (1, 1, 1, 2, 2, 4);
var v, k: LongInt;
begin
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, teBlkRun, Ctx, 31, v);
    if (v < 1) or (v > 30) then raise ETheora.Create('run out of range');
    k := 5;
    while v < BASE[k] do Dec(k);
    if k < 5 then RawWrite((LongWord(1) shl (k + 1)) - 2, k + 1)
    else RawWrite(31, 5);
    RawWrite(LongWord(v - BASE[k]), EXTRA[k]);
  end
  else
  begin
    k := 0;
    while (k < 5) and (RawRead(1) = 1) do Inc(k);
    v := BASE[k] + LongInt(RawRead(EXTRA[k]));
    Hook.Sym(Self, teBlkRun, Ctx, 31, v);
  end;
  Result := v;
end;

{ A mode's index in the scheme's alphabet: 3 bits (scheme 7), or
  0 | 10 | 110 | ... | 1111110 | 1111111 }
function TThCoder.ModeIdx(Clc: Boolean; Ctx: LongInt): Integer;
var v: LongInt;
begin
  if Clc then Exit(Bits(teMode, Ctx, 3));
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, teMode, Ctx, 8, v);
    if (v < 0) or (v > 7) then raise ETheora.Create('mode out of range');
    if v < 7 then RawWrite((LongWord(1) shl (v + 1)) - 2, v + 1)
    else RawWrite(127, 7);
  end
  else
  begin
    v := 0;
    while (v < 7) and (RawRead(1) = 1) do Inc(v);
    Hook.Sym(Self, teMode, Ctx, 8, v);
  end;
  Result := v;
end;

{ A motion vector component. 6 bits (magnitude, then the sign: -0 can be
  written, so the bits are the symbol), or the variable length code:
    000 0 | 001 +1 | 010 -1 | 0110 +2 | 0111 -2 | 1000 +3 | 1001 -3 |
    101 mm s 4-7 | 110 mmm s 8-15 | 111 mmmm s 16-31
  whose symbol is 32 + the value. }
function TThCoder.MvComp(Clc: Boolean; Ctx: LongInt): Integer;
var v, m, s: LongInt;
begin
  if Clc then Exit(Bits(teMv, Ctx + 1000, 6));
  if Encoding then
  begin
    v := 0;
    Hook.Sym(Self, teMv, Ctx, 64, v);
    if (v < 1) or (v > 63) then raise ETheora.Create('vector out of range');
    m := Abs(v - 32); s := Ord(v < 32);
    case m of
      0: RawWrite(0, 3);
      1: RawWrite(1 + LongWord(s), 3);
      2: RawWrite(6 + LongWord(s), 4);
      3: RawWrite(8 + LongWord(s), 4);
      4..7: begin RawWrite(5, 3); RawWrite(LongWord(m - 4), 2); RawWrite(LongWord(s), 1); end;
      8..15: begin RawWrite(6, 3); RawWrite(LongWord(m - 8), 3); RawWrite(LongWord(s), 1); end;
    else begin RawWrite(7, 3); RawWrite(LongWord(m - 16), 4); RawWrite(LongWord(s), 1); end;
    end;
  end
  else
  begin
    case RawRead(3) of
      0: v := 0;
      1: v := 1;
      2: v := -1;
      3: if RawRead(1) = 0 then v := 2 else v := -2;
      4: if RawRead(1) = 0 then v := 3 else v := -3;
      5: begin m := 4 + LongInt(RawRead(2)); if RawRead(1) = 0 then v := m else v := -m; end;
      6: begin m := 8 + LongInt(RawRead(3)); if RawRead(1) = 0 then v := m else v := -m; end;
    else begin m := 16 + LongInt(RawRead(4)); if RawRead(1) = 0 then v := m else v := -m; end;
    end;
    v := v + 32;
    Hook.Sym(Self, teMv, Ctx, 64, v);
  end;
  Result := v;
end;

function TThCoder.Token(Table: Integer; Ctx: LongInt): Integer;
var v, node: LongInt;
begin
  with Setup.Huff[Table] do
    if Encoding then
    begin
      v := 0;
      Hook.Sym(Self, teToken, Ctx, TH_NTOKENS, v);
      if (v < 0) or (v >= TH_NTOKENS) or (Len[v] < 0) then
        raise ETheora.Create('token not in the codebook');
      RawWrite(Code[v], Len[v]);
    end
    else
    begin
      node := 0;
      if Lone >= 0 then v := Lone   { a code of no bits }
      else
      begin
        repeat
          node := Child[node][RawRead(1)];
          if node = 0 then raise ETheora.Create('bad codebook');
        until node < 0;
        v := -1 - node;
      end;
      Hook.Sym(Self, teToken, Ctx, TH_NTOKENS, v);
    end;
  Result := v;
end;

{ ---------------------------------------------------------------- round trip }

type
  { Stores the symbols when reading, gives them back when writing. }
  TThTape = class(TThHook)
    V: array of LongInt;
    Cnt, At: LongInt;
    procedure Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
      var X: LongInt); override;
  end;

procedure TThTape.Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
  var X: LongInt);
begin
  if not Coder.Encoding then
  begin
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 4096);
    V[Cnt] := X;
    Inc(Cnt);
  end
  else
  begin
    if At >= Cnt then raise ETheora.Create('more symbols written than read');
    X := V[At];
    Inc(At);
  end;
end;

function TheoraRoundTrip(C: TThCoder; P: PByte; Len: LongInt): Boolean;
var
  tape: TThTape;
  hook: TThHook;
  used, n: LongInt;
begin
  Result := False;
  if Len <= 0 then Exit;
  hook := C.Hook;
  tape := TThTape.Create;
  try
    try
      C.Hook := tape;
      C.InitDecode(P, Len);
      C.Frame;
      used := C.OutBytes;
      C.InitEncode(Len);
      C.Frame;
      if (C.OutBytes <> used) or (tape.At <> tape.Cnt) or not C.TailZero then Exit;
      if used < Len then n := used else n := Len;
      Result := CompareByte(C.Out[0], P^, n) = 0;
    except
      on ETheora do Result := False;
    end;
  finally
    C.Hook := hook;
    tape.Free;
  end;
end;

{ ---------------------------------------------------------------- frame }

procedure TThCoder.CodedFlags;
var
  npartial, sbi, run, pli, quadi, bi, f, nsbs: LongInt;
  flag, full, isCoded, quadCoded: Boolean;
  ncoded, prev: LongInt;
begin
  nsbs := Setup.NSbs;
  for sbi := 0 to nsbs - 1 do begin SbPartial[sbi] := False; SbFully[sbi] := False; end;
  { partially coded super blocks: runs of one flag, then the other }
  flag := Bits(teSbPartFlag, 0, 1) = 1;
  sbi := 0; npartial := 0;
  while sbi < nsbs do
  begin
    run := SbRun(teSbPartRun, Ord(flag));
    full := run >= 4129;
    repeat
      SbPartial[sbi] := flag;
      if flag then Inc(npartial);
      Inc(sbi);
      Dec(run);
    until (run <= 0) or (sbi >= nsbs);
    if full and (sbi < nsbs) then flag := Bits(teSbPartFlag, 1, 1) = 1
    else flag := not flag;
  end;
  { of the others, the fully coded ones }
  if npartial < nsbs then
  begin
    sbi := 0;
    while SbPartial[sbi] do Inc(sbi);
    flag := Bits(teSbFullFlag, 0, 1) = 1;
    repeat
      run := SbRun(teSbFullRun, Ord(flag));
      full := run >= 4129;
      while sbi < nsbs do
      begin
        if SbPartial[sbi] then begin Inc(sbi); Continue; end;
        if run <= 0 then Break;
        Dec(run);
        SbFully[sbi] := flag;
        Inc(sbi);
      end;
      if full and (sbi < nsbs) then flag := Bits(teSbFullFlag, 1, 1) = 1
      else flag := not flag;
    until sbi >= nsbs;
  end;
  { the blocks of the partially coded super blocks }
  if npartial > 0 then flag := Bits(teBlkFlag, 0, 1) = 0
  else flag := False;
  run := 0;
  ncoded := 0; prev := 0;
  for pli := 0 to 2 do
  begin
    for sbi := Setup.PlaneSb0[pli] to Setup.PlaneSb0[pli] + Setup.PlaneNSbs[pli] - 1 do
      for quadi := 0 to 3 do
        if Setup.SbQuadValid[sbi] and (1 shl quadi) <> 0 then
        begin
          quadCoded := False;
          for bi := 0 to 3 do
          begin
            f := Setup.SbMap[sbi][quadi * 4 + bi];
            if f < 0 then Continue;
            if SbFully[sbi] then isCoded := True
            else if not SbPartial[sbi] then isCoded := False
            else
            begin
              if run <= 0 then
              begin
                CurFrag := f;
                run := BlkRun(Ord(flag));
                flag := not flag;
              end;
              Dec(run);
              isCoded := flag;
            end;
            Coded[f] := isCoded;
            if isCoded then begin CodedList[ncoded] := f; Inc(ncoded); end;
            quadCoded := quadCoded or isCoded;
          end;
          if pli = 0 then MbMode[sbi * 4 + quadi] := Ord(quadCoded);
        end;
    NCodedPlane[pli] := ncoded - prev;
    prev := ncoded;
  end;
end;

procedure TThCoder.Modes;
const
  ALPHABETS: array[0..6, 0..7] of Byte = (
    (3, 4, 2, 0, 1, 5, 6, 7),
    (3, 4, 0, 2, 1, 5, 6, 7),
    (3, 2, 4, 0, 1, 5, 6, 7),
    (3, 2, 0, 4, 1, 5, 6, 7),
    (0, 3, 4, 2, 1, 5, 6, 7),
    (0, 5, 3, 4, 2, 1, 6, 7),
    (0, 1, 2, 3, 4, 5, 6, 7));
var
  scheme, mi, mbi: LongInt;
  alpha: array[0..7] of Byte;
begin
  scheme := Bits(teModeScheme, 0, 3);
  if scheme = 0 then
  begin
    for mi := 0 to 7 do alpha[mi] := TH_INTER_NOMV;
    for mi := 0 to 7 do alpha[Bits(teModeAlpha, mi, 3)] := ALPHABETS[6][mi];
  end
  else
    for mi := 0 to 7 do alpha[mi] := ALPHABETS[scheme - 1][mi];
  for mbi := 0 to Setup.NMbs - 1 do
    if MbMode[mbi] > 0 then
    begin
      CurFrag := mbi;
      MbMode[mbi] := alpha[ModeIdx(scheme = 7, scheme)];
    end;
end;

procedure TThCoder.Mvs;
var clc: Boolean; mbi, bi, f: LongInt;
begin
  clc := Bits(teMvClc, 0, 1) = 1;
  for mbi := 0 to Setup.NMbs - 1 do
  begin
    CurFrag := mbi;
    case MbMode[mbi] of
      TH_INTER_MV_FOUR:
        for bi := 0 to 3 do
        begin
          f := Setup.MbLuma[mbi][bi];
          if (f >= 0) and Coded[f] then
          begin
            MvComp(clc, 2);
            MvComp(clc, 3);
          end;
        end;
      TH_INTER_MV, TH_GOLDEN_MV:
        begin
          MvComp(clc, 0);
          MvComp(clc, 1);
        end;
    end;
  end;
end;

procedure TThCoder.BlockQis;
var
  n, i, run, nqi1: LongInt;
  flag, full: Boolean;
begin
  n := NCodedPlane[0] + NCodedPlane[1] + NCodedPlane[2];
  for i := 0 to n - 1 do Qii[CodedList[i]] := 0;
  if (n <= 0) or (NQis = 1) then Exit;
  flag := Bits(teQiiFlag, 0, 1) = 1;
  nqi1 := 0;
  i := 0;
  while i < n do
  begin
    run := SbRun(teQiiRun, Ord(flag));
    full := run >= 4129;
    repeat
      Qii[CodedList[i]] := Ord(flag);
      if flag then Inc(nqi1);
      Inc(i);
      Dec(run);
    until (run <= 0) or (i >= n);
    if full and (i < n) then flag := Bits(teQiiFlag, 1, 1) = 1
    else flag := not flag;
  end;
  if (NQis = 3) and (nqi1 > 0) then
  begin
    i := 0;
    while Qii[CodedList[i]] = 0 do Inc(i);
    flag := Bits(teQii2Flag, 0, 1) = 1;
    repeat
      run := SbRun(teQii2Run, Ord(flag));
      full := run >= 4129;
      while i < n do
      begin
        if Qii[CodedList[i]] = 0 then begin Inc(i); Continue; end;
        if run <= 0 then Break;
        Dec(run);
        Qii[CodedList[i]] := Qii[CodedList[i]] + Ord(flag);
        Inc(i);
      end;
      if full and (i < n) then flag := Bits(teQii2Flag, 1, 1) = 1
      else flag := not flag;
    until i >= n;
  end;
end;

{ The coefficient values a token sets, from position Zzi of fragment F;
  returns how many positions it covers (0 for an end of block run). }
function SetCoefs(C: TThCoder; F: LongInt; Zzi, Tok: Integer; Eb: LongWord): Integer;
var run, mag: LongInt; neg: Boolean; base: LongInt;
begin
  base := F * 64;
  run := 0; mag := 0; neg := False;
  case Tok of
    0..6: Exit(0);
    7: begin Result := Eb + 1; Exit; end;
    8: begin Result := Eb + 1; Exit; end;
    9: mag := 1;
    10: begin mag := 1; neg := True; end;
    11: mag := 2;
    12: begin mag := 2; neg := True; end;
    13..16: begin mag := Tok - 10; neg := Eb <> 0; end;
    17: begin mag := 7 + LongInt(Eb and 1); neg := Eb and 2 <> 0; end;
    18: begin mag := 9 + LongInt(Eb and 3); neg := Eb and 4 <> 0; end;
    19: begin mag := 13 + LongInt(Eb and 7); neg := Eb and 8 <> 0; end;
    20: begin mag := 21 + LongInt(Eb and 15); neg := Eb and 16 <> 0; end;
    21: begin mag := 37 + LongInt(Eb and 31); neg := Eb and 32 <> 0; end;
    22: begin mag := 69 + LongInt(Eb and 511); neg := Eb and 512 <> 0; end;
    23..27: begin run := Tok - 22; mag := 1; neg := Eb <> 0; end;
    28: begin run := 6 + LongInt(Eb and 3); mag := 1; neg := Eb and 4 <> 0; end;
    29: begin run := 10 + LongInt(Eb and 7); mag := 1; neg := Eb and 8 <> 0; end;
    30: begin run := 1; mag := 2 + LongInt(Eb and 1); neg := Eb and 2 <> 0; end;
    31: begin run := 2 + LongInt(Eb and 1); mag := 2 + LongInt((Eb shr 1) and 1); neg := Eb and 4 <> 0; end;
  end;
  if Zzi + run > 63 then raise ETheora.Create('run past the block');
  if neg then C.Coef[base + Zzi + run] := -mag else C.Coef[base + Zzi + run] := mag;
  Result := run + 1;
end;

procedure TThCoder.Tokens;
const
  GROUP_END: array[0..4] of Integer = (1, 6, 15, 28, 64);
var
  n, i, zzi, pli, f, grp, tok, table, adv, start, stop, keep: LongInt;
  eobs: LongInt;
  eb: LongWord;
  nlive: array[0..2] of LongInt;
begin
  n := NCodedPlane[0] + NCodedPlane[1] + NCodedPlane[2];
  for i := 0 to n - 1 do
  begin
    f := CodedList[i];
    Next[f] := 0;
    Live[i] := f;
    FillChar(Coef[f * 64], 64 * SizeOf(SmallInt), 0);
    FillChar(TokenAt[f * 64], 64, $FF);
  end;
  { each plane's fragments still reading, in coded order: those that ended
    (Next = 64) leave the list, the rest keep their order, so the tokens
    come in the order of a walk over every coded fragment }
  for pli := 0 to 2 do nlive[pli] := NCodedPlane[pli];
  HuffIdx[0][0] := Bits(teHuffIdx, 0, 4);
  HuffIdx[0][1] := Bits(teHuffIdx, 1, 4);
  eobs := 0;
  grp := 0;
  for zzi := 0 to 63 do
  begin
    if zzi = 1 then
    begin
      HuffIdx[1][0] := Bits(teHuffIdx, 2, 4);
      HuffIdx[1][1] := Bits(teHuffIdx, 3, 4);
    end;
    while zzi >= GROUP_END[grp] do Inc(grp);
    CurZzi := zzi;
    start := 0;
    for pli := 0 to 2 do
    begin
      CurPlane := pli;
      stop := start + nlive[pli];
      keep := start;
      table := grp * 16 + HuffIdx[Ord(zzi > 0)][Ord(pli > 0)];
      for i := start to stop - 1 do
      begin
        f := Live[i];
        if Next[f] <> zzi then
        begin
          Live[keep] := f; Inc(keep);
          Continue;
        end;
        if eobs > 0 then
        begin
          Next[f] := 64;
          if eobs <> TH_INF_EOB then Dec(eobs);
          Continue;
        end;
        CurFrag := f;
        tok := Token(table, table);
        TokenAt[f * 64 + zzi] := tok;
        eb := Bits(teExtra, tok, TH_TOKEN_EXTRA[tok]);
        if tok <= 6 then
        begin
          case tok of
            0..2: eobs := tok + 1;
            3: eobs := 4 + LongInt(eb);
            4: eobs := 8 + LongInt(eb);
            5: eobs := 16 + LongInt(eb);
          else if eb = 0 then eobs := TH_INF_EOB else eobs := LongInt(eb);
          end;
          Next[f] := 64;
          if eobs <> TH_INF_EOB then Dec(eobs);
        end
        else
        begin
          adv := SetCoefs(Self, f, zzi, tok, eb);
          if zzi + adv > 64 then raise ETheora.Create('run past the block');
          Next[f] := zzi + adv;
          if zzi + adv < 64 then begin Live[keep] := f; Inc(keep); end;
        end;
      end;
      nlive[pli] := keep - start;
      { each plane keeps its own part of Live }
      start := start + NCodedPlane[pli];
    end;
  end;
end;

procedure TThCoder.Frame;
var
  i, n, pli, sbi, quadi, bi, f, ncoded, prev: LongInt;
  more: Boolean;
begin
  if Bits(teData, 0, 1) <> 0 then raise ETheora.Create('not a frame');
  FrameType := Bits(teFrameType, 0, 1);
  Qis[0] := Bits(teQi, 0, 6);
  NQis := 1;
  more := Bits(teQiMore, 0, 1) = 1;
  if more then
  begin
    Qis[1] := Bits(teQi, 1, 6);
    NQis := 2;
    more := Bits(teQiMore, 1, 1) = 1;
    if more then begin Qis[2] := Bits(teQi, 2, 6); NQis := 3; end;
  end;
  for i := 0 to Setup.NMbs - 1 do
    if Setup.MbLuma[i][0] < 0 then MbMode[i] := -1 else MbMode[i] := TH_INTRA;
  if FrameType = 0 then
  begin
    Bits(teIntraRsv, 0, 3);
    ncoded := 0; prev := 0;
    for pli := 0 to 2 do
    begin
      for sbi := Setup.PlaneSb0[pli] to Setup.PlaneSb0[pli] + Setup.PlaneNSbs[pli] - 1 do
        for quadi := 0 to 3 do
          if Setup.SbQuadValid[sbi] and (1 shl quadi) <> 0 then
            for bi := 0 to 3 do
            begin
              f := Setup.SbMap[sbi][quadi * 4 + bi];
              if f < 0 then Continue;
              Coded[f] := True;
              CodedList[ncoded] := f; Inc(ncoded);
            end;
      NCodedPlane[pli] := ncoded - prev;
      prev := ncoded;
    end;
  end
  else
  begin
    for i := 0 to Setup.NMbs - 1 do
      if MbMode[i] >= 0 then MbMode[i] := 0;
    CodedFlags;
    Modes;
    Mvs;
  end;
  BlockQis;
  Tokens;
  { the bits to the end of the byte }
  n := (8 - (Pos and 7)) and 7;
  Bits(teTail, 0, n);
end;

end.
