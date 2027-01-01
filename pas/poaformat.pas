{ The .poa format: a whole Ogg file in one arithmetic-coded stream.

  File layout:
    "POA" 1A | format (1 byte) | flags (1 byte) | original size (8 bytes LE)
    | BLAKE3-128 of the original (16 bytes) | coded stream

  Flags: bit 0 = stored (the coded stream would not be smaller, so the
  original bytes follow as they are). Other bits are 0.

  The coded stream, in order:
    1. the logical streams: count, then for each its serial, packet count
       and whether its last packet is left open (a cut stream);
    2. every stream's packets, stream after stream. Vorbis audio packets go
       through the Vorbis model (poavbmodel). Opus audio packets keep
       their framing bytes as bytes and send each frame that comes back
       exact through the Opus model (poaopmodel): a CELT frame (poaopus),
       and from format 2 a SILK-only or hybrid one (poasilk; the bytes of
       a redundant CELT frame at its end as bytes). Format 1 kept SILK and
       hybrid packets as bytes; its streams decode as they were. From
       format 3 a Theora frame that comes back exact goes through the
       Theora model (poatheora reads it with the codebooks of its stream's
       setup header, poathmodel codes its symbols; the bytes after them as
       bytes), and so does a Speex packet (poaspeex reads its fields with
       the mode of its stream's header, poasxmodel codes them) and a FLAC
       frame (poaflac reads its fields and residuals, poaflmodel codes
       them; its CRCs are worked out, not coded). From format 4 a FLAC
       residual is coded less what the residuals before it predict
       (poaflpred). In format 5 the pictures of FLAC's metadata packets are
       taken apart as those of Vorbis and Opus comments are (poacover).
       From format 6 a Theora frame goes through a model that rebuilds the
       pictures (poath6; one it cannot say, as bytes). An Opus packet equal to an earlier one of its stream is coded as how far
       back that one is. Everything
       else is coded as bytes, with its length;
    3. the file's items in order: gaps (bytes between pages) and pages.
       A page is rebuilt from the packets: only its stream, segment count,
       flags, granule position, sequence number and CRC state are coded,
       each against a prediction.

  Lacing is never stored: a page's lacing follows from the lengths of the
  packets it carries and its segment count.

  A native FLAC file (.flac, from format 5; header flag bit 1) is one FLAC
  stream whose packets are the file's parts in order (poaflnat): its frames
  and pictures go the way those of FLAC in Ogg do, there are no pages, and
  part 3 is left out. }
unit poaformat;

{$I poa.inc}
{$ifopt R-}{$fatal poaformat: range checks ($R+) are mandatory}{$endif}
{$ifopt Q-}{$fatal poaformat: overflow checks ($Q+) are mandatory}{$endif}

interface

uses SysUtils, Classes, Math, poathread, poapipe, poaogg, poabits, poacm, poaside, poavorbis, poavbmodel, poaopus, poasilk, poaopmodel, poatheora, poathmodel, poath6, poavb6, poaop6, poaspeex, poasxmodel, poasx6, poaflac, poaflnat, poaflmodel, poaflpred, poafl6, poasysmem, pjablake3, poablake3, poacover, pjacodec, pjav7, pjamodel, ppacodec;

const
  { the format written, and the oldest one read: format 1 (0.1.0) kept
    SILK and hybrid Opus frames as bytes, format 2 models them, format 3
    models Theora and Speex packets and FLAC frames, format 4 codes a FLAC
    residual less what the residuals before it predict (poaflpred), format
    5 takes the pictures out of FLAC metadata (poacover) and holds native
    FLAC files (poaflnat), format 6 models Theora frames knowing the
    pictures (poath6) }
  POA_FORMAT = 6;
  POA_FORMAT_MIN = 1;
  POA_HEADER = 4 + 1 + 1 + 8 + 16;
  POA_MAGIC: array[0..3] of Byte = (Ord('P'), Ord('O'), Ord('A'), $1A);
  { header flags: bit 0, the original stored as it is }
  POA_FLAG_STORED = 1;
  { bit 1 (format 5), the original is a native FLAC file, not an Ogg one }
  POA_FLAG_NATIVE = 2;

type
  EPoaFormat = poaside.EPoaFormat;

  TPoaStats = record
    Native: Boolean;              { a native FLAC file: no pages }
    Streams, Pages, Gaps: SizeInt;
    VorbisEvents, VorbisRaw, OtherPackets: SizeInt;
    OpusFrames, OpusRawFrames: SizeInt;   { CELT frames through the model, and kept as bytes }
    SilkFrames, SilkRawFrames: SizeInt;   { SILK-only and hybrid frames, the same }
    OpusRepeats: SizeInt;                 { Opus packets equal to an earlier one }
    TheoraFrames, TheoraRawFrames: SizeInt;   { Theora frames through the model, and kept as bytes }
    SpeexPackets, SpeexRawPackets: SizeInt;   { Speex packets through the model, and kept as bytes }
    FlacFrames, FlacRawFrames: SizeInt;       { FLAC frames through the model, and kept as bytes }
    Covers: SizeInt;              { pictures in comment headers coded through PJA or PPA }
  end;

{ The .poa bytes for a file. Does not verify: the caller decodes and
  compares before writing anything. }
function PoaEncode(const a: TBytes; out st: TPoaStats): TBytes;
{ PoaEncode, and the check of its result beside it: a second thread
  decodes the stream as it is written, then compares what it got with a.
  verified: it came back whole, and the .poa handed out is the stream that
  was checked. False says nothing (no second thread, a stored file, a
  check that could not be made or that failed): the caller then decodes
  the .poa itself, as without this. }
function PoaEncodeVerified(const a: TBytes; out st: TPoaStats; out verified: Boolean): TBytes;

{ The original file. Raises EPoaFormat on a damaged or foreign input;
  checks the size and the BLAKE3 stored in the header. }
function PoaDecode(const c: TBytes): TBytes;

{ Decodes the .poa c and compares what comes, as it comes, with the file a:
  what PoaDecode and a comparison would say, without a second copy of the
  file. Raises EPoaFormat when it is not a. }
procedure PoaCheck(const c, a: TBytes);

function PoaIsPoa(const c: TBytes): Boolean;

{ What the stream decodes to, without checking the size or the BLAKE3 the
  header declares (the caller does: x --keep-corrupt keeps what does not
  match). Raises EPoaFormat on a header it does not know, a damaged stream,
  or an output that would pass cap bytes. Stored: the payload as it is. }
function PoaDecodeData(const c: TBytes; cap: QWord): TBytes;

{ A setup header of POA's dictionary by its CRC32 (zlib's, over the whole
  packet): the key FMOD's FSB5 files give for each sound. }
function PoaDictSetup(crc: LongWord; out setup: TBytes): Boolean;
{ the whole dictionary (poasetups) }
function PoaDictBytes: TBytes;

{ The zpaq-std plugin's codec, poa1: the stream its ZPAQL decoder reads
  (pas/plugin/zpaql/). PoaPluginTakes: 1 if the file is Ogg with a Vorbis
  stream that poa1 takes (every stream Vorbis or kept as bytes), 2 if it
  is Ogg poa1 does not
  take, 0 if it is not Ogg. PoaPluginEncode: the stream (the coder's
  bytes, nothing around them), or False if the file needs numbers of more
  than 32 bits; rawAudio codes the audio packets as bytes (tests).
  PoaPluginDecode: the file back from the stream and its size. }
function PoaPluginTakes(const a: TBytes): Integer;
type
  TPoaStream = record
    Codec: TOggCodec;
    NPk: SizeInt;
    Pk: array of TBytes;
  end;
  TStreams = array of TPoaStream;
{ The logical streams of an Ogg file as the coder splits them. }
function PoaSplit(const a: TBytes): TStreams;
function PoaPluginEncode(const a: TBytes; out body: TBytes; rawAudio: Boolean = False): Boolean;
function PoaPluginDecode(const body: TBytes; size: QWord): TBytes;

implementation

{$I poadict.inc}

const
  MAGIC: array[0..3] of Byte = (Ord('P'), Ord('O'), Ord('A'), $1A);
  FLAG_STORED = POA_FLAG_STORED;
  FLAG_NATIVE = POA_FLAG_NATIVE;

type
  TPacket = TBytes;

  { where a packet is (TPackets) }
  TPacketAt = record
    Pos: SizeInt;
    Len: LongWord;
    Page: LongInt;              { in the file: the page it starts in; -1, no pages }
  end;

  { reading one, from its start on }
  TPacketRead = record
    Pos, Left: SizeInt;         { bytes that follow each other from Pos on }
    Page: LongInt;
  end;

  { The packets' bytes. Encoding, or checking against the file: where they
    are in it, no copy. Decoding: one after the other in blocks from the
    system, each given back once the pages have taken all of it. }
  TPackets = class
  private
    A: TBytes;
    Pages: array of TOggMark;
    Next: array of LongInt;     { of each page, the next one of its stream; -1 none }
    Blocks: array of PByte;
    Unread: array of LongInt;
    Used: SizeInt;
  public
    Giving: Boolean;            { what is read is not needed again }
    destructor Destroy; override;
    procedure Start(const p: TPacketAt; out r: TPacketRead);
    procedure Read(var r: TPacketRead; dst: PByte; n: SizeInt);
    function Get(const p: TPacketAt): TPacket;
    function Same(const p: TPacketAt; const pk: TPacket): Boolean;
    procedure Add(const pk: TPacket; out p: TPacketAt);
  end;

  TStreamInfo = record
    Serial: LongWord;
    Codec: TOggCodec;
    Pk: array of TPacketAt;
    NPk: SizeInt;
    Open: Boolean;
    Dur: array of Word;         { Vorbis: samples each packet adds, 0 if unknown }
  end;
  TStreamArray = array of TStreamInfo;

  { Per-stream state shared by encoder and decoder. }
  TCodecState = record
    Vs: TVorbisSetup;
    PrevBlock: Integer;         { block size of the previous audio packet, 0 = none }
    Seen: array of SizeInt;     { Opus: the last packet with each content hash, -1 none }
    Th: TThSetup;               { Theora: the headers read (nil until the ident) }
    ThReady: Boolean;           { Theora: the setup read too }
    ThId, ThSu: TBytes;         { Theora, format 6: the two headers }
    VbId, VbSu: TBytes;         { Vorbis, format 6: the same }
    Sx: TSxSetup;               { Speex: what its header says }
    SxReady: Boolean;           { Speex: the header read }
    Fl: TFlInfo;                { FLAC: what its STREAMINFO says }
    FlReady: Boolean;           { FLAC: the STREAMINFO read }
    FlPred: TFlPred;            { FLAC, format 4: the residuals' prediction }
  end;

  { Encode may code a file with FLAC with two formats' models, and its covers'
    images are the same in both: what PJA or PPA made of each, by its hash,
    for the next time. And of a native FLAC file, what its first HEAD_BYTES
    alone come to in format 6, or a little more; 0: not known }
  TCoverMemo = class
    HeadMost: SizeInt;
    Items: array of record
      Hash: THash16;
      Size: SizeInt;
      Mode: SizeInt;              { CodeCovers' IMG_ }
      Stream: TBytes;
    end;
  end;

  TCoder = class
    Ac: TArith;
    Side: TSideModels;
    Vm: TVbModel;
    VmSrc: TVbModelSource;
    V6: TVb6;                   { format 6's Vorbis: the model, and the setup of stream V6k }
    V6k: Integer;
    Om: TOpHook;                 { TOp6Model from format 6 on, or TOpModel }
    Oc, OcCheck: TOpCoder;
    Tm: TThModel;
    Tc: TThCoder;               { the Theora reader, of one stream at a time }
    T6: TTh6;                   { format 6's Theora, of one stream at a time: T6k }
    T6k: Integer;
    SpxM: TSxModel;
    Sx6: TSx6;                  { format 6's, reader and all }
    SpxC: TSxCoder;             { the Speex reader, set to each stream's header }
    FlM: TFlModel;
    Fl6: TFl6;                  { FLAC, format 6: the frames' model... }
    Fl6Was: TFl6;               { ...the one before, of other channels or depth... }
    Fl6Stream: Integer;         { ...and the stream it is at }
    FlC: TFlCoder;              { the FLAC reader, set to each stream's STREAMINFO }
    FlStream: Integer;          { the stream FlC predicts frame numbers for }
    Streams: TStreamArray;
    Packets: TPackets;
    Shared: Boolean;              { they are not the coder's to free }
    Memo: TCoverMemo;             { Encode's, or nil }
    { checking: the file, and its streams as Split has them. What is decoded is
      compared with them and not kept }
    Check: Boolean;
    Orig: TBytes;
    OrigStreams: TStreamArray;
    States: array of TCodecState;
    Stats: TPoaStats;
    TabBits: Integer;
    { decoding: the most bytes the output may reach, and the packet bytes
      still allowed (the packets are inside the output: a damaged stream
      that declares more is refused before it is decoded) }
    OutCap, Budget: QWord;
    { the format of the stream (decoding: the header's) }
    Format: Integer;
    { encoding: the oldest format that holds the stream. A SILK or hybrid
      packet went to CodeOpus (format 2), a Theora frame's or Speex
      packet's or FLAC frame's flag was coded (format 3; a Theora one's,
      format 6), a FLAC stream was there (format 5: its model, its
      covers); without them the stream is
      format 1's, byte for byte, and is written as format 1 (a release
      that reads only 1 opens it) }
    NeedFormat: Integer;
    Native: Boolean;              { a native FLAC file }
    { the zpaq-std plugin's stream (poa1): no setup dictionary, no covers,
      what its ZPAQL decoder reads; RawAudio (tests only) codes every
      Vorbis packet as bytes }
    Plugin, RawAudio: Boolean;
    Pipe: TCodedPipe;             { nil, or where the other side of the stream is (poapipe) }
    constructor Create(size: QWord; aPlugin: Boolean = False);
    destructor Destroy; override;
    procedure CodeStreams;
    procedure DropModels(size: QWord = 0);
    procedure Step;
    procedure CodePacket(k: Integer; var pk: TPacket; idx: SizeInt);
    procedure CodePacketBody(k: Integer; var pk: TPacket; idx: SizeInt);
    procedure NoteVorbisPacket(k: Integer; const pk: TPacket; idx: SizeInt);
    procedure CodeCovers(const pk: TPacket; var c: TCovers; flac: Boolean);
    procedure CodeOpus(var pk: TPacket);
    procedure CodeSome(var pk: TPacket; off, n, salt: SizeInt);
    procedure CodeTheora(k: Integer; var pk: TPacket);
    procedure CodeTheora6(k: Integer; var pk: TPacket);
    function Theora6(k: Integer): TTh6;
    procedure CodeVorbis6(k: Integer; var pk: TPacket);
    function Vorbis6(k: Integer): TVb6;
    function TheoraCoder(k: Integer): TThCoder;
    procedure NoteTheoraPacket(k: Integer; const pk: TPacket; idx: SizeInt);
    procedure CodeSpeex(k: Integer; var pk: TPacket);
    function Speex6(k: Integer): TSx6;
    function SpeexCoder(k: Integer): TSxCoder;
    procedure CodeFlac(k: Integer; var pk: TPacket);
    procedure CodeFlac6(k: Integer; var pk: TPacket; used: SizeInt);
    procedure FlacInStep(k: Integer; New: Boolean);
    procedure FlacModel6(k: Integer);
    function Num(v: QWord; ctx: Integer; hi: QWord): QWord;
    function FlacCoder(k: Integer): TFlCoder;
  end;

{ ---- the packets ---- }

const
  BLOCK_BITS = 18;
  BLOCK = 1 shl BLOCK_BITS;

destructor TPackets.Destroy;
var i: SizeInt;
begin
  for i := 0 to High(Blocks) do SysRelease(Blocks[i], BLOCK);
  inherited Destroy;
end;

procedure TPackets.Start(const p: TPacketAt; out r: TPacketRead);
begin
  r.Pos := p.Pos;
  r.Page := p.Page;
  r.Left := p.Len;
  if (r.Page < 0) or (r.Left = 0) then Exit;
  r.Left := Pages[r.Page].Pos + Pages[r.Page].Size - r.Pos;
end;

{ the next n bytes, no more than the packet has; dst nil: past them }
procedure TPackets.Read(var r: TPacketRead; dst: PByte; n: SizeInt);
var m, b: SizeInt; src: PByte;
begin
  while n > 0 do
  begin
    if A = nil then
    begin
      b := r.Pos shr BLOCK_BITS;
      m := BLOCK - (r.Pos and (BLOCK - 1));
      src := Blocks[b] + (r.Pos and (BLOCK - 1));
    end
    else
    begin
      while r.Left = 0 do
      begin
        r.Page := Next[r.Page];
        { past its header and its lacing }
        r.Pos := Pages[r.Page].Pos + OGG_HDR + A[Pages[r.Page].Pos + OGG_HDR - 1];
        r.Left := Pages[r.Page].Pos + Pages[r.Page].Size - r.Pos;
      end;
      m := r.Left;
      src := @A[r.Pos];
    end;
    if m > n then m := n;
    if dst <> nil then
    begin
      Move(src^, dst^, m);
      Inc(dst, m);
    end;
    if A <> nil then Dec(r.Left, m)
    else if Giving then
    begin
      Dec(Unread[b], m);
      if Unread[b] = 0 then
      begin
        SysRelease(Blocks[b], BLOCK);
        Blocks[b] := nil;
      end;
    end;
    Inc(r.Pos, m);
    Dec(n, m);
  end;
end;

function TPackets.Get(const p: TPacketAt): TPacket;
var r: TPacketRead;
begin
  Result := nil;
  SetLength(Result, p.Len);
  if p.Len = 0 then Exit;
  Start(p, r);
  Read(r, @Result[0], p.Len);
end;

function TPackets.Same(const p: TPacketAt; const pk: TPacket): Boolean;
var r: TPacketRead; b: TPacket;
begin
  if p.Len <> Length(pk) then Exit(False);
  if p.Len = 0 then Exit(True);
  { most are in one piece }
  if A <> nil then
  begin
    Start(p, r);
    if r.Left >= p.Len then Exit(CompareByte(A[p.Pos], pk[0], p.Len) = 0);
  end;
  b := Get(p);
  Result := CompareByte(b[0], pk[0], p.Len) = 0;
end;

procedure TPackets.Add(const pk: TPacket; out p: TPacketAt);
var i, m, b: SizeInt;
begin
  p.Pos := Used;
  p.Len := Length(pk);
  p.Page := -1;
  i := 0;
  while i < Length(pk) do
  begin
    b := Used shr BLOCK_BITS;
    if b > High(Blocks) then
    begin
      if b >= Length(Unread) then SetLength(Unread, 2 * b + 8);
      SetLength(Blocks, b + 1);
      Blocks[b] := SysZeros(BLOCK);
    end;
    m := BLOCK - (Used and (BLOCK - 1));
    if m > Length(pk) - i then m := Length(pk) - i;
    Move(pk[i], Blocks[b][Used and (BLOCK - 1)], m);
    Inc(Unread[b], m);
    Inc(Used, m);
    Inc(i, m);
  end;
end;

{ ---- the coder ---- }

{ A number through the side models; decoding, one past hi (what the
  variable it goes to holds) is a damaged stream, not a range error. }
function TCoder.Num(v: QWord; ctx: Integer; hi: QWord): QWord;
begin
  Result := Side.CodeNum(Ac, v, ctx);
  if Result > hi then raise EPoaFormat.Create('damaged stream (a number out of range)');
end;

constructor TCoder.Create(size: QWord; aPlugin: Boolean);
begin
  inherited Create;
  TabBits := TableBits(size);
  Format := POA_FORMAT;
  NeedFormat := 1;
  Plugin := aPlugin;
  Side := TSideModels.Create(TabBits);
  if not Plugin then Side.SetDict(@VORBIS_DICT[0], Length(VORBIS_DICT));
  Vm := nil;
  VmSrc := nil;
  OutCap := High(QWord);
  Budget := High(QWord);
end;

{ what only the packets need: before the pages, which take the output's
  memory; size: the file's }
procedure TCoder.DropModels(size: QWord);
var k: SizeInt;
begin
  FreeAndNil(Tc);
  FreeAndNil(T6);
  FreeAndNil(V6);
  FreeAndNil(SpxC);
  FreeAndNil(SpxM);
  FreeAndNil(Sx6);
  FreeAndNil(FlC);
  FreeAndNil(FlM);
  FreeAndNil(Fl6);
  FreeAndNil(Fl6Was);
  for k := 0 to High(States) do
  begin
    States[k].Th.Free;
    States[k].FlPred.Free;
  end;
  States := nil;
  FreeAndNil(Tm);
  FreeAndNil(Vm);
  FreeAndNil(VmSrc);
  FreeAndNil(Om);
  FreeAndNil(Oc);
  FreeAndNil(OcCheck);
  { Vorbis's is kept for the next file, which only short ones are quicker for }
  if size >= 1 shl 22 then Vb6Trim(0);
end;

destructor TCoder.Destroy;
begin
  DropModels;
  Side.Free;
  if not Shared then Packets.Free;
  inherited Destroy;
end;

{ Header packets update the setup; audio packets give their duration. }
procedure TCoder.NoteVorbisPacket(k: Integer; const pk: TPacket; idx: SizeInt);
var
  br: TBitReader;
  mode, bs: Integer;
begin
  with States[k] do
  begin
    Streams[k].Dur[idx] := 0;
    if Length(pk) = 0 then Exit;
    if (pk[0] and 1) = 1 then
    begin
      { a header in the middle of a stream (damage): the model lets go of
        the floors of the setup it frees }
      if (Vm <> nil) and Vm.UsesSetup(Vs) and (pk[0] in [1, 5]) then Vm.EndPacket;
      case pk[0] of
        1: begin
             Vs := Default(TVorbisSetup);
             VorbisReadIdent(pk, 0, Length(pk), Vs);
             PrevBlock := 0;
             VbId := pk;
           end;
        5: begin
             VorbisReadSetup(pk, 0, Length(pk), Vs);
             VbSu := pk;
           end;
      end;
      { format 6 reads them itself, when an audio packet comes }
      V6k := -1;
      Exit;
    end;
    if not Vs.HaveSetup then Exit;
    br.Init(pk, 0, Length(pk));
    br.Read(1);
    mode := br.Read(Vs.ModeBits);
    if br.Eop or (mode >= Length(Vs.Modes)) then Exit;
    if Vs.Modes[mode].BlockFlag <> 0 then bs := Vs.Block1 else bs := Vs.Block0;
    if PrevBlock > 0 then
      Streams[k].Dur[idx] := PrevBlock div 4 + bs div 4;
    PrevBlock := bs;
  end;
end;

{ a cover's codec did not give it back. PJA and PPA say only that, also
  when there was no memory for it: `seen` is Refusals from before }
procedure CoverFails(seen: LongInt; const what: string);
begin
  if Refusals <> seen then OutOfMemoryError;
  raise EPoaFormat.Create('damaged stream (cover ' + what + ')');
end;

{ after a cover's codec: it lacked memory (`seen` is ShortOf from before), and
  gave up or went another, longer way. That is an error as anywhere else:
  the .poa does not depend on the memory free when it is made }
procedure CoverHadMemory(seen: LongInt);
begin
  if ShortOf <> seen then OutOfMemoryError;
end;

{ The pictures of a comment header: how many; for each, where its base64
  starts (after the end of the one before), the PICTURE block's fields as
  bytes, and its image: a JPEG through PJA (version 7's model, verified),
  or anything else as bytes. In FLAC metadata, also whether the block is in
  base64 or as it is. Decoding fills c (Raw, Pos, Len, Block). }
procedure TCoder.CodeCovers(const pk: TPacket; var c: TCovers; flac: Boolean);
const
  IMG_BYTES = 0;
  IMG_PJA = 1;
  IMG_PPA = 2;
  { the newest PPA stream a cover may be: what the PPA in POA 0.7.0 to 0.8.1
    reads (0.7.3). A newer PPA writes 7 and up, which those releases could
    not open: format 6 is theirs too }
  PPA_COVER_VERSION = 6;
var
  i, m, mode, prevEnd, gap, hl, il: SizeInt;
  hdr, img, st, back: TBytes;
  r: TCodecResult;
  why: string;
  pst: TCodecStats;
  seen: LongInt;

  { the codecs' answer for this image, if this file was coded before with
    other models (Encode) }
  function Known(const image: TBytes; var way: SizeInt; var coded: TBytes): Boolean;
  var
    h: THash16;
    k: SizeInt;
  begin
    Result := False;
    if (Memo = nil) or (Length(Memo.Items) = 0) then Exit;
    h := Blake3_128(image);
    for k := 0 to High(Memo.Items) do
      if (Memo.Items[k].Size = Length(image)) and CompareMem(@Memo.Items[k].Hash, @h, SizeOf(h)) then
      begin
        way := Memo.Items[k].Mode;
        coded := Memo.Items[k].Stream;
        Exit(True);
      end;
  end;

  procedure Keep(const image: TBytes; way: SizeInt; const coded: TBytes);
  var
    k: SizeInt;
  begin
    if (Memo = nil) or not flac then Exit;
    k := Length(Memo.Items);
    SetLength(Memo.Items, k + 1);
    Memo.Items[k].Hash := Blake3_128(image);
    Memo.Items[k].Size := Length(image);
    Memo.Items[k].Mode := way;
    if way <> IMG_BYTES then Memo.Items[k].Stream := coded;
  end;

begin
  if Ac.Encoding then
    if flac then c := CoverFindFlac(pk) else c := CoverFind(pk);
  m := Num(Length(c), 60, QWord(High(m)));
  if not Ac.Encoding then
  begin
    if QWord(m) > Budget div 4 then raise EPoaFormat.Create('damaged stream (covers)');
    SetLength(c, m);
  end;
  prevEnd := 0;
  for i := 0 to m - 1 do
  begin
    { decoding, c[i].Pos is not known yet: less prevEnd it would be negative }
    gap := 0;
    if Ac.Encoding then gap := c[i].Pos - prevEnd;
    c[i].Pos := prevEnd + SizeInt(Num(gap, 61, QWord(High(SizeInt) - prevEnd)));
    if flac then c[i].Raw := Side.CodeFlag(Ac, Ord(c[i].Raw), 213) <> 0;
    { the block's fields }
    hdr := nil;
    if Ac.Encoding then hdr := Copy(c[i].Block, 0, c[i].DataPos);
    hl := Num(Length(hdr), 62, QWord(High(hl)));
    if not Ac.Encoding and (QWord(hl) > Budget) then raise EPoaFormat.Create('damaged stream (cover)');
    Side.CodeBytes(Ac, hdr, hl, 1200);
    { the image }
    img := nil;
    st := nil;
    mode := IMG_BYTES;
    if Ac.Encoding then
    begin
      seen := ShortOf;
      img := Copy(c[i].Block, c[i].DataPos, Length(c[i].Block) - c[i].DataPos);
      if (Length(img) > 4) and (img[0] = $FF) and (img[1] = $D8) then
      begin
        if not Known(img, mode, st) then
        begin
          r := pjacodec.Compress(img, st, True, 1, False, True, True);
          { a JPEG that PJA takes as bytes (asBytes) stays bytes here: it seldom shrinks }
          if r.Ok and not r.asBytes and (Length(st) < Length(img)) then mode := IMG_PJA;
          CoverHadMemory(seen);
          Keep(img, mode, st);
        end;
      end
      else if (Length(img) > 8) and (img[0] = $89) and (img[1] = Ord('P')) and (img[2] = Ord('N')) and
              (img[3] = Ord('G')) then
      begin
        { a PNG through PPA (verified); one PPA does not take or shrink stays bytes }
        if not Known(img, mode, st) then
        begin
          if ppacodec.Compress(img, st, why, pst, True, 1, -1, PPA_COVER_VERSION) and (Length(st) < Length(img)) then
            mode := IMG_PPA;
          CoverHadMemory(seen);
          Keep(img, mode, st);
        end;
      end;
    end;
    { the image's way: JPEG through PJA, PNG through PPA, or bytes }
    mode := Num(mode, 64, QWord(High(mode)));
    if mode > IMG_PPA then raise EPoaFormat.Create('damaged stream (cover kind)');
    if mode = IMG_PJA then
    begin
      il := Num(Length(st), 63, QWord(High(il)));
      if not Ac.Encoding and (QWord(il) > Budget) then raise EPoaFormat.Create('damaged stream (cover)');
      Side.CodeBytes(Ac, st, il, 1201);
      if not Ac.Encoding then
      begin
        seen := Refusals;
        r := pjacodec.Decompress(st, img, 1 shl 28, 1, 0);
        if not r.Ok then CoverFails(seen, 'JPEG');
      end;
      Inc(Stats.Covers);
    end
    else if mode = IMG_PPA then
    begin
      il := Num(Length(st), 66, QWord(High(il)));
      if not Ac.Encoding and (QWord(il) > Budget) then raise EPoaFormat.Create('damaged stream (cover)');
      Side.CodeBytes(Ac, st, il, 1203);
      if not Ac.Encoding then
      begin
        seen := Refusals;
        if not ppacodec.Decompress(st, Int64(Budget), img, why, 1) then CoverFails(seen, 'PNG');
      end;
      Inc(Stats.Covers);
    end
    else
    begin
      il := Num(Length(img), 65, QWord(High(il)));
      if not Ac.Encoding and (QWord(il) > Budget) then raise EPoaFormat.Create('damaged stream (cover)');
      Side.CodeBytes(Ac, img, il, 1202);
    end;
    if not Ac.Encoding then
    begin
      if QWord(Length(hdr) + Length(img)) > Budget then raise EPoaFormat.Create('damaged stream (cover)');
      Dec(Budget, Length(hdr) + Length(img));
      back := nil;
      SetLength(back, Length(hdr) + Length(img));
      if Length(hdr) > 0 then Move(hdr[0], back[0], Length(hdr));
      if Length(img) > 0 then Move(img[0], back[Length(hdr)], Length(img));
      c[i].Block := back;
      c[i].DataPos := Length(hdr);
      if c[i].Raw then c[i].Len := Length(back) else c[i].Len := ((Length(back) + 2) div 3) * 4;
    end;
    prevEnd := c[i].Pos + c[i].Len;
  end;
end;

function EventBits(const s: TVorbisSetup; const p: TVbPacket): SizeInt;
var
  i: SizeInt;
begin
  Result := 1;
  for i := 0 to p.Count - 1 do
    with p.Events[i] do
      if IsCode then Inc(Result, s.Books[Book].Lengths[Val]) else Inc(Result, Book);
end;

const
  KIND_RAW = 0;
  KIND_VORBIS = 1;
  KIND_OPUS = 2;
  KIND_THEORA = 3;
  KIND_SPEEX = 4;
  SPEEX_MAX_PACKET = 1 shl 20;
  KIND_FLAC = 5;
  FLAC_MAX_PACKET = 1 shl 24;
  OPUS_MAX_PACKET = 1 shl 20;
  THEORA_MAX_PACKET = 1 shl 26;

{ pk[off..off+n-1] as bytes (decoding: pk is already its full length). }
procedure TCoder.CodeSome(var pk: TPacket; off, n, salt: SizeInt);
var
  d: TBytes;
begin
  if n <= 0 then Exit;
  d := nil;
  SetLength(d, n);
  if Ac.Encoding then Move(pk[off], d[0], n);
  Side.CodeBytes(Ac, d, n, salt);
  if not Ac.Encoding then Move(d[0], pk[off], n);
end;

{ An Opus audio packet: length, the framing bytes, then each frame (through
  the model when it comes back exact, else as bytes), then the padding. }
procedure TCoder.CodeOpus(var pk: TPacket);
var
  n, head, f, ok: SizeInt;
  fr: TOpFrames;
  silk: Boolean;
  red: Integer;
begin
  fr := Default(TOpFrames);
  red := 0;
  n := Num(Length(pk), 201, QWord(High(n)));
  if not Ac.Encoding then
  begin
    if (n < 1) or (n > OPUS_MAX_PACKET) or (QWord(n) > Budget) then
      raise EPoaFormat.Create('damaged stream (Opus length)');
    Dec(Budget, n);
    pk := nil;
    SetLength(pk, n);
    FillChar(pk[0], n, 0);
  end
  else if not OpusFrames(pk, n, fr) then
    raise EPoaFormat.Create('Opus framing');
  head := Num(fr.HeadLen, 202, QWord(High(head)));
  if not Ac.Encoding and ((head < 1) or (head > n)) then
    raise EPoaFormat.Create('damaged stream (Opus framing)');
  CodeSome(pk, 0, head, 1100);
  if not Ac.Encoding then
    if not OpusFrames(pk, n, fr) or (fr.HeadLen <> head) or
       not (OpusIsCelt(fr.Toc) or (Format >= 2)) then
      raise EPoaFormat.Create('damaged stream (Opus framing)');
  silk := OpusIsSilk(fr.Toc);
  if Om = nil then
  begin
    if Oc = nil then Oc := TOpCoder.Create;
    if Ac.Encoding and (OcCheck = nil) then OcCheck := TOpCoder.Create;
    if Format >= 6 then
    begin
      Om := TOp6Model.Create;
      TOp6Model(Om).Ac := @Ac;
      Oc.Ox := TOp6Model(Om).M;
    end
    else
    begin
      Om := TOpModel.Create(Min(TabBits, 20));
      TOpModel(Om).Ac := @Ac;
    end;
  end;
  for f := 0 to fr.Count - 1 do
  begin
    if fr.Lens[f] <= 1 then
    begin
      CodeSome(pk, fr.Offs[f], fr.Lens[f], 1101);
      Continue;
    end;
    if not Ac.Encoding then ok := 0
    else if silk then ok := Ord(SilkRoundTrip(pk[fr.Offs[f]], fr.Lens[f], fr.Toc, OcCheck))
    else ok := Ord(CeltRoundTrip(pk[fr.Offs[f]], fr.Lens[f], fr.Toc, OcCheck));
    ok := Side.CodeFlag(Ac, ok, 203 + Ord(silk));
    if ok = 0 then
    begin
      CodeSome(pk, fr.Offs[f], fr.Lens[f], 1102);
      if silk then Inc(Stats.SilkRawFrames) else Inc(Stats.OpusRawFrames);
      Continue;
    end;
    if Format >= 6 then NeedFormat := 6;
    Oc.Hook := Om;
    if Ac.Encoding then Oc.Known := @OcCheck.Tape[0];
    if silk then
    begin
      try
        if Ac.Encoding then Oc.InitDecode(pk[fr.Offs[f]], fr.Lens[f])
        else Oc.InitEncode(SilkEncodeRoom(fr.Toc, fr.Lens[f]));
        Om.StartFrame(Oc);
        SilkFrame(Oc, fr.Toc, fr.Lens[f], red);
        if not Ac.Encoding then
        begin
          Oc.Done;
          if Oc.Err then raise EOpus.Create('frame does not fit');
          Move(Oc.Buf[0], pk[fr.Offs[f]], fr.Lens[f] - red);
        end;
      except
        on e: EOpus do raise EPoaFormat.Create('damaged stream (Opus frame: ' + e.Message + ')');
      end;
      { the redundant CELT frame after the range coder's bytes }
      CodeSome(pk, fr.Offs[f] + fr.Lens[f] - red, red, 1104);
      Inc(Stats.SilkFrames);
      Continue;
    end;
    try
      if Ac.Encoding then Oc.InitDecode(pk[fr.Offs[f]], fr.Lens[f])
      else Oc.InitEncode(fr.Lens[f]);
      CeltSetup(Oc, fr.Toc);
      Om.StartFrame(Oc);
      CeltFrame(Oc);
      if not Ac.Encoding then
      begin
        Oc.Done;
        if Oc.Err then raise EOpus.Create('frame does not fit');
        Move(Oc.Buf[0], pk[fr.Offs[f]], fr.Lens[f]);
      end;
    except
      on e: EOpus do raise EPoaFormat.Create('damaged stream (Opus frame: ' + e.Message + ')');
    end;
    Inc(Stats.OpusFrames);
  end;
  CodeSome(pk, n - fr.PadLen, fr.PadLen, 1103);
end;

{ Theora's ident and setup headers (coded as bytes) give the frames'
  geometry and codebooks; from both, the frames can go through the model. }
procedure TCoder.NoteTheoraPacket(k: Integer; const pk: TPacket; idx: SizeInt);
begin
  if (idx > 2) or (Length(pk) = 0) then Exit;
  if Format >= 6 then
  begin
    { poath6 reads them itself, when the first frame comes. The older reader
      has them too: it takes some damaged setups that poath6 refuses }
    if (idx = 0) and (TheoraHeaderType(@pk[0], Length(pk)) = $80) then States[k].ThId := pk
    else if (idx = 2) and (TheoraHeaderType(@pk[0], Length(pk)) = $82) then States[k].ThSu := pk;
  end;
  with States[k] do
    if idx = 0 then
    begin
      if TheoraHeaderType(@pk[0], Length(pk)) <> $80 then Exit;
      Th := TThSetup.Create;
      if not Th.ReadIdent(pk[0], Length(pk)) then FreeAndNil(Th);
    end
    else if (idx = 2) and (Th <> nil) then
    begin
      if TheoraHeaderType(@pk[0], Length(pk)) <> $82 then Exit;
      ThReady := Th.ReadSetup(pk[0], Length(pk));
    end;
end;

{ The reader for stream k's frames. One at a time: another stream's is
  freed with its geometry, so a file with many streams holds one. }
function TCoder.TheoraCoder(k: Integer): TThCoder;
begin
  if (Tc = nil) or (Tc.Setup <> States[k].Th) then
  begin
    if Tc <> nil then
    begin
      Tc.Setup.FreeGeometry;
      FreeAndNil(Tc);
    end;
    Tc := TThCoder.Create(States[k].Th);
  end;
  Result := Tc;
end;

{ A Theora frame that comes back exact: its length, its symbols through the
  model, then the bytes after them. }
procedure TCoder.CodeTheora(k: Integer; var pk: TPacket);
var
  n, used: SizeInt;
  c: TThCoder;
begin
  n := Num(Length(pk), 207, QWord(High(n)));
  if not Ac.Encoding then
  begin
    if (n < 1) or (n > THEORA_MAX_PACKET) or (QWord(n) > Budget) then
      raise EPoaFormat.Create('damaged stream (Theora length)');
    Dec(Budget, n);
    pk := nil;
    SetLength(pk, n);
    FillChar(pk[0], n, 0);
  end;
  if Tm = nil then
  begin
    if TabBits < 20 then Tm := TThModel.Create(TabBits) else Tm := TThModel.Create(20);
    Tm.Ac := @Ac;
  end;
  c := TheoraCoder(k);
  c.Hook := Tm;
  try
    if Ac.Encoding then c.InitDecode(@pk[0], n) else c.InitEncode(n);
    Tm.StartFrame(c);
    c.Frame;
    Tm.EndFrame(c);
    if not Ac.Encoding then
    begin
      if not c.TailZero then raise ETheora.Create('bits past the end');
      used := c.OutBytes;
      if used > n then used := n;
      Move(c.Out[0], pk[0], used);
    end;
  except
    on e: ETheora do raise EPoaFormat.Create('damaged stream (Theora frame: ' + e.Message + ')');
  end;
  used := c.OutBytes;
  if used < n then CodeSome(pk, used, n - used, 1110);
  Inc(Stats.TheoraFrames);
end;

{ Format 6's reader, model and pictures for stream k's frames. The streams
  are coded one after another: another one's are freed. }
function TCoder.Theora6(k: Integer): TTh6;
begin
  if (T6 = nil) or (T6k <> k) then
  begin
    FreeAndNil(T6);
    { a table line is 32 bytes: 2^16 lines from 256 KB of file on }
    T6 := TTh6.Create(States[k].ThId, States[k].ThSu, TabBits - 4);
    T6k := k;
  end;
  Result := T6;
end;

{ Format 6: a Theora frame that Check took. Its length, its symbols through
  the model, then the bytes after them. }
procedure TCoder.CodeTheora6(k: Integer; var pk: TPacket);
var
  n, used, i: SizeInt;
begin
  n := Num(Length(pk), 207, QWord(High(n)));
  if Ac.Encoding then used := Theora6(k).Encode(Ac)
  else
  begin
    if (n < 1) or (n > THEORA_MAX_PACKET) or (QWord(n) > Budget) then
      raise EPoaFormat.Create('damaged stream (Theora length)');
    Dec(Budget, n);
    used := Theora6(k).Decode(Ac, n);
    if used < 0 then raise EPoaFormat.Create('damaged stream (Theora frame)');
    for i := n to used - 1 do
      if T6.Out[i] <> 0 then raise EPoaFormat.Create('damaged stream (Theora frame: bits past the end)');
    pk := nil;
    SetLength(pk, n);
    FillChar(pk[0], n, 0);
    if used < n then Move(T6.Out[0], pk[0], used) else Move(T6.Out[0], pk[0], n);
  end;
  if used < n then CodeSome(pk, used, n - used, 1110);
  Inc(Stats.TheoraFrames);
end;

{ Format 6's Vorbis model, with stream k's headers read. }
function TCoder.Vorbis6(k: Integer): TVb6;
begin
  if (V6 = nil) or (V6k <> k) then
  begin
    if V6 = nil then V6 := TVb6.Create;
    V6.SetHeaders(States[k].VbId, States[k].VbSu);
    V6k := k;
  end;
  Result := V6;
end;

{ Format 6: a Vorbis packet that Check took, whole. }
procedure TCoder.CodeVorbis6(k: Integer; var pk: TPacket);
var
  n: LongInt;
  p: PByte;
begin
  if Ac.Encoding then V6.Encode(Ac, pk)
  else
  begin
    n := V6.Decode(Ac, p);
    if QWord(n) > Budget then raise EPoaFormat.Create('damaged stream (Vorbis length)');
    Dec(Budget, n);
    pk := nil;
    SetLength(pk, n);
    Move(p^, pk[0], n);
  end;
  Inc(Stats.VorbisEvents);
end;

{ The Speex reader, set to stream k's header. }
function TCoder.SpeexCoder(k: Integer): TSxCoder;
begin
  if SpxC = nil then SpxC := TSxCoder.Create(States[k].Sx);
  SpxC.Setup := States[k].Sx;
  Result := SpxC;
end;

{ Format 6's Speex model at stream k: one for the whole file. }
function TCoder.Speex6(k: Integer): TSx6;
begin
  if Sx6 = nil then Sx6 := TSx6.Create(TabBits);
  Sx6.Stream(States[k].Sx.Mode, States[k].Sx.Fpp);
  Result := Sx6;
end;

{ A Speex packet that comes back exact: its length, its fields through the
  model, then the bytes after them. }
procedure TCoder.CodeSpeex(k: Integer; var pk: TPacket);
var
  n, used: SizeInt;
  c: TSxCoder;
begin
  n := Num(Length(pk), 208, QWord(High(n)));
  if not Ac.Encoding then
  begin
    if (n < 1) or (n > SPEEX_MAX_PACKET) or (QWord(n) > Budget) then
      raise EPoaFormat.Create('damaged stream (Speex length)');
    Dec(Budget, n);
    pk := nil;
    SetLength(pk, n);
    FillChar(pk[0], n, 0);
  end;
  if Format >= 6 then
  begin
    if Ac.Encoding then used := Speex6(k).Encode(Ac, n) else used := Speex6(k).Decode(Ac, pk);
    if used < n then CodeSome(pk, used, n - used, 1111);
    Inc(Stats.SpeexPackets);
    Exit;
  end;
  if SpxM = nil then
  begin
    if TabBits < 20 then SpxM := TSxModel.Create(TabBits) else SpxM := TSxModel.Create(20);
    SpxM.Ac := @Ac;
  end;
  c := SpeexCoder(k);
  c.Hook := SpxM;
  try
    if Ac.Encoding then c.InitDecode(@pk[0], n) else c.InitEncode(n);
    c.Packet;
    if not Ac.Encoding then
    begin
      used := c.OutBytes;
      if used > n then raise ESpeex.Create('fields past the end');
      Move(c.Out[0], pk[0], used);
    end;
  except
    on e: ESpeex do raise EPoaFormat.Create('damaged stream (Speex packet: ' + e.Message + ')');
  end;
  used := c.OutBytes;
  if used < n then CodeSome(pk, used, n - used, 1111);
  Inc(Stats.SpeexPackets);
end;

{ The FLAC reader, set to stream k's STREAMINFO; a new stream starts its
  frame number prediction over. }
function TCoder.FlacCoder(k: Integer): TFlCoder;
begin
  if FlC = nil then
  begin
    FlC := TFlCoder.Create(States[k].Fl);
    FlStream := -1;
  end;
  if FlStream <> k then
  begin
    FlC.Info := States[k].Fl;
    FlC.HaveLast := False;
    FlC.LastNum := 0;
    FlC.LastBlock := 0;
    FlStream := k;
  end;
  Result := FlC;
end;

{ A FLAC frame that comes back exact: its length, its fields and residuals
  through the model, then the bytes after it. }
procedure TCoder.CodeFlac(k: Integer; var pk: TPacket);
var
  n, used: SizeInt;
  c: TFlCoder;
begin
  n := Num(Length(pk), 210, QWord(High(n)));
  if not Ac.Encoding then
  begin
    if (n < 6) or (n > FLAC_MAX_PACKET) or (QWord(n) > Budget) then
      raise EPoaFormat.Create('damaged stream (FLAC length)');
    Dec(Budget, n);
    pk := nil;
    SetLength(pk, n);
    FillChar(pk[0], n, 0);
  end;
  if FlM = nil then
  begin
    if TabBits < 20 then FlM := TFlModel.Create(TabBits, Format >= 5) else FlM := TFlModel.Create(20, Format >= 5);
    FlM.Ac := @Ac;
  end;
  if Format >= 4 then
  begin
    if States[k].FlPred = nil then States[k].FlPred := TFlPred.Create;
    FlM.Pred := States[k].FlPred;
  end
  else FlM.Pred := nil;
  c := FlacCoder(k);
  c.Hook := FlM;
  try
    if Ac.Encoding then c.InitDecode(@pk[0], n) else c.InitEncode(n);
    c.Frame;
    if not Ac.Encoding then
    begin
      used := c.OutBytes;
      if used > n then raise EFlac.Create('frame past the end');
      Move(c.Out[0], pk[0], used);
    end;
  except
    on e: EFlac do raise EPoaFormat.Create('damaged stream (FLAC frame: ' + e.Message + ')');
  end;
  used := c.OutBytes;
  if used < n then CodeSome(pk, used, n - used, 1112);
  Inc(Stats.FlacFrames);
end;

{ The frame number the two FLAC models go on from, taken by the one from
  the other. }
procedure TCoder.FlacInStep(k: Integer; New: Boolean);
var c: TFlCoder;
begin
  c := FlacCoder(k);
  if New then Fl6.SetLast(c.LastNum, c.LastBlock)
  else
  begin
    Fl6.Last(c.LastNum, c.LastBlock);
    c.HaveLast := True;
  end;
end;

{ Format 6's model at stream k: one for the whole file, as streams come one
  after another; what it has learnt serves the next one like the last. }
procedure TCoder.FlacModel6(k: Integer);
var m: TFl6;
begin
  with States[k].Fl do
  begin
    if (Fl6 <> nil) and ((Fl6.Channels <> Channels) or (Fl6.Bps <> Bps)) then
    begin
      m := Fl6Was;
      Fl6Was := Fl6;
      Fl6 := m;
      if (Fl6 <> nil) and ((Fl6.Channels <> Channels) or (Fl6.Bps <> Bps)) then FreeAndNil(Fl6);
    end;
    if Fl6 = nil then Fl6 := TFl6.Create(Channels, Bps)
    else if Fl6Stream <> k then Fl6.SetLast(0, -1);
  end;
  Fl6Stream := k;
end;

{ A FLAC frame through format 6's model (encoding, the one it has just
  read), and the bytes after it. }
procedure TCoder.CodeFlac6(k: Integer; var pk: TPacket; used: SizeInt);
var n: SizeInt; most: QWord;
begin
  if Ac.Encoding then Fl6.Encode(Ac)
  else
  begin
    most := FLAC_MAX_PACKET;
    if most > Budget then most := Budget;
    Fl6.Decode(Ac, pk, most);
    used := Length(pk);
    Dec(Budget, used);
  end;
  n := Num(Length(pk) - used, 210, QWord(High(n)));
  if n > 0 then
  begin
    if not Ac.Encoding then
    begin
      if (n > FLAC_MAX_PACKET) or (QWord(n) > Budget) then
        raise EPoaFormat.Create('damaged stream (FLAC length)');
      Dec(Budget, n);
      SetLength(pk, used + n);
      FillChar(pk[used], n, 0);
    end;
    CodeSome(pk, used, n, 1112);
  end;
  Inc(Stats.FlacFrames);
end;

const
  OPUS_SEEN = 4096;

function PacketHash(const pk: TPacket): LongWord;
var
  i: SizeInt;
begin
  {$push}{$R-}{$Q-}
  Result := 2166136261;
  for i := 0 to High(pk) do Result := (Result xor pk[i]) * 16777619;
  {$pop}
end;

{ An Opus packet equal to an earlier one of its stream is coded as the
  distance back to it; any other packet goes to CodePacketBody. }
procedure TCoder.CodePacket(k: Integer; var pk: TPacket; idx: SizeInt);
var
  back, j: SizeInt;
begin
  if (Streams[k].Codec <> ocOpus) or (idx < 2) then
  begin
    CodePacketBody(k, pk, idx);
    Exit;
  end;
  if Length(States[k].Seen) = 0 then
  begin
    SetLength(States[k].Seen, OPUS_SEEN);
    for j := 0 to OPUS_SEEN - 1 do States[k].Seen[j] := -1;
  end;
  back := 0;
  if Ac.Encoding and (Length(pk) > 0) then
  begin
    j := States[k].Seen[PacketHash(pk) and (OPUS_SEEN - 1)];
    if (j >= 0) and Packets.Same(Streams[k].Pk[j], pk) then back := idx - j;
  end;
  if Side.CodeFlag(Ac, Ord(back > 0), 204) <> 0 then
  begin
    back := Num(back, 205, QWord(High(back)));
    if not Ac.Encoding then
    begin
      if (back < 1) or (back > idx - 2) then raise EPoaFormat.Create('damaged stream (Opus repeat)');
      pk := Packets.Get(Streams[k].Pk[idx - back]);
      if QWord(Length(pk)) > Budget then raise EPoaFormat.Create('damaged stream (Opus repeat)');
      Dec(Budget, Length(pk));
    end;
    Inc(Stats.OpusRepeats);
  end
  else CodePacketBody(k, pk, idx);
  if Length(pk) > 0 then States[k].Seen[PacketHash(pk) and (OPUS_SEEN - 1)] := idx;
end;

procedure TCoder.CodePacketBody(k: Integer; var pk: TPacket; idx: SizeInt);
var
  kind, salt: Integer;
  covers: TCovers;
  whole: TPacket;
  withCovers, flacCovers: Boolean;
  vp: TVbPacket;
  i, n, tailBits, used: SizeInt;
  tail: TBytes;
  br: TBitReader;
  bw: TBitWriter;
  s: ^TVorbisSetup;
  fr: TOpFrames;
begin
  s := @States[k].Vs;
  kind := KIND_RAW;
  vp := Default(TVbPacket);
  if (Streams[k].Codec = ocOpus) and (idx >= 2) then
  begin
    if Ac.Encoding and (Length(pk) > 0) and (Length(pk) <= OPUS_MAX_PACKET) then
      if (OpusIsCelt(pk[0]) or (Format >= 2)) and OpusFrames(pk, Length(pk), fr) then
      begin
        kind := KIND_OPUS;
        if not OpusIsCelt(pk[0]) and (NeedFormat < 2) then NeedFormat := 2;
      end;
    if Side.CodeFlag(Ac, Ord(kind = KIND_OPUS), 200) <> 0 then
    begin
      CodeOpus(pk);
      Exit;
    end;
  end;
  { a Theora frame: through the model when it comes back exact }
  if (Streams[k].Codec = ocTheora) and (idx >= 3) and (Format >= 6) and Theora6(k).Ready then
  begin
    if Ac.Encoding and (Length(pk) > 0) and (Length(pk) <= THEORA_MAX_PACKET) and (pk[0] and $80 = 0) then
      if T6.Check(pk) then kind := KIND_THEORA;
    NeedFormat := 6;
    if Side.CodeFlag(Ac, Ord(kind = KIND_THEORA), 206) <> 0 then
    begin
      CodeTheora6(k, pk);
      Exit;
    end;
    Inc(Stats.TheoraRawFrames);
  end;
  { formats 3 to 5; and a stream whose setup poath6 refuses, written in the
    format it would have without format 6 }
  if (Streams[k].Codec = ocTheora) and (idx >= 3) and (Format >= 3) and States[k].ThReady and
     ((Format < 6) or not Theora6(k).Ready) then
  begin
    if Ac.Encoding and (Length(pk) > 0) and (pk[0] and $80 = 0) then
      if TheoraRoundTrip(TheoraCoder(k), @pk[0], Length(pk)) then kind := KIND_THEORA;
    if NeedFormat < 3 then NeedFormat := 3;
    if Side.CodeFlag(Ac, Ord(kind = KIND_THEORA), 206) <> 0 then
    begin
      CodeTheora(k, pk);
      Exit;
    end;
    Inc(Stats.TheoraRawFrames);
  end;
  { a Speex packet: through the model when it comes back exact }
  if (Streams[k].Codec = ocSpeex) and (Format >= 3) and States[k].SxReady and
     (idx >= 2 + States[k].Sx.Extra) then
  begin
    if Ac.Encoding and (Length(pk) > 0) and (Length(pk) <= SPEEX_MAX_PACKET) then
      if Format >= 6 then
      begin
        if Speex6(k).Read(pk) then kind := KIND_SPEEX;
      end
      else if SpeexRoundTrip(SpeexCoder(k), @pk[0], Length(pk)) then kind := KIND_SPEEX;
    if Format >= 6 then NeedFormat := 6
    else if NeedFormat < 3 then NeedFormat := 3;
    if Side.CodeFlag(Ac, Ord(kind = KIND_SPEEX), 209) <> 0 then
    begin
      CodeSpeex(k, pk);
      Exit;
    end;
    Inc(Stats.SpeexRawPackets);
  end;
  { a FLAC frame: through the model when it comes back exact }
  if (Streams[k].Codec = ocFlac) and (Format >= 3) and States[k].FlReady and (idx >= 1) then
  begin
    { deeper than 24 bits: only the older model reads it }
    if (Format >= 6) and (States[k].Fl.Bps <= 24) then
    begin
      NeedFormat := 6;
      FlacModel6(k);
      used := 0;
      if Ac.Encoding and (Length(pk) >= 6) and (Length(pk) <= FLAC_MAX_PACKET) then
        used := Fl6.Read(@pk[0], Length(pk));
      if Side.CodeFlag(Ac, Ord((used > 0) and not Fl6.Still), 212) <> 0 then
      begin
        CodeFlac6(k, pk, used);
        FlacInStep(k, False);
        Exit;
      end;
    end;
    if Ac.Encoding and (Length(pk) >= 6) and (Length(pk) <= FLAC_MAX_PACKET) and FlacIsFrame(@pk[0], Length(pk)) then
      if FlacRoundTrip(FlacCoder(k), @pk[0], Length(pk)) then kind := KIND_FLAC;
    if NeedFormat < 3 then NeedFormat := 3;
    { a frame through the model: format 5's (4 and 3 have their own; to
      write those, for the tests, Format says it) }
    if kind = KIND_FLAC then NeedFormat := Max(NeedFormat, Min(Format, 5));
    if Side.CodeFlag(Ac, Ord(kind = KIND_FLAC), 211) <> 0 then
    begin
      CodeFlac(k, pk);
      if (Format >= 6) and (States[k].Fl.Bps <= 24) then FlacInStep(k, True);
      Exit;
    end;
    if (Length(pk) > 0) and (pk[0] = $FF) then Inc(Stats.FlacRawFrames);
  end;
  { Vorbis: format 6's model; a stream whose setup it refuses, and the
    older formats, theirs }
  if (Streams[k].Codec = ocVorbis) and s^.HaveSetup and (Format >= 6) and not Plugin and Vorbis6(k).Ready then
  begin
    NeedFormat := 6;
    { V6 has its own: of the older reader's setup only the modes are used }
    if (s^.Books <> nil) and (Vm = nil) then
    begin
      s^.Books := nil;
      s^.Floors := nil;
      s^.Residues := nil;
      s^.Mappings := nil;
    end;
    if Ac.Encoding and (Length(pk) > 0) and V6.Check(pk) then kind := KIND_VORBIS;
    if Side.CodeFlag(Ac, kind, 1) <> 0 then
    begin
      CodeVorbis6(k, pk);
      NoteVorbisPacket(k, pk, idx);
      Exit;
    end;
  end
  else if (Streams[k].Codec = ocVorbis) and s^.HaveSetup then
  begin
    if Ac.Encoding then
      if (Length(pk) > 0) and ((pk[0] and 1) = 0) and not RawAudio and
         (VorbisReadAudio(s^, pk, 0, Length(pk), vp) = vsOk) then
        kind := KIND_VORBIS;
    kind := Side.CodeFlag(Ac, kind, 1);
  end;

  if kind = KIND_VORBIS then
  begin
    if Vm = nil then
    begin
      Vm := TVbModel.Create(TabBits);
      VmSrc := TVbModelSource.Create;
      VmSrc.Model := Vm;
      VmSrc.Ac := @Ac;
    end;
    Vm.SetSetup(s^);
    Vm.StartPacket;
    if Ac.Encoding then
    begin
      for i := 0 to vp.Count - 1 do
        Vm.CodeEvent(Ac, vp.Events[i]);
      tailBits := vp.TailBits;
    end
    else
    begin
      if VorbisWalk(s^, VmSrc, vp) <> vsOk then
        raise EPoaFormat.Create('damaged stream (Vorbis packet)');
      tailBits := 0;
    end;
    tailBits := Num(tailBits, 2, QWord(High(tailBits)));
    if not Ac.Encoding and (QWord(tailBits) div 8 > Budget) then
      raise EPoaFormat.Create('damaged stream (Vorbis tail)');
    if Ac.Encoding then
    begin
      tail := nil;
      SetLength(tail, (tailBits + 7) div 8);
      if Length(tail) > 0 then FillChar(tail[0], Length(tail), 0);
      br.Init(pk, 0, Length(pk));
      br.Pos := vp.TailPos;
      for i := 0 to tailBits - 1 do
        if br.Bit <> 0 then tail[i shr 3] := tail[i shr 3] or (1 shl (i and 7));
    end;
    Vm.CodeTail(Ac, tail, tailBits);
    if not Ac.Encoding then
    begin
      n := EventBits(s^, vp) + tailBits;
      if (n and 7) <> 0 then raise EPoaFormat.Create('damaged stream (Vorbis length)');
      bw.Init;
      bw.Bit(0);
      for i := 0 to vp.Count - 1 do
        with vp.Events[i] do
          if IsCode then s^.Books[Book].Encode(bw, Val) else bw.Write(Val, Book);
      for i := 0 to tailBits - 1 do
        bw.Bit((tail[i shr 3] shr (i and 7)) and 1);
      pk := bw.Bytes;
      if QWord(Length(pk)) > Budget then raise EPoaFormat.Create('damaged stream (Vorbis length)');
      Dec(Budget, Length(pk));
    end;
    Inc(Stats.VorbisEvents);
  end
  else
  begin
    { a comment header: its pictures apart (poacover), the rest as bytes }
    covers := nil;
    flacCovers := (Streams[k].Codec = ocFlac) and (idx >= 1) and (Format >= 5);
    withCovers := flacCovers or
                  ((Streams[k].Codec in [ocVorbis, ocOpus]) and (idx = 1) and not Plugin);
    if withCovers then
    begin
      if flacCovers then NeedFormat := Max(NeedFormat, 5);
      CodeCovers(pk, covers, flacCovers);
      whole := pk;
      if Ac.Encoding and (Length(covers) > 0) then pk := CoverStrip(pk, covers);
    end;
    n := Num(Length(pk), 3 + Ord(Streams[k].Codec) * 4, QWord(High(n)));
    if not Ac.Encoding then
    begin
      if (n > 1 shl 30) or (QWord(n) > Budget) then raise EPoaFormat.Create('damaged stream (length)');
      Dec(Budget, n);
    end;
    if idx < 3 then salt := idx else salt := 3;
    salt := 1000 + Ord(Streams[k].Codec) * 8 + salt;
    Side.CodeBytes(Ac, pk, n, salt, (Streams[k].Codec = ocVorbis) and (idx < 3));
    if Length(covers) > 0 then
    begin
      if Ac.Encoding then
        pk := whole                    { the packet as it was }
      else
        try
          pk := CoverSplice(pk, covers);
        except
          on EOutOfMemory do raise;
          else raise EPoaFormat.Create('damaged stream (cover position)');
        end;
    end;
    if Streams[k].Codec = ocVorbis then Inc(Stats.VorbisRaw) else Inc(Stats.OtherPackets);
  end;
  if Streams[k].Codec = ocVorbis then
    NoteVorbisPacket(k, pk, idx)
  else if Streams[k].Codec = ocTheora then
    NoteTheoraPacket(k, pk, idx)
  else if (Streams[k].Codec = ocSpeex) and (idx = 0) and (Length(pk) > 0) then
    States[k].SxReady := SpeexReadHeader(@pk[0], Length(pk), States[k].Sx)
  else if (Streams[k].Codec = ocFlac) and (idx = 0) and (Length(pk) > 0) then
    if Native then States[k].FlReady := FlacNativeInfo(@pk[0], Length(pk), States[k].Fl)
    else States[k].FlReady := FlacReadInfo(@pk[0], Length(pk), States[k].Fl);
end;

{ A point both sides pass, in the same order: before each packet and each
  item of the file. }
procedure TCoder.Step;
begin
  if Pipe = nil then Exit;
  if Ac.Encoding then Pipe.Wrote(Ac.Buf, Ac.BufPos) else Pipe.Need(Ac.Buf, Ac.Fin);
end;

const
  OTHER = 'it decodes to other bytes';
  HEAD_BYTES = 256 * 1024;      { what the older models are tried on (Encode) }

procedure TCoder.CodeStreams;
var
  k, i, left: SizeInt;
  pk: TPacket;
  total: SizeInt;
  cv, pkSum: QWord;
  last: array[TOggCodec] of SizeInt;    { each codec's last stream }
begin
  pkSum := 0;
  Step;
  total := Num(Length(Streams), 4, QWord(High(total)));
  if not Ac.Encoding then
  begin
    if (total > 1 shl 20) or (QWord(total) > OutCap) then raise EPoaFormat.Create('damaged stream (streams)');
    if Check and (total <> Length(OrigStreams)) then raise EPoaFormat.Create(OTHER);
    SetLength(Streams, total);
  end;
  SetLength(States, Length(Streams));
  for k := 0 to High(Streams) do
    with Streams[k] do
    begin
      Serial := Num(Serial, 5, QWord(High(Serial)));
      cv := Num(Ord(Codec), 6, QWord(High(cv)));
      if cv > Ord(High(TOggCodec)) then raise EPoaFormat.Create('damaged stream (codec)');
      Codec := TOggCodec(cv);
      NPk := Num(NPk, 7, QWord(High(NPk)));
      if not Ac.Encoding then
      begin
        { a packet takes a lacing byte of the output at least }
        Inc(pkSum, QWord(NPk));
        if (NPk > 1 shl 28) or (pkSum > OutCap) then raise EPoaFormat.Create('damaged stream (packets)');
        if not Check then SetLength(Pk, NPk)
        else if NPk = OrigStreams[k].NPk then Pk := OrigStreams[k].Pk
        else raise EPoaFormat.Create(OTHER);
      end;
      Open := Side.CodeFlag(Ac, Ord(Open), 8) <> 0;
      if Codec = ocVorbis then SetLength(Dur, NPk);
      States[k] := Default(TCodecState);
    end;
  for k := 0 to High(Streams) do last[Streams[k].Codec] := k;
  for k := 0 to High(Streams) do
  begin
    for i := 0 to Streams[k].NPk - 1 do
    begin
      Step;
      if Ac.Encoding then pk := Packets.Get(Streams[k].Pk[i]) else pk := nil;
      CodePacket(k, pk, i);
      { the packets the head has whole, coded there as here (but for the
        older models, FlM: their tables go by the size); the rest of it, cut
        short, is bytes. Then an allowance: the counts, larger tables }
      if Native and (Memo <> nil) and (Length(Packets.A) > HEAD_BYTES) then
      begin
        left := HEAD_BYTES - Streams[k].Pk[i].Pos - Streams[k].Pk[i].Len;
        if left >= 0 then
          if FlM <> nil then Memo.HeadMost := 0
          else Memo.HeadMost := Ac.BufPos + left + left div 16 + Ac.BufPos div 256 + 512;
      end;
      if Check then
      begin
        if not Packets.Same(Streams[k].Pk[i], pk) then raise EPoaFormat.Create(OTHER);
      end
      else if not Ac.Encoding then Packets.Add(pk, Streams[k].Pk[i]);
    end;
    { a long chain: its setups are not kept (the older model may still look
      at the last one it had) }
    if Vm = nil then States[k].Vs := Default(TVorbisSetup);
    { nor a model no later stream goes on with (Vorbis's is kept for the next
      file: poavb6) }
    FreeAndNil(T6);
    if last[Streams[k].Codec] = k then
      case Streams[k].Codec of
        ocTheora: begin FreeAndNil(Tc); FreeAndNil(Tm); end;
        ocOpus: begin FreeAndNil(Oc); FreeAndNil(Om); end;
        ocSpeex: begin FreeAndNil(Sx6); FreeAndNil(SpxC); FreeAndNil(SpxM); end;
        ocFlac: begin FreeAndNil(Fl6); FreeAndNil(Fl6Was); FreeAndNil(FlC); FreeAndNil(FlM); end;
      end;
    States[k].VbId := nil;
    States[k].VbSu := nil;
  end;
end;

{ ---- splitting a file into streams ---- }

{ st's packets: where they are in a, for pks }
function Split(const a: TBytes; const sc: TOggScan; out pageStream: TIntArray; pks: TPackets): TStreamArray;
var
  i, j, k, seg, at, n: SizeInt;
  cur: array of TPacketAt;
  last: array of LongInt;       { each stream's last page so far }
  open: array of Boolean;
  pg: TOggPage;
begin
  pks.A := a;
  pks.Pages := sc.Pages;
  SetLength(pks.Next, Length(sc.Pages));
  last := nil;
  Result := nil;
  cur := nil;
  open := nil;
  pageStream := nil;
  SetLength(pageStream, Length(sc.Pages));
  for i := 0 to High(sc.Pages) do
  begin
    OggPage(a, sc.Pages[i], pg);
    pks.Next[i] := -1;
    with pg do
    begin
      k := -1;
      for j := High(Result) downto 0 do
        if Result[j].Serial = Serial then begin k := j; Break; end;
      if (k < 0) or ((HType and OGG_FLAG_BOS) <> 0) then
      begin
        k := Length(Result);
        SetLength(Result, k + 1);
        SetLength(cur, k + 1);
        SetLength(open, k + 1);
        SetLength(last, k + 1);
        Result[k] := Default(TStreamInfo);
        Result[k].Serial := Serial;
        open[k] := False;
      end
      else pks.Next[last[k]] := i;
      last[k] := i;
      pageStream[i] := k;
      at := DataPos;
      for seg := 0 to NSeg - 1 do
      begin
        if not open[k] then
        begin
          cur[k].Pos := at;
          cur[k].Len := 0;
          cur[k].Page := i;
        end;
        Inc(cur[k].Len, Lacing[seg]);
        Inc(at, Lacing[seg]);
        if Lacing[seg] < 255 then
        begin
          n := Result[k].NPk;
          if n >= Length(Result[k].Pk) then SetLength(Result[k].Pk, 2 * n + 16);
          Result[k].Pk[n] := cur[k];
          Inc(Result[k].NPk);
          open[k] := False;
        end
        else
          open[k] := True;
      end;
    end;
  end;
  for k := 0 to High(Result) do
  begin
    if open[k] then
    begin
      n := Result[k].NPk;
      SetLength(Result[k].Pk, n + 1);
      Result[k].Pk[n] := cur[k];
      Inc(Result[k].NPk);
      Result[k].Open := True;
    end;
    SetLength(Result[k].Pk, Result[k].NPk);
    if Result[k].NPk > 0 then
      Result[k].Codec := OggIdentify(pks.Get(Result[k].Pk[0]));
  end;
end;

{ ---- pages ---- }

type
  TCursor = record
    Pk: SizeInt;                { current packet }
    Off: SizeInt;               { bytes of it already in pages }
    From: TPacketRead;
    Seq: LongWord;
    Pages: SizeInt;
    LastGran: QWord;
    LastDelta: QWord;
  end;

const
  GRAN_NONE = QWord($FFFFFFFFFFFFFFFF);

{$push}{$Q-}{$R-}
function WrapSub(a, b: QWord): QWord; begin Result := a - b; end;
function WrapAdd(a, b: QWord): QWord; begin Result := a + b; end;
function ZigZag(d: QWord): QWord; begin Result := (d shl 1) xor QWord(-Int64(d shr 63)); end;
function UnZigZag(z: QWord): QWord; begin Result := (z shr 1) xor QWord(-Int64(z and 1)); end;
{$pop}

{ Lacing of the next page with nseg segments, from the stream's packets;
  advances the cursor; data, unless pks is nil. Returns the data length and how many packets end
  on the page; False if the packets run out. }
function NextLacing(pks: TPackets; const s: TStreamInfo; var c: TCursor; nseg: Integer;
  var lac: array of Byte; var data: TBytes; out dataLen: SizeInt; out ended: SizeInt;
  out durSum: Int64): Boolean;
var
  i: Integer;
  rem, n: SizeInt;
begin
  dataLen := 0;
  ended := 0;
  durSum := 0;
  for i := 0 to nseg - 1 do
  begin
    if c.Pk >= s.NPk then Exit(False);
    rem := SizeInt(s.Pk[c.Pk].Len) - c.Off;
    if rem >= 255 then n := 255 else n := rem;
    if (pks <> nil) and (n > 0) then
    begin
      if c.Off = 0 then pks.Start(s.Pk[c.Pk], c.From);
      if dataLen + n > Length(data) then SetLength(data, 2 * Length(data) + 256 * 255);
      pks.Read(c.From, @data[dataLen], n);
    end;
    Inc(dataLen, n);
    if rem >= 255 then
    begin
      lac[i] := 255;
      Inc(c.Off, 255);
    end
    else
    begin
      lac[i] := rem;
      if s.Dur <> nil then Inc(durSum, s.Dur[c.Pk]);
      Inc(ended);
      Inc(c.Pk);
      c.Off := 0;
    end;
  end;
  Result := True;
end;

procedure CodePages(cd: TCoder; const a: TBytes; const sc: TOggScan; const pageStream: TIntArray;
  var outb: TBytes; var outLen: SizeInt);
var
  nItems, it, k, prevK, prevKind, nseg, i, j: SizeInt;
  kq: QWord;
  cur: array of TCursor;
  pg: TOggPage;
  isPage: Integer;
  gap: TBytes;
  gran, pred: QWord;
  predH, v: LongWord;
  ended: SizeInt;
  dur: Int64;
  dataLen: SizeInt;
  lac: array[0..254] of Byte;
  enc: Boolean;
  page, data: TBytes;
  pks: TPackets;

  procedure Emit(const b: TBytes; first, n: SizeInt);
  begin
    if n = 0 then Exit;
    if not enc and (QWord(outLen) + QWord(n) > cd.OutCap) then
      raise EPoaFormat.Create('damaged: longer than its declared size');
    if cd.Check then
    begin
      if (n > Length(cd.Orig) - outLen) or (CompareByte(b[first], cd.Orig[outLen], n) <> 0) then
        raise EPoaFormat.Create(OTHER);
      Inc(outLen, n);
      Exit;
    end;
    while outLen + n > Length(outb) do SetLength(outb, 2 * Length(outb) + n);
    Move(b[first], outb[outLen], n);
    Inc(outLen, n);
  end;

begin
  enc := cd.Ac.Encoding;
  data := nil;
  pks := nil;
  if not enc then pks := cd.Packets;
  with cd do
  begin
    SetLength(cur, Length(Streams));
    for k := 0 to High(cur) do
    begin
      cur[k] := Default(TCursor);
      cur[k].LastGran := 0;
    end;
    Step;
    nItems := Num(Length(sc.Items), 20, QWord(High(nItems)));
    { an item gives a byte of the output at least }
    if not enc and ((nItems > 1 shl 30) or (QWord(nItems) > cd.OutCap)) then
      raise EPoaFormat.Create('damaged stream (items)');
    prevK := 0;
    prevKind := 1;
    for it := 0 to nItems - 1 do
    begin
      Step;
      if enc then isPage := Ord(sc.Items[it].IsPage) else isPage := 0;
      isPage := Side.CodeFlag(Ac, isPage, 30 + prevKind);
      prevKind := isPage;
      if isPage = 0 then
      begin
        gap := nil;
        if enc then
        begin
          with sc.Gaps[sc.Items[it].Index] do
            gap := Copy(a, Pos, Len);
        end;
        i := Num(Length(gap), 21, QWord(High(i)));
        Side.CodeBytes(Ac, gap, i, 900);
        Emit(gap, 0, Length(gap));
        Inc(Stats.Gaps);
        Continue;
      end;
      Inc(Stats.Pages);
      if enc then
      begin
        OggPage(a, sc.Pages[sc.Items[it].Index], pg);
        k := pageStream[sc.Items[it].Index];
      end
      else
      begin
        pg := Default(TOggPage);
        k := 0;
      end;
      kq := Num(LongWord(k xor prevK), 22, High(LongWord)) xor QWord(LongWord(prevK));
      if kq >= QWord(Length(Streams)) then raise EPoaFormat.Create('damaged stream (page stream)');
      k := kq;
      prevK := k;
      { segment count }
      nseg := Num(pg.NSeg, 23 + 8 * Ord(Streams[k].Codec), QWord(High(nseg)));
      if nseg > 255 then raise EPoaFormat.Create('damaged stream (segments)');
      pg.NSeg := nseg;
      { flags }
      predH := 0;
      if cur[k].Off > 0 then predH := predH or OGG_FLAG_CONT;
      if cur[k].Pages = 0 then predH := predH or OGG_FLAG_BOS;
      v := Num(pg.HType xor predH, 24, QWord(High(v)));
      if v > 255 then raise EPoaFormat.Create('damaged stream (flags)');
      pg.HType := v xor predH;
      { lacing from the packets }
      if not NextLacing(pks, Streams[k], cur[k], nseg, lac, data, dataLen, ended, dur) then
        raise EPoaFormat.Create('damaged stream (lacing)');
      if enc then
        for j := 0 to nseg - 1 do
          if lac[j] <> pg.Lacing[j] then raise EPoaFormat.Create('internal: lacing mismatch');
      for j := 0 to nseg - 1 do pg.Lacing[j] := lac[j];
      { granule }
      if ended = 0 then
        pred := GRAN_NONE
      else if Streams[k].Codec = ocVorbis then
        pred := WrapAdd(cur[k].LastGran, QWord(dur))
      else
        pred := WrapAdd(cur[k].LastGran, cur[k].LastDelta);
      if enc then gran := pg.Granule else gran := 0;
      i := Side.CodeFlag(Ac, Ord(gran = pred), 40 + Ord(ended = 0) + 2 * Ord(Streams[k].Codec));
      if i <> 0 then
        gran := pred
      else
        gran := WrapAdd(pred, UnZigZag(Side.CodeNum(Ac, ZigZag(WrapSub(gran, pred)), 25)));
      pg.Granule := gran;
      if gran <> GRAN_NONE then
      begin
        cur[k].LastDelta := WrapSub(gran, cur[k].LastGran);
        cur[k].LastGran := gran;
      end;
      { sequence number }
      { after the last number comes 0 }
      if (cur[k].Pages = 0) or (cur[k].Seq = High(cur[k].Seq)) then v := 0 else v := cur[k].Seq + 1;
      if enc then i := Ord(pg.SeqNo = v) else i := 0;
      i := Side.CodeFlag(Ac, i, 70);
      if i <> 0 then
        pg.SeqNo := v
      else
        pg.SeqNo := Num(pg.SeqNo, 26, QWord(High(pg.SeqNo)));
      cur[k].Seq := pg.SeqNo;
      Inc(cur[k].Pages);
      pg.Serial := Streams[k].Serial;
      { CRC }
      i := Side.CodeFlag(Ac, Ord(pg.CrcOk), 71);
      pg.CrcOk := i <> 0;
      if not pg.CrcOk then
        pg.Crc := Num(pg.Crc, 27, QWord(High(pg.Crc)));
      { the page itself (decoding) }
      if not enc then
      begin
        pg.DataPos := 0;
        pg.DataLen := dataLen;
        page := OggWritePage(pg, data);
        Emit(page, 0, Length(page));
      end;
    end;
  end;
end;

{ ---- top level ---- }

procedure Wr64(var b: TBytes; p: SizeInt; v: QWord);
var
  i: Integer;
begin
  for i := 0 to 7 do b[p + i] := (v shr (8 * i)) and $FF;
end;

function Rd64(const b: TBytes; p: SizeInt): QWord;
var
  i: Integer;
begin
  Result := 0;
  for i := 7 downto 0 do Result := (Result shl 8) or b[p + i];
end;

{$push}{$R-}{$Q-}
function Crc32Zlib(const a: array of Byte; first, len: SizeInt): LongWord;
var i, j: SizeInt; c: LongWord;
begin
  c := $FFFFFFFF;
  for i := first to first + len - 1 do
  begin
    c := c xor a[i];
    for j := 0 to 7 do
      if c and 1 <> 0 then c := (c shr 1) xor $EDB88320 else c := c shr 1;
  end;
  Result := not c;
end;
{$pop}

function PoaDictBytes: TBytes;
begin
  Result := nil;
  SetLength(Result, Length(VORBIS_DICT));
  Move(VORBIS_DICT[0], Result[0], Length(VORBIS_DICT));
end;

{ The setups are the dictionary's last part, one after another: each runs
  to the next one's signature. }
function PoaDictSetup(crc: LongWord; out setup: TBytes): Boolean;
var i, s, e: SizeInt;
  function SigAt(p: SizeInt): Boolean;
  begin
    Result := (p + 7 <= Length(VORBIS_DICT)) and (VORBIS_DICT[p] = 5) and (VORBIS_DICT[p + 1] = Ord('v')) and
      (VORBIS_DICT[p + 2] = Ord('o')) and (VORBIS_DICT[p + 3] = Ord('r')) and (VORBIS_DICT[p + 4] = Ord('b')) and
      (VORBIS_DICT[p + 5] = Ord('i')) and (VORBIS_DICT[p + 6] = Ord('s'));
  end;
begin
  setup := nil;
  Result := False;
  s := -1;
  for i := 0 to Length(VORBIS_DICT) do
    if (i = Length(VORBIS_DICT)) or SigAt(i) then
    begin
      if s >= 0 then
      begin
        e := i;
        if Crc32Zlib(VORBIS_DICT, s, e - s) = crc then
        begin
          SetLength(setup, e - s);
          Move(VORBIS_DICT[s], setup[0], e - s);
          Exit(True);
        end;
      end;
      s := i;
    end;
end;

function PoaIsPoa(const c: TBytes): Boolean;
begin
  Result := (Length(c) >= POA_HEADER) and (c[0] = MAGIC[0]) and (c[1] = MAGIC[1]) and
            (c[2] = MAGIC[2]) and (c[3] = MAGIC[3]);
end;

{ A native FLAC file as one stream of packets; False when a is not one. }
function SplitNative(const a: TBytes; out st: TStreamArray; pks: TPackets): Boolean;
var
  cuts: TFlnCuts;
  metaEnd, frames, i, p: SizeInt;
begin
  st := nil;
  cuts := FlacNativeSplit(a, metaEnd, frames);
  Result := Length(cuts) > 0;
  if not Result then Exit;
  pks.A := a;
  SetLength(st, 1);
  st[0] := Default(TStreamInfo);
  st[0].Codec := ocFlac;
  st[0].NPk := Length(cuts);
  SetLength(st[0].Pk, Length(cuts));
  p := 0;
  for i := 0 to High(cuts) do
  begin
    st[0].Pk[i].Pos := p;
    st[0].Pk[i].Len := cuts[i] - p;
    st[0].Pk[i].Page := -1;
    p := cuts[i];
  end;
end;

type
  { a file, for a check: with its packets }
  TOriginal = record
    A: TBytes;
    Streams: TStreamArray;
    Packets: TPackets;
  end;
  POriginal = ^TOriginal;

{ The coded stream of a file, back: what follows the header, from src's
  byte `first` on, or from the pipe. Or, with orig, compared with it as it
  comes: nil, and EPoaFormat when it is another. body, fin: the buffer it was
  read from in the end, and the bytes there were. }
function DecodeStream(const src: TBytes; first: SizeInt; pipe: TCodedPipe; format, flags: Byte;
  size, cap: QWord; orig: POriginal; out body: TBytes; out fin: SizeInt): TBytes;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  pre: QWord;
  outLen, i, n: SizeInt;
  k: Integer;
  r: TPacketRead;
begin
  Result := nil;
  body := nil;
  fin := 0;
  { the tables are sized by the declared size, as the encoder's were }
  pre := size;
  if pre > cap then pre := cap;
  outLen := 0;
  sc.Clear;
  ps := nil;
  cd := TCoder.Create(size);
  try
    if orig <> nil then
    begin
      cd.Check := True;
      cd.Shared := True;
      cd.Orig := orig^.A;
      cd.OrigStreams := orig^.Streams;
      cd.Packets := orig^.Packets;
    end
    else cd.Packets := TPackets.Create;
    cd.Format := format;
    cd.OutCap := cap;
    cd.Budget := cap;
    cd.Side.MaxBytes := cap;
    if pipe <> nil then
    begin
      { InitDecode reads the first bytes }
      pipe.Need(body, fin);
      cd.Ac.InitDecode(body, first);
      cd.Ac.Fin := fin;
      body := nil;
      cd.Pipe := pipe;
    end
    else cd.Ac.InitDecode(src, first);
    cd.Native := flags = FLAG_NATIVE;
    cd.CodeStreams;
    cd.DropModels(pre);
    if orig = nil then
    begin
      Result := RawBytes(pre);
      cd.Packets.Giving := True;
    end;
    if cd.Native then
    begin
      { the packets, one after the other }
      for k := 0 to High(cd.Streams) do
        for i := 0 to cd.Streams[k].NPk - 1 do
        begin
          n := cd.Streams[k].Pk[i].Len;
          if orig <> nil then
          begin
            { each is what the file has there: here, that they are all of it }
            if cd.Streams[k].Pk[i].Pos <> outLen then raise EPoaFormat.Create(OTHER);
          end
          else if n > Length(Result) - outLen then raise EPoaFormat.Create('damaged: longer than its declared size')
          else if n > 0 then
          begin
            cd.Packets.Start(cd.Streams[k].Pk[i], r);
            cd.Packets.Read(r, @Result[outLen], n);
          end;
          Inc(outLen, n);
        end;
    end
    else
      CodePages(cd, nil, sc, ps, Result, outLen);
    if pipe <> nil then
    begin
      { what is left of the stream (its last bytes) too }
      pipe.Rest(cd.Ac.Buf, cd.Ac.Fin);
      body := cd.Ac.Buf;
      fin := cd.Ac.Fin;
    end;
  finally
    cd.Free;
  end;
  if orig = nil then SetLength(Result, outLen)
  else if outLen <> Length(orig^.A) then raise EPoaFormat.Create(OTHER);
end;

type
  { the check beside the encoder: the stream decoded as it comes }
  TCheckThread = class(TJoinThread)
    Pipe: TCodedPipe;
    Fmt, Flags: Byte;
    Size: QWord;
    Orig: TOriginal;
    Body: TBytes;               { what it was read from, }
    Fin: SizeInt;               { ...up to here }
    Good: Boolean;              { it decoded to the end, and to the file }
    procedure Execute; override;
  end;

procedure TCheckThread.Execute;
begin
  try
    DecodeStream(nil, POA_HEADER, Pipe, Fmt, Flags, Size, Size, @Orig, Body, Fin);
    Good := True;
  except
    { the caller checks again on its own, and says what is wrong }
    Good := False;
  end;
  try
    ReleaseThreadModels;
  except
  end;
end;

{ The format the stream will most likely be written as (TCoder.NeedFormat
  says it at the end): what the check reads it as. Wrong, the check is
  made again on the .poa. }
function LikelyFormat(cd: TCoder; most: Byte): Byte;
var
  k: Integer;
  inf: TFlInfo;
  sx: TSxSetup;
  ready: Boolean;
  p: TPacket;
begin
  Result := 1;
  inf := Default(TFlInfo);
  sx := Default(TSxSetup);
  { the older models, tried of a file with FLAC or Speex (Encode) }
  if most < 6 then
  begin
    for k := 0 to High(cd.Streams) do
      case cd.Streams[k].Codec of
        ocFlac: Result := 5;
        ocSpeex, ocTheora: if Result < 3 then Result := 3;
      end;
    Exit;
  end;
  for k := 0 to High(cd.Streams) do
    case cd.Streams[k].Codec of
      ocTheora, ocVorbis: Exit(6);
      ocFlac:
        begin
          if Result < 5 then Result := 5;
          ready := False;
          if cd.Streams[k].NPk > 1 then
            with cd.Streams[k] do
            begin
              p := cd.Packets.Get(Pk[0]);
              if cd.Native then ready := FlacNativeInfo(PByte(p), Length(p), inf)
              else ready := FlacReadInfo(PByte(p), Length(p), inf);
            end;
          if ready and (inf.Bps <= 24) then Exit(6);
        end;
      ocSpeex:
        if (cd.Streams[k].NPk > 0) and (cd.Streams[k].Pk[0].Len > 0) then
        begin
          p := cd.Packets.Get(cd.Streams[k].Pk[0]);
          if SpeexReadHeader(@p[0], Length(p), sx) and (cd.Streams[k].NPk > 2 + sx.Extra) then Exit(6);
        end;
      ocOpus: if cd.Streams[k].NPk > 2 then Exit(6);
    end;
end;

{ a as a .poa, in no later a format than `most` }
function EncodeAs(const a: TBytes; most: Byte; memo: TCoverMemo; out st: TPoaStats; beside: Boolean;
  out verified: Boolean): TBytes;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  dummy: TBytes;
  dl, used: SizeInt;
  h: THash16;
  fmt: Byte;
  pks: TPackets;
  pipe: TCodedPipe;
  check: TCheckThread;
  joined: Boolean;
begin
  verified := False;
  joined := False;
  pipe := nil;
  check := nil;
  { the coder does not own them: the check may outlive it }
  pks := TPackets.Create;
  cd := nil;
  try
    cd := TCoder.Create(Length(a));
    cd.Shared := True;
    cd.Packets := pks;
    cd.Format := most;
    cd.Memo := memo;
    cd.Native := SplitNative(a, cd.Streams, pks);
    if cd.Native then cd.NeedFormat := 5
    else
    begin
      OggScan(a, sc);
      cd.Streams := Split(a, sc, ps, pks);
    end;
    if beside and (Length(cd.Streams) > 0) then
    begin
      pipe := TCodedPipe.Create(POA_HEADER);
      try
        check := TCheckThread.Create(True);
        check.Pipe := pipe;
        check.Fmt := Min(LikelyFormat(cd, most), most);
        if cd.Native then check.Flags := FLAG_NATIVE;
        check.Size := Length(a);
        check.Orig.A := a;
        check.Orig.Streams := Copy(cd.Streams);     { the encoder writes in its own }
        check.Orig.Packets := pks;
        check.Start;
        cd.Pipe := pipe;
      except
        { no thread to be had: the caller checks }
        on EThread do begin FreeAndNil(check); FreeAndNil(pipe); end;
      end;
    end;
    { the header in front, so that this is the .poa }
    cd.Ac.InitEncode(Length(a), POA_HEADER);
    cd.CodeStreams;
    cd.DropModels(Length(a));
    dummy := nil;
    dl := 0;
    if not cd.Native then CodePages(cd, a, sc, ps, dummy, dl);
    cd.Ac.Flush;
    Result := cd.Ac.Buf;
    used := cd.Ac.BufPos;
    if pipe <> nil then pipe.Close(Result, used);
    st := cd.Stats;
    st.Native := cd.Native;
    fmt := cd.NeedFormat;
    st.Streams := Length(cd.Streams);
    FreeAndNil(cd);
    if used - POA_HEADER >= Length(a) then
    begin
      fmt := 1;         { stored: what format 1 reads as well }
      Result := RawBytes(POA_HEADER + Length(a));
      if Length(a) > 0 then Move(a[0], Result[POA_HEADER], Length(a));
    end;
    Move(MAGIC[0], Result[0], 4);
    Result[4] := fmt;
    Result[5] := 0;
    if st.Native then Result[5] := FLAG_NATIVE;
    if used - POA_HEADER >= Length(a) then
    begin
      used := Length(Result);
      Result[5] := FLAG_STORED;
    end;
    Wr64(Result, 6, Length(a));
    h := Blake3_128(a);
    Move(h[0], Result[14], 16);
    if check <> nil then
    begin
      check.Join;
      joined := True;
      { the .poa handed out says what the check assumed, and holds the
        very bytes it read }
      verified := check.Good and (Result[4] = check.Fmt) and (Result[5] = check.Flags) and
        (Length(a) > 0) and (check.Fin = used) and ((Pointer(check.Body) = Pointer(Result)) or
        (CompareByte(check.Body[POA_HEADER], Result[POA_HEADER], used - POA_HEADER) = 0));
    end;
  finally
    cd.Free;
    if check <> nil then
    begin
      { an encoder that failed leaves the check waiting for bytes }
      if not joined then
      begin
        pipe.Stop;
        check.Join;
      end;
      check.Free;
    end;
    pipe.Free;
    pks.Free;
  end;
  { nobody else has it now: cut where it is }
  SetLength(Result, used);
end;

{ Of a small file with FLAC or Speex the older models are tried as well:
  format 6's take a while to learn, and a tone of a second or two is over by
  then. Of a longer one with FLAC, when its start comes out smaller so: a sound
  made of steps or of a few shapes repeated can. }
function Encode(const a: TBytes; out st: TPoaStats; beside: Boolean; out verified: Boolean): TBytes;
var
  other, head: TBytes;
  old: SizeInt;
  st5: TPoaStats;
  ver5: Boolean;
  memo: TCoverMemo;
begin
  memo := TCoverMemo.Create;
  try
    Result := EncodeAs(a, POA_FORMAT, memo, st, beside, verified);
    if st.FlacFrames + st.SpeexPackets = 0 then Exit;
    if Result[5] and FLAG_STORED = 0 then
    begin
      if Result[4] < 6 then Exit;
      if Length(a) > HEAD_BYTES then
      begin
        if st.FlacFrames = 0 then Exit;
        head := Copy(a, 0, HEAD_BYTES);
        old := Length(EncodeAs(head, 5, memo, st5, False, ver5));
        { most often there is no doubt; else both are made and compared }
        if (memo.HeadMost > 0) and (old >= memo.HeadMost) then Exit;
        if old >= Length(EncodeAs(head, POA_FORMAT, memo, st5, False, ver5)) then Exit;
      end;
    end;
    other := EncodeAs(a, 5, memo, st5, beside, ver5);
    if Length(other) >= Length(Result) then Exit;
    Result := other;
    st := st5;
    verified := ver5;
  finally
    memo.Free;
  end;
end;

function PoaEncode(const a: TBytes; out st: TPoaStats): TBytes;
var
  verified: Boolean;
begin
  Result := Encode(a, st, False, verified);
end;

function PoaEncodeVerified(const a: TBytes; out st: TPoaStats; out verified: Boolean): TBytes;
begin
  Result := Encode(a, st, True, verified);
end;

function PoaDecodeData(const c: TBytes; cap: QWord): TBytes;
var
  size: QWord;
  body: TBytes;
  fin: SizeInt;
begin
  if not PoaIsPoa(c) then raise EPoaFormat.Create('not a .poa file');
  if (c[4] < POA_FORMAT_MIN) or (c[4] > POA_FORMAT) then
    raise EPoaFormat.CreateFmt('.poa format %d is not known to this version', [c[4]]);
  if not (c[5] in [0, FLAG_STORED]) and not ((c[5] = FLAG_NATIVE) and (c[4] >= 5)) then
    raise EPoaFormat.Create('damaged header (flags)');
  size := Rd64(c, 6);
  if size > QWord(High(SizeInt)) then raise EPoaFormat.Create('damaged header (size)');
  if (c[5] and FLAG_STORED) <> 0 then
  begin
    if QWord(Length(c) - POA_HEADER) > cap then raise EPoaFormat.Create('damaged: longer than its declared size');
    Exit(Copy(c, POA_HEADER, Length(c) - POA_HEADER));
  end;
  Result := DecodeStream(c, POA_HEADER, nil, c[4], c[5], size, cap, nil, body, fin);
end;

function PoaPluginTakes(const a: TBytes): Integer;
var
  sc: TOggScan;
  ps: TIntArray;
  st: TStreamArray;
  i: SizeInt;
  vorbis: Boolean;
  pks: TPackets;
begin
  OggScan(a, sc);
  if Length(sc.Pages) = 0 then Exit(0);
  Result := 2;
  pks := TPackets.Create;
  try
    st := Split(a, sc, ps, pks);
  finally
    pks.Free;
  end;
  vorbis := False;
  for i := 0 to High(st) do
    case st[i].Codec of
      ocVorbis: vorbis := True;
      ocOpus, ocFlac, ocSpeex, ocTheora: Exit;
    end;
  if vorbis then Result := 1;
end;

function PoaSplit(const a: TBytes): TStreams;
var
  sc: TOggScan;
  ps: TIntArray;
  st: TStreamArray;
  i, k: SizeInt;
  pks: TPackets;
begin
  OggScan(a, sc);
  pks := TPackets.Create;
  try
  st := Split(a, sc, ps, pks);
  Result := nil;
  SetLength(Result, Length(st));
  for k := 0 to High(st) do
  begin
    Result[k].Codec := st[k].Codec;
    Result[k].NPk := st[k].NPk;
    SetLength(Result[k].Pk, st[k].NPk);
    for i := 0 to st[k].NPk - 1 do Result[k].Pk[i] := pks.Get(st[k].Pk[i]);
  end;
  finally
    pks.Free;
  end;
end;

function PoaPluginEncode(const a: TBytes; out body: TBytes; rawAudio: Boolean): Boolean;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  dummy: TBytes;
  dl: SizeInt;
begin
  body := nil;
  if PoaPluginTakes(a) <> 1 then Exit(False);
  OggScan(a, sc);
  cd := TCoder.Create(Length(a), True);
  try
    cd.RawAudio := rawAudio;
    cd.Packets := TPackets.Create;
    cd.Streams := Split(a, sc, ps, cd.Packets);
    cd.Ac.InitEncode;
    cd.CodeStreams;
    dummy := nil;
    dl := 0;
    CodePages(cd, a, sc, ps, dummy, dl);
    body := cd.Ac.Finish;
    Result := not cd.Side.Wide;
  finally
    cd.Free;
  end;
  if not Result then body := nil;
end;

function PoaPluginDecode(const body: TBytes; size: QWord): TBytes;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  outLen: SizeInt;
begin
  Result := nil;
  outLen := 0;
  sc.Clear;
  ps := nil;
  cd := TCoder.Create(size, True);
  try
    cd.OutCap := size;
    cd.Budget := size;
    cd.Side.MaxBytes := size;
    cd.Packets := TPackets.Create;
    cd.Ac.InitDecode(body, 0);
    cd.CodeStreams;
    cd.DropModels(size);
    Result := RawBytes(size);
    cd.Packets.Giving := True;
    CodePages(cd, nil, sc, ps, Result, outLen);
  finally
    cd.Free;
  end;
  if QWord(outLen) <> size then raise EPoaFormat.Create('damaged: size differs');
end;

function PoaDecode(const c: TBytes): TBytes;
var
  size: QWord;
  h: THash16;
  i: Integer;
begin
  if not PoaIsPoa(c) then raise EPoaFormat.Create('not a .poa file');
  size := Rd64(c, 6);
  Result := PoaDecodeData(c, size);
  if QWord(Length(Result)) <> size then raise EPoaFormat.Create('damaged: size differs');
  h := Blake3_128(Result);
  for i := 0 to 15 do
    if h[i] <> c[14 + i] then raise EPoaFormat.Create('damaged: BLAKE3 differs');
end;

procedure PoaCheck(const c, a: TBytes);
var
  h: THash16;
  o: TOriginal;
  sc: TOggScan;
  ps: TIntArray;
  body: TBytes;
  fin: SizeInt;
begin
  if not PoaIsPoa(c) then raise EPoaFormat.Create('not a .poa file');
  if Rd64(c, 6) <> QWord(Length(a)) then raise EPoaFormat.Create('damaged: size differs');
  h := Blake3_128(a);
  if CompareByte(h[0], c[14], 16) <> 0 then raise EPoaFormat.Create('damaged: BLAKE3 differs');
  { stored, or a header to be refused }
  if (c[4] < POA_FORMAT_MIN) or (c[4] > POA_FORMAT) or not (c[5] in [0, FLAG_NATIVE]) or
     ((c[5] = FLAG_NATIVE) and (c[4] < 5)) then
  begin
    body := PoaDecodeData(c, Length(a));
    if (Length(body) <> Length(a)) or ((Length(a) > 0) and (CompareByte(body[0], a[0], Length(a)) <> 0)) then
      raise EPoaFormat.Create(OTHER);
    Exit;
  end;
  o := Default(TOriginal);
  o.A := a;
  o.Packets := TPackets.Create;
  try
    if c[5] = FLAG_NATIVE then
    begin
      if not SplitNative(a, o.Streams, o.Packets) then raise EPoaFormat.Create(OTHER);
    end
    else
    begin
      OggScan(a, sc);
      o.Streams := Split(a, sc, ps, o.Packets);
      sc.Clear;
      ps := nil;
    end;
    DecodeStream(c, POA_HEADER, nil, c[4], c[5], Length(a), Length(a), @o, body, fin);
  finally
    o.Packets.Free;
  end;
end;

initialization
  { PJA's C, several chunks at once (pjav7 sets it for PJA's own unit) }
  poablake3.Blake3Chunks := pjablake3.Blake3Chunks;
  { PPA (PNG covers) reads test settings from the environment when it
    starts (PPA_TEST_BAND_BYTES, PPA_TEST_MODEL...): they change the bytes
    it writes, and PPA_TEST_BAND_BYTES makes streams others cannot read.
    POA's covers are always PPA's defaults, whatever the environment of
    poa, or of the program that loads libpoa or the plugin. }
  ppacodec.ResetTestSettings;
end.
