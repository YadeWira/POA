{ Vorbis packets without Ogg: the audio of FMOD's FSB5 banks and of other
  game containers keeps the packets alone, with no pages and no header
  packets; each sound names the setup it was made with by a CRC32.

  VpkToOgg puts such packets in an Ogg Vorbis stream of its own: an
  identification header from the channels, rate and block sizes given, an
  empty comment header, the setup, and the packets in pages whose granule
  positions are the ones POA predicts (so the pages cost almost nothing in
  the .poa). That Ogg goes through POA as any other; VpkFromOgg takes the
  packets back out of it. The Ogg is not part of any format: only the
  packets have to come back, and they are compared before a .poa is given. }
unit poavpk;

{$I poa.inc}

interface

uses SysUtils, poaogg, poavorbis, poabits;

const
  VPK_SERIAL = $31415650;       { "PVA1" }

{ The Ogg for these packets. Setup: the whole setup header packet. False
  when the identification or setup header is not one POA reads (a block
  size that is not a power of two from 64 to 8192, block0 > block1, no
  channels...). }
function VpkToOgg(channels: Integer; rate: LongWord; block0, block1: Integer;
  const setup: TBytes; const pk: TPacketList; out ogg: TBytes): Boolean;

{ The audio packets of an Ogg VpkToOgg wrote (one stream, three headers
  first). False when it is not one. }
function VpkFromOgg(const ogg: TBytes; out pk: TPacketList): Boolean;

implementation

function Log2Exact(n: Integer): Integer;
begin
  Result := 0;
  while (1 shl Result) < n do Inc(Result);
  if (1 shl Result) <> n then Result := -1;
end;

type
  TPager = record
    Out: TBytes;
    OutLen: SizeInt;
    Pg: TOggPage;
    Data: TBytes;
    DataLen: SizeInt;
    Seq: LongWord;
    Gran: QWord;                 { granule of the packets ended so far }
    Ended: Boolean;              { a packet ended on the current page }
    Cont: Boolean;               { the current page starts inside a packet }
    Due: Boolean;                { the page is written before the next packet }
    procedure Init;
    procedure Flush(eos: Boolean);
    procedure Add(const p: TBytes; dur: Int64; flushAfter: Boolean);
  end;

procedure TPager.Init;
begin
  Out := nil; OutLen := 0;
  Pg := Default(TOggPage);
  Data := nil; DataLen := 0;
  Seq := 0; Gran := 0;
  Ended := False; Cont := False; Due := False;
end;

procedure TPager.Flush(eos: Boolean);
var b: TBytes;
begin
  if (Pg.NSeg = 0) and not eos then Exit;
  Pg.HType := 0;
  if Cont then Pg.HType := Pg.HType or OGG_FLAG_CONT;
  if Seq = 0 then Pg.HType := Pg.HType or OGG_FLAG_BOS;
  if eos then Pg.HType := Pg.HType or OGG_FLAG_EOS;
  if Ended then Pg.Granule := Gran else Pg.Granule := QWord(-1);
  Pg.Serial := VPK_SERIAL;
  Pg.SeqNo := Seq;
  Pg.CrcOk := True;
  Pg.DataPos := 0;
  Pg.DataLen := DataLen;
  b := OggWritePage(Pg, Data);
  if OutLen + Length(b) > Length(Out) then SetLength(Out, (OutLen + Length(b)) * 2);
  Move(b[0], Out[OutLen], Length(b));
  Inc(OutLen, Length(b));
  Inc(Seq);
  Pg.NSeg := 0;
  DataLen := 0;
  Ended := False;
end;

{ libvorbis's way: a page is written when it holds about 4 KB of data or
  255 segments; the headers each end a page (flushAfter). The last page
  (Flush(True) at the end) carries the end of stream. }
procedure TPager.Add(const p: TBytes; dur: Int64; flushAfter: Boolean);
var left, pos, n: SizeInt;
begin
  if Due then
  begin
    Flush(False);
    Cont := False;
    Due := False;
  end;
  left := Length(p);
  pos := 0;
  if Length(Data) < 255 * 255 then SetLength(Data, 255 * 255);
  repeat
    if Pg.NSeg = OGG_MAX_SEG then
    begin
      Flush(False);
      Cont := pos > 0;
    end;
    if left >= 255 then n := 255 else n := left;
    Pg.Lacing[Pg.NSeg] := n;
    Inc(Pg.NSeg);
    if n > 0 then Move(p[pos], Data[DataLen], n);
    Inc(DataLen, n);
    Inc(pos, n);
    Dec(left, n);
  until n < 255;
  Gran := QWord(Int64(Gran) + dur);
  Ended := True;
  Due := flushAfter or (DataLen >= 4096);
end;

function VpkToOgg(channels: Integer; rate: LongWord; block0, block1: Integer;
  const setup: TBytes; const pk: TPacketList; out ogg: TBytes): Boolean;
var
  id, cm: TBytes;
  e0, e1, mode, bs, prev: Integer;
  i: SizeInt;
  vs: TVorbisSetup;
  br: TBitReader;
  pg: TPager;
  dur: Int64;
begin
  Result := False;
  ogg := nil;
  e0 := Log2Exact(block0);
  e1 := Log2Exact(block1);
  if (channels < 1) or (channels > 255) or (rate = 0) or (e0 < 6) or (e1 > 13) or (e0 > e1) then Exit;
  { identification: version 0, no bitrates, framing bit }
  id := nil;
  SetLength(id, 30);
  FillChar(id[0], 30, 0);
  id[0] := 1;
  Move(AnsiString('vorbis')[1], id[1], 6);
  id[11] := channels;
  id[12] := rate and $FF; id[13] := (rate shr 8) and $FF;
  id[14] := (rate shr 16) and $FF; id[15] := rate shr 24;
  id[28] := e0 or (e1 shl 4);
  id[29] := 1;
  { comment: no vendor, no comments, framing bit }
  cm := nil;
  SetLength(cm, 16);
  FillChar(cm[0], 16, 0);
  cm[0] := 3;
  Move(AnsiString('vorbis')[1], cm[1], 6);
  cm[15] := 1;
  vs := Default(TVorbisSetup);
  if not VorbisReadIdent(id, 0, Length(id), vs) then Exit;
  if not VorbisReadSetup(setup, 0, Length(setup), vs) then Exit;
  pg.Init;
  pg.Add(id, 0, True);
  pg.Add(cm, 0, False);
  pg.Add(setup, 0, True);
  prev := 0;
  for i := 0 to High(pk) do
  begin
    dur := 0;
    { as poaformat's NoteVorbisPacket: an audio packet adds the overlap of
      its window with the one before }
    if (Length(pk[i]) > 0) and (pk[i][0] and 1 = 0) then
    begin
      br.Init(pk[i], 0, Length(pk[i]));
      br.Read(1);
      mode := br.Read(vs.ModeBits);
      if not br.Eop and (mode < Length(vs.Modes)) then
      begin
        if vs.Modes[mode].BlockFlag <> 0 then bs := vs.Block1 else bs := vs.Block0;
        if prev > 0 then dur := prev div 4 + bs div 4;
        prev := bs;
      end;
    end;
    pg.Add(pk[i], dur, False);
  end;
  pg.Flush(True);
  SetLength(pg.Out, pg.OutLen);
  ogg := pg.Out;
  Result := True;
end;

function VpkFromOgg(const ogg: TBytes; out pk: TPacketList): Boolean;
var
  sc: TOggScan;
  st: TOggStreams;
  all: TPacketList;
  i: SizeInt;
begin
  Result := False;
  pk := nil;
  OggScan(ogg, sc);
  if (Length(sc.Gaps) <> 0) then Exit;
  st := OggStreams(ogg, sc);
  if (Length(st) <> 1) or (st[0].Serial <> VPK_SERIAL) or (st[0].Codec <> ocVorbis) or st[0].Unterminated then Exit;
  all := OggStreamPackets(ogg, sc, VPK_SERIAL);
  if Length(all) < 3 then Exit;
  SetLength(pk, Length(all) - 3);
  for i := 3 to High(all) do pk[i - 3] := all[i];
  Result := True;
end;

end.
