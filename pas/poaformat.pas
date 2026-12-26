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

uses SysUtils, Classes, Math, poathread, poapipe, poaogg, poabits, poacm, poasysmem, poaside, poavorbis, poavbmodel, poaopus, poasilk, poaopmodel, poatheora, poathmodel, poath6, poavb6, poaop6, poaspeex, poasxmodel, poasx6, poaflac, poaflnat, poaflmodel, poaflpred, poafl6, poablake3, poacover, pjacodec, pjav7, pjamodel, ppacodec;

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

function PoaIsPoa(const c: TBytes): Boolean;

{ What the stream decodes to, without checking the size or the BLAKE3 the
  header declares (the caller does: x --keep-corrupt keeps what does not
  match). Raises EPoaFormat on a header it does not know, a damaged stream,
  or an output that would pass cap bytes. Stored: the payload as it is. }
function PoaDecodeData(const c: TBytes; cap: QWord): TBytes;

{ A setup header of POA's dictionary by its CRC32 (zlib's, over the whole
  packet): the key FMOD's FSB5 files give for each sound. }
function PoaDictSetup(crc: LongWord; out setup: TBytes): Boolean;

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

  TStreamInfo = record
    Serial: LongWord;
    Codec: TOggCodec;
    Pk: array of TPacket;
    NPk: SizeInt;
    Open: Boolean;
    Dur: array of Int64;        { samples each packet adds (Vorbis), 0 if unknown }
  end;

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

  TCoder = class
    Ac: TArith;
    Side: TSideModels;
    Vm: TVbModel;
    VmSrc: TVbModelSource;
    V6: TVb6;                   { format 6's Vorbis: the model, and the setup of stream V6k }
    V6k: Integer;
    Om: TOpHook;                 { TOp6Model from format 6 on, or TOpModel }
    Oc: TOpCoder;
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
    Streams: array of TStreamInfo;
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

destructor TCoder.Destroy;
var k: SizeInt;
begin
  Tc.Free;
  T6.Free;
  V6.Free;
  SpxC.Free;
  SpxM.Free;
  Sx6.Free;
  FlC.Free;
  FlM.Free;
  Fl6.Free;
  Fl6Was.Free;
  for k := 0 to High(States) do
  begin
    States[k].Th.Free;
    States[k].FlPred.Free;
  end;
  Tm.Free;
  Side.Free;
  Vm.Free;
  VmSrc.Free;
  Om.Free;
  Oc.Free;
  inherited Destroy;
end;

{ The last setups that format 6's Vorbis model took, by their two headers:
  many short files, or sounds (libpoa), have the same ones. For such a
  stream only the modes are used of what poavorbis reads (NoteVorbisPacket),
  so only they are kept, after the headers, in the system's memory. What is
  given out has no books: it is never for the older model. }
const
  SETUPS_KEPT = 4;
  SETUP_HEADS = 1 shl 16;       { longer headers are read again each time }

type
  TKeptSetup = record
    Channels, Block0, Block1, ModeBits, ModeN: Integer;
    Rate: LongWord;
    Modes: array[0..63] of TMode;
    IdLen, SuLen: SizeInt;
    Heads: array[0..SETUP_HEADS - 1] of Byte;     { the identification header, then the setup }
  end;
  PKeptSetup = ^TKeptSetup;

var
  Setups: array[0..SETUPS_KEPT - 1] of PKeptSetup;
  SetupNext: Integer = 0;
  SetupLock: TRTLCriticalSection;

procedure DropSetups;
var
  i: Integer;
begin
  for i := 0 to SETUPS_KEPT - 1 do
  begin
    SysRelease(PByte(Setups[i]), SizeOf(TKeptSetup));
    Setups[i] := nil;
  end;
end;

{ the lock is held }
function FindSetup(const id, su: TBytes): PKeptSetup;
var
  i: Integer;
begin
  for i := 0 to SETUPS_KEPT - 1 do
  begin
    Result := Setups[i];
    if (Result <> nil) and (Result^.IdLen = Length(id)) and (Result^.SuLen = Length(su)) and
       (CompareByte(Result^.Heads[0], id[0], Length(id)) = 0) and
       (CompareByte(Result^.Heads[Length(id)], su[0], Length(su)) = 0) then Exit;
  end;
  Result := nil;
end;

function KnownSetup(const id, su: TBytes; var vs: TVorbisSetup): Boolean;
var
  p: PKeptSetup;
begin
  if (id = nil) or (su = nil) then Exit(False);
  EnterCriticalSection(SetupLock);
  try
    p := FindSetup(id, su);
    Result := p <> nil;
    if not Result then Exit;
    vs := Default(TVorbisSetup);
    vs.Channels := p^.Channels;
    vs.Rate := p^.Rate;
    vs.Block0 := p^.Block0;
    vs.Block1 := p^.Block1;
    vs.ModeBits := p^.ModeBits;
    SetLength(vs.Modes, p^.ModeN);
    Move(p^.Modes[0], vs.Modes[0], p^.ModeN * SizeOf(TMode));
    vs.HaveIdent := True;
    vs.HaveSetup := True;
  finally
    LeaveCriticalSection(SetupLock);
  end;
end;

procedure KeepSetup(const id, su: TBytes; const vs: TVorbisSetup);
var
  p: PKeptSetup;
begin
  if (vs.Books = nil) or (id = nil) or (su = nil) or (Length(id) + Length(su) > SETUP_HEADS) or
     (vs.Modes = nil) or (Length(vs.Modes) > 64) then Exit;
  EnterCriticalSection(SetupLock);
  try
    if FindSetup(id, su) <> nil then Exit;
    if Setups[SetupNext] = nil then Setups[SetupNext] := PKeptSetup(SysZeros(SizeOf(TKeptSetup)));
    p := Setups[SetupNext];
    p^.Channels := vs.Channels;
    p^.Rate := vs.Rate;
    p^.Block0 := vs.Block0;
    p^.Block1 := vs.Block1;
    p^.ModeBits := vs.ModeBits;
    p^.ModeN := Length(vs.Modes);
    Move(vs.Modes[0], p^.Modes[0], p^.ModeN * SizeOf(TMode));
    p^.IdLen := Length(id);
    p^.SuLen := Length(su);
    Move(id[0], p^.Heads[0], Length(id));
    Move(su[0], p^.Heads[Length(id)], Length(su));
    SetupNext := (SetupNext + 1) mod SETUPS_KEPT;
  finally
    LeaveCriticalSection(SetupLock);
  end;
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
             if (Format < 6) or Plugin or not KnownSetup(VbId, pk, Vs) then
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
var
  i, m, mode, prevEnd, gap, hl, il: SizeInt;
  hdr, img, st, back: TBytes;
  r: TCodecResult;
  why: string;
  pst: TCodecStats;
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
      img := Copy(c[i].Block, c[i].DataPos, Length(c[i].Block) - c[i].DataPos);
      if (Length(img) > 4) and (img[0] = $FF) and (img[1] = $D8) then
      begin
        r := pjacodec.Compress(img, st, True, 1, False, True, True);
        { a JPEG that PJA takes as bytes (asBytes) stays bytes here: it seldom shrinks }
        if r.Ok and not r.asBytes and (Length(st) < Length(img)) then mode := IMG_PJA;
      end
      else if (Length(img) > 8) and (img[0] = $89) and (img[1] = Ord('P')) and (img[2] = Ord('N')) and
              (img[3] = Ord('G')) then
      begin
        { a PNG through PPA (verified); one PPA does not take or shrink stays bytes }
        if ppacodec.Compress(img, st, why, pst, True, 1) and (Length(st) < Length(img)) then
          mode := IMG_PPA;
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
        r := pjacodec.Decompress(st, img, 1 shl 28, 1, 0);
        if not r.Ok then raise EPoaFormat.Create('damaged stream (cover JPEG)');
      end;
      Inc(Stats.Covers);
    end
    else if mode = IMG_PPA then
    begin
      il := Num(Length(st), 66, QWord(High(il)));
      if not Ac.Encoding and (QWord(il) > Budget) then raise EPoaFormat.Create('damaged stream (cover)');
      Side.CodeBytes(Ac, st, il, 1203);
      if not Ac.Encoding then
        if not ppacodec.Decompress(st, Int64(Budget), img, why, 1) then
          raise EPoaFormat.Create('damaged stream (cover PNG)');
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
    Oc := TOpCoder.Create;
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
    else if silk then ok := Ord(SilkRoundTrip(pk[fr.Offs[f]], fr.Lens[f], fr.Toc))
    else ok := Ord(CeltRoundTrip(pk[fr.Offs[f]], fr.Lens[f], fr.Toc));
    ok := Side.CodeFlag(Ac, ok, 203 + Ord(silk));
    if ok = 0 then
    begin
      CodeSome(pk, fr.Offs[f], fr.Lens[f], 1102);
      if silk then Inc(Stats.SilkRawFrames) else Inc(Stats.OpusRawFrames);
      Continue;
    end;
    if Format >= 6 then NeedFormat := 6;
    Oc.Hook := Om;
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
    if V6.Ready then KeepSetup(States[k].VbId, States[k].VbSu, States[k].Vs);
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
    if (j >= 0) and (Length(Streams[k].Pk[j]) = Length(pk)) and
       CompareMem(@Streams[k].Pk[j][0], @pk[0], Length(pk)) then back := idx - j;
  end;
  if Side.CodeFlag(Ac, Ord(back > 0), 204) <> 0 then
  begin
    back := Num(back, 205, QWord(High(back)));
    if not Ac.Encoding then
    begin
      if (back < 1) or (back > idx - 2) then raise EPoaFormat.Create('damaged stream (Opus repeat)');
      pk := Copy(Streams[k].Pk[idx - back]);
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
        pk := Streams[k].Pk[idx]       { the packet as it was }
      else
        try
          pk := CoverSplice(pk, covers);
        except
          raise EPoaFormat.Create('damaged stream (cover position)');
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
  if Ac.Encoding then Pipe.Wrote(Ac.Buf, Ac.BufPos) else Pipe.Need(Ac.Buf);
end;

procedure TCoder.CodeStreams;
var
  k, i: SizeInt;
  pk: TPacket;
  total: SizeInt;
  cv, pkSum: QWord;
begin
  pkSum := 0;
  Step;
  total := Num(Length(Streams), 4, QWord(High(total)));
  if not Ac.Encoding then
  begin
    if (total > 1 shl 20) or (QWord(total) > OutCap) then raise EPoaFormat.Create('damaged stream (streams)');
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
        SetLength(Pk, NPk);
      end;
      Open := Side.CodeFlag(Ac, Ord(Open), 8) <> 0;
      SetLength(Dur, NPk);
      States[k] := Default(TCodecState);
    end;
  for k := 0 to High(Streams) do
  begin
    for i := 0 to Streams[k].NPk - 1 do
    begin
      Step;
      pk := Streams[k].Pk[i];
      CodePacket(k, pk, i);
      Streams[k].Pk[i] := pk;
    end;
    { a long chain: its setups are not kept (the older model may still look
      at the last one it had) }
    if Vm = nil then States[k].Vs := Default(TVorbisSetup);
    States[k].VbId := nil;
    States[k].VbSu := nil;
  end;
end;

{ ---- splitting a file into streams ---- }

type
  TStreamArray = array of TStreamInfo;

function Split(const a: TBytes; const sc: TOggScan; out pageStream: TIntArray): TStreamArray;
var
  i, j, k, seg, pos, n: SizeInt;
  cur: array of TBytes;
  open: array of Boolean;
begin
  Result := nil;
  cur := nil;
  open := nil;
  pageStream := nil;
  SetLength(pageStream, Length(sc.Pages));
  for i := 0 to High(sc.Pages) do
    with sc.Pages[i] do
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
        Result[k] := Default(TStreamInfo);
        Result[k].Serial := Serial;
        cur[k] := nil;
        open[k] := False;
      end;
      pageStream[i] := k;
      pos := DataPos;
      for seg := 0 to NSeg - 1 do
      begin
        if Lacing[seg] > 0 then
        begin
          j := Length(cur[k]);
          SetLength(cur[k], j + Lacing[seg]);
          Move(a[pos], cur[k][j], Lacing[seg]);
          Inc(pos, Lacing[seg]);
        end;
        if Lacing[seg] < 255 then
        begin
          n := Result[k].NPk;
          if n >= Length(Result[k].Pk) then SetLength(Result[k].Pk, 2 * n + 16);
          Result[k].Pk[n] := cur[k];
          Inc(Result[k].NPk);
          cur[k] := nil;
          open[k] := False;
        end
        else
          open[k] := True;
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
      Result[k].Codec := OggIdentify(Result[k].Pk[0]);
  end;
end;

{ ---- pages ---- }

type
  TCursor = record
    Pk: SizeInt;                { current packet }
    Off: SizeInt;               { bytes of it already in pages }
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
  advances the cursor. Returns the data length and how many packets end
  on the page; False if the packets run out. }
function NextLacing(const s: TStreamInfo; var c: TCursor; nseg: Integer;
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
    rem := Length(s.Pk[c.Pk]) - c.Off;
    if rem >= 255 then n := 255 else n := rem;
    if dataLen + n > Length(data) then SetLength(data, 2 * Length(data) + 256 * 255);
    if n > 0 then Move(s.Pk[c.Pk][c.Off], data[dataLen], n);
    Inc(dataLen, n);
    if rem >= 255 then
    begin
      lac[i] := 255;
      Inc(c.Off, 255);
    end
    else
    begin
      lac[i] := rem;
      Inc(durSum, s.Dur[c.Pk]);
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

  procedure Emit(const b: TBytes; first, n: SizeInt);
  begin
    if n = 0 then Exit;
    if not enc and (QWord(outLen) + QWord(n) > cd.OutCap) then
      raise EPoaFormat.Create('damaged: longer than its declared size');
    while outLen + n > Length(outb) do SetLength(outb, 2 * Length(outb) + n);
    Move(b[first], outb[outLen], n);
    Inc(outLen, n);
  end;

begin
  enc := cd.Ac.Encoding;
  data := nil;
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
        pg := sc.Pages[sc.Items[it].Index];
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
      if not NextLacing(Streams[k], cur[k], nseg, lac, data, dataLen, ended, dur) then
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
      if cur[k].Pages = 0 then v := 0 else v := cur[k].Seq + 1;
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
function SplitNative(const a: TBytes; out st: TStreamArray): Boolean;
var
  cuts: TFlnCuts;
  metaEnd, frames, i, p: SizeInt;
begin
  st := nil;
  cuts := FlacNativeSplit(a, metaEnd, frames);
  Result := Length(cuts) > 0;
  if not Result then Exit;
  SetLength(st, 1);
  st[0] := Default(TStreamInfo);
  st[0].Codec := ocFlac;
  st[0].NPk := Length(cuts);
  SetLength(st[0].Pk, Length(cuts));
  p := 0;
  for i := 0 to High(cuts) do
  begin
    st[0].Pk[i] := Copy(a, p, cuts[i] - p);
    p := cuts[i];
  end;
end;

{ The coded stream of a file, back: what follows the header, from src's
  byte `first` on, or from the pipe. }
function DecodeStream(const src: TBytes; first: SizeInt; pipe: TCodedPipe; format, flags: Byte;
  size, cap: QWord; out body: TBytes): TBytes;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  pre: QWord;
  outLen, i, n: SizeInt;
  k: Integer;
begin
  Result := nil;
  body := nil;
  { the tables are sized by the declared size, as the encoder's were }
  pre := size;
  if pre > cap then pre := cap;
  SetLength(Result, pre);
  outLen := 0;
  sc.Clear;
  ps := nil;
  cd := TCoder.Create(size);
  try
    cd.Format := format;
    cd.OutCap := cap;
    cd.Budget := cap;
    cd.Side.MaxBytes := cap;
    if pipe <> nil then
    begin
      { InitDecode reads the first bytes }
      pipe.Need(body);
      cd.Ac.InitDecode(body, 0);
      body := nil;
      cd.Pipe := pipe;
    end
    else cd.Ac.InitDecode(src, first);
    cd.Native := flags = FLAG_NATIVE;
    cd.CodeStreams;
    if cd.Native then
    begin
      { the packets, one after the other }
      for k := 0 to High(cd.Streams) do
        for i := 0 to cd.Streams[k].NPk - 1 do
        begin
          n := Length(cd.Streams[k].Pk[i]);
          if n > Length(Result) - outLen then raise EPoaFormat.Create('damaged: longer than its declared size');
          if n > 0 then Move(cd.Streams[k].Pk[i][0], Result[outLen], n);
          Inc(outLen, n);
          cd.Streams[k].Pk[i] := nil;
        end;
    end
    else
      CodePages(cd, nil, sc, ps, Result, outLen);
    if pipe <> nil then
    begin
      { what is left of the stream (its last bytes) too }
      pipe.Rest(cd.Ac.Buf);
      body := cd.Ac.Buf;
    end;
  finally
    cd.Free;
  end;
  SetLength(Result, outLen);
end;

type
  { the check beside the encoder: the stream decoded as it comes }
  TCheckThread = class(TJoinThread)
    Pipe: TCodedPipe;
    Fmt, Flags: Byte;
    Size: QWord;
    Back, Body: TBytes;         { the file, and the stream it was read from }
    Hash: THash16;
    Good: Boolean;              { it decoded to the end }
    procedure Execute; override;
  end;

procedure TCheckThread.Execute;
begin
  try
    Back := DecodeStream(nil, 0, Pipe, Fmt, Flags, Size, Size, Body);
    Hash := Blake3_128(Back);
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
              if cd.Native then ready := FlacNativeInfo(@Pk[0][0], Length(Pk[0]), inf)
              else ready := FlacReadInfo(@Pk[0][0], Length(Pk[0]), inf);
          if ready and (inf.Bps <= 24) then Exit(6);
        end;
      ocSpeex:
        if (cd.Streams[k].NPk > 0) and (Length(cd.Streams[k].Pk[0]) > 0) and
           SpeexReadHeader(@cd.Streams[k].Pk[0][0], Length(cd.Streams[k].Pk[0]), sx) and
           (cd.Streams[k].NPk > 2 + sx.Extra) then Exit(6);
      ocOpus: if cd.Streams[k].NPk > 2 then Exit(6);
    end;
end;

{ a as a .poa, in no later a format than `most` }
function EncodeAs(const a: TBytes; most: Byte; out st: TPoaStats; beside: Boolean; out verified: Boolean): TBytes;
var
  cd: TCoder;
  sc: TOggScan;
  ps: TIntArray;
  body, dummy: TBytes;
  dl: SizeInt;
  h: THash16;
  fmt: Byte;
  pipe: TCodedPipe;
  check: TCheckThread;
  joined: Boolean;
begin
  verified := False;
  joined := False;
  pipe := nil;
  check := nil;
  cd := TCoder.Create(Length(a));
  try
    cd.Format := most;
    cd.Native := SplitNative(a, cd.Streams);
    if cd.Native then cd.NeedFormat := 5
    else
    begin
      OggScan(a, sc);
      cd.Streams := Split(a, sc, ps);
    end;
    if beside and (Length(cd.Streams) > 0) then
    begin
      pipe := TCodedPipe.Create;
      try
        check := TCheckThread.Create(True);
        check.Pipe := pipe;
        check.Fmt := Min(LikelyFormat(cd, most), most);
        if cd.Native then check.Flags := FLAG_NATIVE;
        check.Size := Length(a);
        check.Start;
        cd.Pipe := pipe;
      except
        { no thread to be had: the caller checks }
        on EThread do begin FreeAndNil(check); FreeAndNil(pipe); end;
      end;
    end;
    cd.Ac.InitEncode;
    cd.CodeStreams;
    dummy := nil;
    dl := 0;
    if not cd.Native then CodePages(cd, a, sc, ps, dummy, dl);
    body := cd.Ac.Finish;
    if pipe <> nil then pipe.Close(body);
    st := cd.Stats;
    st.Native := cd.Native;
    fmt := cd.NeedFormat;
    st.Streams := Length(cd.Streams);
    FreeAndNil(cd);
    Result := nil;
    SetLength(Result, POA_HEADER + Length(body));
    FillChar(Result[0], POA_HEADER, 0);
    Move(MAGIC[0], Result[0], 4);
    Result[4] := fmt;
    Result[5] := 0;
    if st.Native then Result[5] := FLAG_NATIVE;
    if Length(body) >= Length(a) then
    begin
      body := a;
      SetLength(Result, POA_HEADER + Length(body));
      Result[4] := 1;   { stored: what format 1 reads as well }
      Result[5] := FLAG_STORED;
    end;
    Wr64(Result, 6, Length(a));
    h := Blake3_128(a);
    Move(h[0], Result[14], 16);
    if Length(body) > 0 then Move(body[0], Result[POA_HEADER], Length(body));
    if check <> nil then
    begin
      check.Join;
      joined := True;
      { the .poa handed out says what the check assumed, and holds the
        very bytes it read }
      verified := check.Good and (Result[4] = check.Fmt) and (Result[5] = check.Flags) and
        (Rd64(Result, 6) = QWord(Length(check.Back))) and
        (Length(check.Back) = Length(a)) and (Length(a) > 0) and
        (CompareByte(check.Back[0], a[0], Length(a)) = 0) and
        (CompareByte(check.Hash[0], Result[14], 16) = 0) and
        (Length(check.Body) = Length(Result) - POA_HEADER) and (Length(check.Body) > 0) and
        (CompareByte(check.Body[0], Result[POA_HEADER], Length(check.Body)) = 0);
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
  end;
end;

{ Of a small file with FLAC or Speex the older models are tried as well:
  format 6's take a while to learn, and a tone of a second or two is over by
  then. Of a longer one with FLAC, when its start comes out smaller so: a sound
  made of steps or of a few shapes repeated can. }
function Encode(const a: TBytes; out st: TPoaStats; beside: Boolean; out verified: Boolean): TBytes;
const
  SMALL = 256 * 1024;
var
  other, head: TBytes;
  st5: TPoaStats;
  ver5: Boolean;
begin
  Result := EncodeAs(a, POA_FORMAT, st, beside, verified);
  if st.FlacFrames + st.SpeexPackets = 0 then Exit;
  if Result[5] and FLAG_STORED = 0 then
  begin
    if Result[4] < 6 then Exit;
    if Length(a) > SMALL then
    begin
      if st.FlacFrames = 0 then Exit;
      head := Copy(a, 0, SMALL);
      if Length(EncodeAs(head, 5, st5, False, ver5)) >= Length(EncodeAs(head, POA_FORMAT, st5, False, ver5)) then Exit;
    end;
  end;
  other := EncodeAs(a, 5, st5, beside, ver5);
  if Length(other) >= Length(Result) then Exit;
  Result := other;
  st := st5;
  verified := ver5;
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
  Result := DecodeStream(c, POA_HEADER, nil, c[4], c[5], size, cap, body);
end;

function PoaPluginTakes(const a: TBytes): Integer;
var
  sc: TOggScan;
  ps: TIntArray;
  st: TStreamArray;
  i: SizeInt;
  vorbis: Boolean;
begin
  OggScan(a, sc);
  if Length(sc.Pages) = 0 then Exit(0);
  Result := 2;
  st := Split(a, sc, ps);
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
  k: SizeInt;
begin
  OggScan(a, sc);
  st := Split(a, sc, ps);
  Result := nil;
  SetLength(Result, Length(st));
  for k := 0 to High(st) do
  begin
    Result[k].Codec := st[k].Codec;
    Result[k].NPk := st[k].NPk;
    Result[k].Pk := st[k].Pk;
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
    cd.Streams := Split(a, sc, ps);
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
  SetLength(Result, size);
  outLen := 0;
  sc.Clear;
  ps := nil;
  cd := TCoder.Create(size, True);
  try
    cd.OutCap := size;
    cd.Budget := size;
    cd.Side.MaxBytes := size;
    cd.Ac.InitDecode(body, 0);
    cd.CodeStreams;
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

initialization
  { PPA (PNG covers) reads test settings from the environment when it
    starts (PPA_TEST_BAND_BYTES, PPA_TEST_MODEL...): they change the bytes
    it writes, and PPA_TEST_BAND_BYTES makes streams others cannot read.
    POA's covers are always PPA's defaults, whatever the environment of
    poa, or of the program that loads libpoa or the plugin. }
  ppacodec.ResetTestSettings;
  InitCriticalSection(SetupLock);

finalization
  DropSetups;
  DoneCriticalSection(SetupLock);
end.
